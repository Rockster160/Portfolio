class Arcana::Runes::Base
  # Auth types that name the PERSON who set the cast off, and how to get
  # from `auth_type_id` to them - see the note on CastLog's enum. Every other
  # type carries a spell id, an API key id, or nothing, so nobody but the owner
  # is involved and the owner check is the whole answer for those.
  #
  # Here rather than on one method class because it is a fact about the
  # CAST, and because the two methods that reach the desk Mac both need
  # the same answer - a second copy of this table is a second chance to get it
  # wrong.
  ACTOR_FROM_AUTH = {
    guest:    ->(id) { ::User.find_by(id: id) },
    userpass: ->(id) { ::User.find_by(id: id) },
    cast:     ->(id) { ::User.find_by(id: id) },
    jwt:      ->(id) { ::User.find_by(id: id) },
    familiar: ->(id) { ::User.find_by(id: id) },
    agenda:   ->(id) { ::AgendaItem.find_by(id: id)&.user },
  }.freeze

  attr_accessor :casting

  def transmute(value)
    raise NotImplementedError, "[#{self.class}] does not implement `transmute`"
  end

  def initialize(casting, ctx=nil)
    @casting = casting
    @ctx = ctx || casting.ctx
  end

  def evalarg(arg, passed_ctx=nil)
    if arg.is_a?(::Arcana::Parser) || arg.is_a?(::Array)
      @casting.execute_block(arg, passed_ctx || @ctx || @casting.ctx)
    elsif arg.is_a?(::String) && !arg.match?(/^".*?"$/m)
      token_val(arg)
    elsif arg.is_a?(::String) && arg.match?(/^".*?"$/m)
      parse_unwrap_string(arg)
    else
      arg
    end
  end

  def parse_unwrap_string(arg)
    return "\n" if arg == "\"\\\\n\"" # Hacky hacky to fix joining/splitting by newlines

    unwrap = arg[1..-2]
    escaped = unwrap.gsub(/\\n/, "\\\\\n") # Raw new lines from textareas
    unescaped = escaped.gsub(/\\+/) { |f| "\\" * (f.length - 1) }
    unescaped.gsub(/\#\{\s*(.*?)\s*\}/) { |_found|
      @casting.transmute(token_val(Regexp.last_match[1]), :String)
    }
  end

  def evalargs(args)
    Array.wrap(args)
      .reject { |arg| arg.is_a?(::Arcana::Parser) && (arg.commented? || arg.inline_comment?) }
      .map { |arg|
        if arg.is_a?(::Array)
          evalargs(arg)
        else
          evalarg(arg)
        end
      }
  end

  def token_val(token)
    unless @casting.ctx&.dig(:vars)&.key?(token.to_sym)
      raise ::Arcana::CastError,
        "Unfound token `#{token}`"
    end

    @casting.ctx&.dig(:vars, token.to_sym, :value)
  end

  def token_class(token)
    return @casting.ctx&.dig(:vars, token.to_sym, :class) if @casting.ctx&.dig(:vars)&.key?(token.to_sym)

    token
  end

  def base_execute(line)
    case line.methodname
    when :new then respond_to?(:init) ? init(line) : transmute(evalarg(line.arg))
    when :inspect
      token_val(line.objname).tap { |str|
        @casting.ctx[:output] << "[#{line.objname}]#{::Arcana::Runes::String.new(@casting, @ctx).transmute(str).gsub(
          /^"|"$/, ""
        )}"
      }
    when :presence
      token_val(line.objname).presence
    else
      respond_to?(:execute) ? execute(line) : fallback(line)
    end
  end

  def fallback(line)
    if line.objname.match?(/^[A-Z]/)
      send(line.methodname, *evalargs(line.args))
    elsif respond_to?(line.methodname)
      send(line.methodname, token_val(line.objname), *evalargs(line.args)).tap { |new_val|
        set_value(line.objname, new_val) if line.methodname.ends_with?("!")
      }
    else
      token_val(line.objname).send(line.methodname, *evalargs(line.args))
    end
  end

  # BOTH have to be me: the spell is mine AND the person who set it off is me.
  # What anything reaching one person's own machine has to ask.
  #
  # The owner check alone is not enough, because `@casting.user` is the spell's
  # OWNER and not necessarily whoever asked. A SHARED spell always runs as its
  # owner - that's `Spell#execute` calling `::Arcana.cast(user, ...)`, and
  # it's deliberate, since running as the owner is how a spell reaches their
  # credentials at all. So anybody else pressing Run on the owner's spell, or
  # asking their companion to cast one, arrives with `@casting.user` already set to
  # the owner. Checking only the owner would let them drive his machine.
  #
  # The cast log knows who asked: `auth_type_id` names the acting person for
  # the types above (the same fact `Arcana::Runes::Familiar#recipient` reads to
  # answer the right person). Nothing to read means nobody but the owner is
  # involved - prophecy, an `incant:`, a devExec script - and the owner is the answer.
  # An actor-bearing cast log that can't name its actor fails CLOSED.
  #
  # One gap, stated rather than papered over: an invocation CHAIN loses the actor.
  # `Universal.invoke` re-fires as the owner with `auth: :invoke` and a SPELL
  # id, so a shared spell that invokes another spell that reaches the Mac still
  # gets there. Closing that means carrying the actor through Vow,
  # which is a change to every invocation path rather than to one method - so
  # don't share a spell that reaches the Mac, directly or down a chain.
  def owned_and_run_by_me?
    return false unless @casting.user&.me?

    cast_log = @casting.cast_log
    finder = ACTOR_FROM_AUTH[cast_log&.auth_type&.to_sym]
    return true if finder.nil?

    finder.call(cast_log.auth_type_id)&.me? || false
  end

  def set_value(token, val, type: nil)
    token = token.to_s.to_sym
    @casting.ctx[:vars][token] ||= { class: type || :Any, value: val }
    @casting.ctx[:vars][token][:class] = type if type
    @casting.ctx[:vars][token][:value] = val
  end
end

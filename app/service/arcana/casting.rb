class Arcana::Casting
  attr_accessor :user, :ctx, :lines, :input_data, :spell, :cast_log, :broadcast_spell, :caught

  # Type names a line can carry that answer to another archetype.
  CLASS_ALIASES = {
    Object:                 :Universal,
    Vow:                    :Vow,
    VowData:                :Vow,
    Contact:                :Contact,
    ContactData:            :Contact,
    ActionEvent:            :ActionEvent,
    ActionEventData:        :ActionEvent,
    Agenda:                 :Agenda,
    AgendaData:             :Agenda,
    AgendaItem:             :AgendaItem,
    AgendaItemData:         :AgendaItem,
    AgendaSchedule:         :AgendaSchedule,
    AgendaScheduleData:     :AgendaSchedule,
    Chore:                  :Chore,
    ChoreData:              :Chore,
    ChoreCompletionData:    :Chore,
    Timer:                  :Timer,
    TimerData:              :Timer,
    TimerPage:              :TimerPage,
    TimerPageButtonData:    :TimerPage,
    Monitor:                :Monitor,
    MonitorData:            :Monitor,
    PushNotification:       :PushNotification,
    PushNotificationData:   :PushNotification,
    PushNotificationButton: :PushNotification,
    Summons:                :Summons,
    SummonsQuestion:        :Summons,
    Hash:                   :Hash,
    Keyval:                 :Hash,
    String:                 :String,
    Text:                   :String,
    Numeric:                :Numeric,
    Slider:                 :Numeric,
  }.freeze

  # Types whose values are cast as a Hash.
  HASH_TRANSMUTES = %i[
    VowData
    ContactData
    ActionEventData
    MonitorData
    PushNotification
    SummonsQuestion
    AgendaData
    AgendaItemData
    AgendaScheduleData
    TimerData
    TimerPageButtonData
    ChoreCompletionData
    TeslaStartOptions
  ].freeze

  # Every type name a line can carry that already means something to Arcana, so
  # none can be taken by a class a person defines.
  def self.taken_class_names
    (CLASS_ALIASES.keys + HASH_TRANSMUTES + %i[Any Universal None]).to_set(&:to_s)
  end

  def self.invoke(user, scope, raw_data={}, auth: :invoke, auth_id: nil)
    # A dispel putting things back keeps the bus quiet; see Dispel::VIEW_SCOPES.
    return [] if ::Dispel.suppressed?(scope)

    # A monitor refresh (an Upcoming recompute, a status-ring rebroadcast, …) is
    # idempotent — it recomputes from current state — so inside a running chain it
    # is deferred and deduped by payload, then flushed once at the end from the
    # FINAL state (RefreshCoalescer). Outside a chain nothing is active and it runs
    # inline. Everything else is invoked inline as always.
    if scope.to_s == "monitor" && ::Arcana::RefreshCoalescer.active? &&
        !immediate_monitor?(raw_data)
      ::Arcana::RefreshCoalescer.register([user&.id, raw_data]) {
        run_invocation(user, scope, raw_data, auth: auth, auth_id: auth_id)
      }
      return []
    end

    run_invocation(user, scope, raw_data, auth: auth, auth_id: auth_id)
  end

  # Live status feeds a person is watching change in real time — the Whisper
  # page and a hearth's status rings. They are cheap to recompute and must
  # flip the moment the state does, so they broadcast immediately rather than wait
  # for the end of a chain that is busy arming a run of vows. The expensive
  # aggregate views (Upcoming and the like) are what coalescing is for.
  IMMEDIATE_MONITOR_CHANNELS = %w[whisper-durations hearth-rings].freeze

  def self.immediate_monitor?(data)
    return false unless data.is_a?(::Hash)

    channel = data[:channel] || data["channel"] || data[:id] || data["id"]
    IMMEDIATE_MONITOR_CHANNELS.include?(channel.to_s)
  end

  def self.run_invocation(user, scope, raw_data={}, auth: :invoke, auth_id: nil)
    if scope.blank?
      lines = caller.select { |line|
        line.include?(Rails.root.to_s) || line.include?("_scripts")
      }.map { |line|
        line.gsub(/^.*?#{Rails.root}/, "").gsub(/(app)?\/app\//, "app/").gsub(":in `", " `").gsub(
          /(:\d+) .*?$/, '\1'
        )
      }.join("\n")
      msg = "No scope:```\n#{lines}\n```"
      msg += "\n\n```\n#{JSON.pretty_generate(raw_data)}\n```" if raw_data.present?
      SlackNotifier.notify(msg)
      return
    end

    PrettyLoggerSlices.log_invocation(scope, raw_data) {
      dispatch_invocation(user, scope, raw_data, auth: auth, auth_id: auth_id)
    }
  end

  def self.dispatch_invocation(user, scope, raw_data, auth:, auth_id:)
    data = ::Tokenizing::InvokeData.parse(raw_data, as: user)

    # Lookouts, the familiar's conditional reminders, ride the same event bus as
    # spells. Bails in one hash lookup for any scope no lookout uses, so this is
    # free on the hot path.
    ::Familiar::LookoutMatcher.dispatch(user, scope, raw_data)

    # Follow-ups waiting on a chore or an event, for another look once it's
    # done. Same one-cache-read bail.
    ::Familiar::LoreWatch.dispatch(user, scope, raw_data)

    # Lookouts kept from a terminal ride the same bus. Cheap: one cache
    # read, then bail unless a live terminal is attuned to this scope.
    ::TerminalLookout.dispatch(user, scope, data)

    # Write down what this payload looks like, so a custom lookout can be written
    # against fields that exist rather than guessed ones. Also one cache read on
    # the hot path — it persists at most once per scope per six hours, and it
    # keeps the shape, never the values.
    ::Familiar::InvocationShapes.observe(user, scope, raw_data)

    # Record links — chore <-> event <-> list item <-> agenda. This replaces the
    # Spells that used to do it (362, 363, 365, 366, 370, 374, 382, 383,
    # 416), and it sits HERE rather than on the models because two controllers
    # and Incantation::Log fire :event and :item directly, around the model hooks.
    # One set lookup for any scope that can't be linked.
    ::RecordLinks::Propagator.dispatch(user, scope, raw_data)

    # The "Chores" list mirror, uphill half. An item typed onto that list is a
    # chore that needs doing; an item ticked off it is one that got done. Rides
    # the bus rather than the model for the same reason above — the list UI
    # ticks over a socket, and neither controller goes through ListItem.
    ::ChoreListSync.dispatch(user, scope, raw_data)

    # A summons the familiar posted into the thread as a form, answered or skipped
    # somewhere else. Settles that form so the thread stops offering a question
    # that's already been dealt with. One scope comparison otherwise.
    ::Familiar::SummonsDelivery.dispatch(user, scope, raw_data)

    # An Amazon charge's note and the name on the delivery board are one name.
    # Renaming the row renames the note, typing a note renames the row, and the
    # categorization summons fills its Notes box from the board at the moment it
    # is opened rather than the moment the alert arrived. One ownership check
    # and a string comparison for everything else on the bus.
    ::SimpleFin::AmazonNote.dispatch(user, scope, raw_data)

    # The -15 minute pre-standup brief. A Spell hangs the Vow
    # off the Tech Stand-Up agenda item so it follows the meeting when it moves;
    # what it fires is a Claude session, which is Rails' side of the fence.
    # One string comparison for every other invocation on the bus.
    ::StandupPrep.dispatch(user, scope, raw_data)

    # An enchantment's next timer or `held for` moment has come. Nothing else
    # is attuned to that scope; one string comparison for every other invocation.
    ::Enchantments::Bus.dispatch(user, scope, raw_data)

    user_spells = user.accessible_spells.active.enabled.ordered
    stopped = false
    user_spells.by_attunement(scope).filter_map { |spell|
      next if stopped

      ran = nil
      begin
        ran = spell.match_run(scope, data, auth: auth, auth_id: auth_id) && spell
      rescue StandardError => e
        if Rails.env.production?
          Rails.logger.error("[::Arcana::Casting.invoke] Spell##{spell.id} #{e.class}: #{e.message}")
          ::Arcana::Errors.report(e, spell: spell, user: user)
        else
          load("/Users/zoro/.pryrc")
          source_puts "[#{e.class}] #{e.message}".red
          source_puts focused_backtrace($is_ocs ? e : e.backtrace).join("\n").grey
        end
        nil
      end
      ran&.tap { stopped = true if ran.counterspelled? }
    }.tap { |_spells|
      # After the spells, so whatever they asked in answer to a summons is
      # already holding the morning briefing by the time this looks.
      ::Familiar::BriefingHold.dispatch(user, scope, raw_data)
      next if stopped

      case scope.to_sym
      when :command
        data.deep_symbolize_keys!
        words = data[:words] || data.dig(:command, :words)
        ::Incantation.speak(user, words)
      when :broadcast
        data = data.respond_to?(:deep_symbolize_keys) ? data.deep_symbolize_keys : {}
        text = data[:text] || data.dig(:broadcast, :text)
        channel = (data[:channel] || data.dig(:broadcast, :channel))&.to_sym
        if text.present? && channel.present?
          ::Notify.broadcast(user, text, channel)
          if data[:add_to_list] || data.dig(:broadcast, :add_to_list)
            user.default_list&.add_items(name: text)
          end
        end
      end
    }
  end

  # Used for directly executing code via UI
  def self.async_call(user, code, input_data={}, spell: nil, auth: nil, auth_id: nil, invoked_scope: nil)
    # Might need to serialize objects into GID
    ::CastWorker.perform_async(user.id, code, input_data, spell&.id, auth, auth_id, invoked_scope)
  end

  # Every cast log belongs to an interaction. Inside one it joins it; with
  # nothing open (a prophecy run, a webhook) it opens a background one named for
  # what started it.
  #
  # A spell only names an action it opened or one a person cast it by name. An
  # attunement answering inside someone's list tick is not what they did - "dispel"
  # would say "All Lists Auto Remover" - so that action keeps its own name,
  # or is named by the first thing it changed.
  def self.call(user, code, input_data={}, spell: nil, auth: nil, auth_id: nil, invoked_scope: nil, broadcast_spell: nil)
    source = ::Interaction.source_for_auth(auth)
    label = spell&.name if ::Interaction.current.nil? || auth.to_s == "cast"
    ::Interaction.open(user, source: source, label: label) {
      new(
        user, code, input_data,
        spell: spell, auth: auth, auth_id: auth_id, invoked_scope: invoked_scope,
        broadcast_spell: broadcast_spell
      ).execute_all
    }
  end

  def initialize(user, code, input_data={}, spell: nil, auth: nil, auth_id: nil, invoked_scope: nil, broadcast_spell: nil)
    # @debug = true && !Rails.env.production?
    load("/Users/zoro/.pryrc") if @debug

    @user = user
    @spell = spell
    @broadcast_spell = broadcast_spell || spell
    @watched = true
    @ctx = { vars: {}, return_val: nil, state: :running, output: [] }
    # External entrypoints (controller + Sidekiq JSON roundtrip) deliver
    # string keys; internal Spellbook.X calls deliver symbol keys. Normalize so
    # Universal.params / Universal.sigilParams (which dig symbols) work either way.
    # Invocations pass AR records (Castable.with_arcana_attrs returns self) —
    # leave those untouched so Universal.input_data().notes() etc. still work.
    @input_data = input_data || {}
    @input_data = @input_data.with_indifferent_access if @input_data.is_a?(::Hash)
    payload = ::CastLogPayload.create(
      code: code, ctx: @ctx, input_data: ::Tokenizing::InvokeData.serialize(input_data),
    )
    # Stamped here rather than left to the column's `now()`, which Postgres
    # fixes at the start of the TRANSACTION: every cast a chain runs inside one
    # would share it, and each run's time would take in all the runs before it.
    @cast_log = ::CastLog.create(
      user: user, spell: spell, payload: payload, started_at: ::Time.current,
      auth_type: auth, auth_type_id: auth_id, invoked_scope: invoked_scope&.to_s,
      interaction_id: ::Interaction.current_id
    )
    @lines = ::Arcana::Parser.from_code(code)
  end

  def result
    @ctx[:return_val]
  end

  # A spell this one called ended in an error. It rides up onto this cast, which
  # then finishes as failed, so whatever reads this cast's outcome sees it. The
  # lines after the call still run, and the error was already reported where it
  # was raised, so nothing reports it again.
  def inner_failure!(error)
    @ctx[:error] ||= error
    @inner_failed = true
  end

  def store_progress(attrs={})
    @cast_log.payload&.update(ctx: @ctx.except(:vars))
    @cast_log.update(attrs) if attrs.any?
  end

  def broadcast!
    data = {
      line:      @ctx[:line],
      error:     @ctx[:error] || [],
      output:    @ctx[:output] || [],
      state:     @ctx[:state],
      result:    @ctx[:return_val],
      timestamp: @cast_log&.last_completion_time || "Waiting...",
    }
    ::SpellsChannel.send_to(@user, @cast_log&.spell&.uuid || :new, data)
  end

  # The per-line broadcast only lights up the running line in an open editor, and a
  # long spell runs thousands of lines — one Redis publish each. The opening broadcast
  # returns how many subscribers received it, so a run nobody is watching skips the
  # rest. The final broadcast always goes out, so an editor opened mid-run still
  # gets the result. Adapters that don't report a count (test, async) stay watched.
  def watched?(delivered)
    !delivered.is_a?(::Integer) || delivered.positive?
  end

  # Every cast is one coalescing unit (RefreshCoalescer): the OUTERMOST call
  # owns the buffer, so a view-refresh raised anywhere in the chain this cast
  # spawns is deduped and flushed once when it finishes, rather than recomputed on
  # every schedule write.
  def execute_all
    ::Arcana::RefreshCoalescer.coalesce {
      Time.use_zone(@user.timezone) {
        @cast_log.spell&.update(last_cast_at: Time.current)
        @watched = watched?(broadcast!)
        @ctx[:time_start] = Time.current
        state = :started
        begin
          execute_block(@lines)
          state = @inner_failed ? :failed : :success
        rescue StandardError => e
          @ctx[:error] = "[#{@ctx[:line]}] [#{e.class}] #{e.message}"
          @ctx[:error_line] = e.backtrace.find { |l| l.include?("/app/") }
          state = :failed
          ::Arcana::Errors.report(e, spell: @cast_log.spell, user: @user, cast_log: @cast_log, line: @ctx[:line])
        ensure
          @ctx[:state] = :complete
          @ctx[:time_complete] = Time.current
          store_progress(finished_at: @ctx[:time_complete], status: state)
          @cast_log.spell&.update(last_status: state)
        end
        broadcast!
        self
      }
    }
  end

  def execute_block(lines, current_ctx={})
    current_ctx[:break] = false
    current_ctx[:next] = false

    last_line_val = nil
    Array.wrap(lines).each do |line|
      break unless @ctx[:state] == :running
      next if current_ctx[:break] || current_ctx[:next]
      next if line.commented? || line.inline_comment?

      execute_line(line, current_ctx).tap { |line_val|
        # TODO: We don't need to break these down into hash - just keep the object references in the hash instead
        @ctx[:vars][line.varname.to_sym] = line_val
        last_line_val = line_val[:value]
        if @debug
          str = "#{line.varname} = #{line.objname}.#{line.methodname}(#{line.args.join(", ")})::#{line.into}"
          source_puts "\e[37m#{str} → #{line_val[:value].inspect}"
        end
      }
    end
    last_line_val
  end

  def execute_line(line, current_ctx={})
    @ctx[:line] = line.varname
    broadcast! if @watched
    klass = (
      if line.objname.match?(/^[A-Z]/) # upcase for class or downcase for instance
        klass_from_obj(line.objname)
      else
        raise ::Arcana::CastError, "Variable not found: [#{line.objname}]" unless @ctx&.dig(:vars)&.key?(line.objname.to_sym)

        klass_from_obj(@ctx.dig(:vars, line.objname.to_sym))
      end
    )
    obj = klass.new(self, current_ctx || @ctx)
    value = obj.base_execute(line)
    # An exit or return somewhere inside this line ended the run, and what the
    # line handed back is that signal rather than anything its cast describes.
    value = transmute(value, line.into, current_ctx) if @ctx[:state] == :running

    {
      class: line.into,
      value: value,
    }.tap { |line_val|
      if line.shown?
        @ctx[:output] << "[#{line.varname}][#{line_val[:class]}]#{::Arcana::Runes::String.new(self, @ctx).transmute(line_val[:value]).gsub(
          /^"|"$/, ""
        )}"
      end
    }
  end

  def enumerate_hash(hash, method)
    lctx = { break: false, next: false, state: :running, line: @ctx[:line] }
    hash.each_with_index.send(method) { |(key, val), idx|
      if idx > 1000
        # This should be able to be increased on some functions.
        raise ::Arcana::CastError, "Too many Hash iterations!"
      end
      break unless @ctx[:state] == :running
      break unless lctx[:state] == :running
      break if lctx[:break]

      lctx[:key] = key
      lctx[:value] = val
      lctx[:index] = idx

      yield(lctx)
    }
  end

  def enumerate_array(array, method)
    lctx = { break: false, next: false, state: :running, line: @ctx[:line] }
    array.each_with_index.send(method) { |val, idx|
      if idx > 1000
        # This should be able to be increased on some functions.
        raise ::Arcana::CastError, "Too many Array iterations!"
      end
      break unless @ctx[:state] == :running
      break unless lctx[:state] == :running
      break if lctx[:break]

      lctx[:value] = val
      lctx[:index] = idx

      yield(lctx)
    }
  end

  def enumerate_loop
    lctx = { break: false, next: false, state: :running, line: @ctx[:line] }
    idx = -1
    last_val = nil
    loop do
      idx += 1
      if idx > 1000
        # This should be able to be increased on some functions.
        raise ::Arcana::CastError, "Too many Array iterations!"
      end
      # source_puts "#{idx} → #{lctx}" if @debug
      break unless @ctx[:state] == :running
      break unless lctx[:state] == :running
      break if lctx[:break]

      lctx[:value] = idx
      lctx[:index] = idx

      last_val = yield(lctx)
    end
    last_val
  end

  def transmute(value, type=nil, current_ctx={})
    case type
    when nil then magic_cast(value)
    when :Any, :Universal then value
    when :None then nil
    when *HASH_TRANSMUTES then transmute(value, :Hash)
    else klass_from_obj(type).new(self, current_ctx || @ctx).transmute(value)
    end
  end

  def klass_from_obj(obj)
    klass_name = obj.to_sym if obj.is_a?(::Symbol) || obj.is_a?(::String)
    klass_name = obj[:class] if obj.is_a?(::Hash)
    klass_name = CLASS_ALIASES.fetch(klass_name || obj.into.to_sym) { klass_name || obj.class.to_sym }
    return ::Arcana::Runes::ArchetypeInstance if user_class_names.include?(klass_name.to_s)

    "::Arcana::Runes::#{klass_name}".constantize
  rescue NameError
    raise ::Arcana::CastError, "Class does not exist: `#{klass_name}`"
  end

  # The classes this person defined (Enchantments), looked up once a run.
  def user_class_names
    @user_class_names ||= @user ? ::Archetype.where(user_id: @user.id).pluck(:name).to_set : Set.new
  end

  def magic_cast(value)
    return value unless value.is_a?(::String)

    YAML.safe_load(value, permitted_classes: [::Symbol], aliases: true)
  rescue StandardError
    value
  end
end

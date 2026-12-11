class Arcana::Runes::Hash < Arcana::Runes::Base
  def self.parse(raw)
    tz = ::Tokenizer.new(raw.to_s.gsub(/\\(["'\\])/, '\1'), only: { "\"" => "\"", "'" => "'" })
    # TODO: Deal with hash rocket syntax
    # Also make sure to handle symbols: `"[:a]"` → `"[\"a\"]"`
    # The bare-key rule turns `{foo: 1}` into `{"foo": 1}`. A key that was
    # ALREADY quoted is a token by this point, and tokens are word characters
    # (`__TOKEN1__`), so it matched too and came back wrapped a second time —
    # `""foo"": 1`, which is not JSON and parses to `{}`.
    #
    # It only bites when there is a SPACE after the colon, which is why it stood
    # this long: Ruby's `to_json` writes `"foo":1` and never trips it, so every
    # fixture and every spec here was written in the one form that can't. Python's
    # `json.dumps` defaults to `", "` / `": "` separators and trips it on EVERY
    # object - so a well-formed 464KB camera frame carrying `"ok": true` and the
    # whole image parses to `{}`, and the picture is reported missing.
    processed = tz.untokenize(
      tz.tokenized_text.gsub(/(\w+): /) { |match|
        key = ::Regexp.last_match[1]
        key.match?(/\A__TOKEN\d+__\z/) ? match : "\"#{key}\": "
      }.gsub("nil", "null"),
    ) { |str|
      str.gsub(/^'(.*?)'$/, '"\1"')
        .gsub(/(\\*)\\\n/, "\\n") # TODO: negative lookbehind to make sure it's not escaped
    }

    ::JSON.parse(processed).then { |j| j.is_a?(Hash) ? j.with_indifferent_access : j }
  end

  def transmute(value)
    case value
    when ::ApplicationRecord then transmute(value.serialize)
    when ::Arcana::Parser then transmute(hash_wrap(evalargs(value.args)))
    when ::Array
      transmute(value.each_with_object({}) { |item, obj|
        if item.is_a?(::Arcana::Parser) && item.objname == :Keyval
          evalargs(item.args).tap { |k, v| obj[k] = v }
        elsif item.is_a?(::Array) && item.length == 2
          item.tap { |k, v| obj[k] = v }
        elsif item.is_a?(::Array)
          item
        elsif item.is_a?(::Hash)
          obj.merge!(item)
        end
      })
    when ::String
      begin
        value.present? ? parse(value) : {}.with_indifferent_access
      rescue JSON::ParserError
        {}.with_indifferent_access
      end
    else
      value.to_h.with_indifferent_access
    end
  end

  def enum_content(args)
    evalargs(args).first
  end

  def init(line)
    if line.objname == :Hash
      hash_wrap(enum_content(line.args))
    else
      hash_wrap(evalargs(line.args))
    end
  end

  def execute(line, method=nil)
    method ||= line.methodname
    case method
    when :splat then splat(line)
    when :parse then parse(enum_content(line.args))
    when :keyHash
      key, hash = *line.args
      { evalarg(key) => hash_wrap(evalargs(hash)) }
    when :keyval
      hash_wrap(evalargs(line.args))
    when :dig
      token_val(line.objname).with_indifferent_access.send(method, *enum_content(line.args))
    when :get then token_val(line.objname).with_indifferent_access.dig(*enum_content(line.args))
    when :set!
      val = token_val(line.objname).merge(hash_wrap(evalargs(line.args)))
      set_value(line.objname, val, type: :Hash)
    when :setData!
      val = token_val(line.objname).merge(hash_wrap(*evalargs(line.args)))
      set_value(line.objname, val, type: :Hash)
    when :del!
      token = line.objname.to_sym
      @casting.ctx[:vars][token] ||= { class: :Hash, value: {} }
      @casting.ctx[:vars][token][:value]&.delete(evalarg(line.arg))
      @casting.ctx[:vars][token][:value]
    when :each, :map, :any?, :none?, :all?
      @casting.enumerate_hash(token_val(line.objname), method) { |ctx| evalarg(line.arg, ctx) }
    when :filter
      @casting.enumerate_hash(token_val(line.objname), method) { |ctx|
        evalarg(line.arg, ctx)
      }.to_h { |(k, v), _i| [k, v] }.with_indifferent_access
    else
      if line.objname.match?(/^[A-Z]/)
        send(method, token_val(line.objname), enum_content(line.args))
      elsif line.args.any?
        token_val(line.objname).with_indifferent_access.send(method, enum_content(line.args))
      else
        token_val(line.objname).with_indifferent_access.send(method)
      end
    end
  end

  delegate :parse, to: :class

  def hash_wrap(array)
    return array.to_h if array.first.is_a?(::Array) && array.first.length == 2
    return [array].to_h if array.length == 2 && array.none? { |i| i.is_a?(::Hash) }

    first, *rest = *array
    if first.is_a?(::String) || first.is_a?(::Symbol)
      { first => rest.inject({}) { |acc, hash| acc.merge(hash) } }
    else
      array.inject({}) { |acc, hash| acc.merge(hash) }
    end
  end

  def splat(line)
    hash = token_val(line.objname)
    line.args.flatten.each_with_object({}) { |(arg, _idx), obj|
      @casting.transmute(hash[@casting.transmute(arg.arg, :String)], arg.into).tap { |val|
        obj[arg.varname] = set_value(arg.varname, val, type: arg.into)
      }
    }
  end
end
# [Hash]
#   #new(content(Keyval [Keyval.new]))
#   #keyval(String Any)::Keyval
#   .length::Numeric
#   .dig(content(String [String.new]))::Any
#   .merge(Hash)
#   .keys::Array
#   .get(String)::Any
#   .set!(String "=" Any)
#   .del!(String)
#   .each(content(["Key"::String "Value"::Any "Index"::Numeric)])
#   .map(content(["Key"::String "Value"::Any "Index"::Numeric)])::Array
#   .any?(content(["Key"::String "Value"::Any "Index"::Numeric)])::Boolean
#   .none?(content(["Key"::String "Value"::Any "Index"::Numeric)])::Boolean
#   .all?(content(["Key"::String "Value"::Any "Index"::Numeric)])::Boolean

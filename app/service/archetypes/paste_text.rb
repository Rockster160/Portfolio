module Archetypes
  # Reads back what CopyText writes: the `Archetype.define(...)` lines, parsed
  # by the Arcana parser and walked into a definition. Nothing in them is run.
  class PasteText
    class Invalid < ::StandardError; end

    Result = ::Struct.new(:name, :kind, :definition, keyword_init: true)

    def self.call(text)
      new(text).call
    end

    def initialize(text)
      @text = text.to_s
    end

    def call
      opening = ::Arcana::Parser.from_code(@text).find { |line|
        line.objname.to_s == "Archetype" && line.methodname.to_s == "define"
      }
      raise Invalid, "Nothing here starts with Archetype.define" if opening.nil?

      name, kind, body = values(opening)
      definition = {
        "traits"       => [],
        "enchantments" => [],
        "shifts"       => [],
        "signs"        => [],
        "timers"       => [],
        "methods"      => [],
      }
      Array.wrap(body).each { |line| read_archetype_line(line, definition) }
      Result.new(
        name:       name.to_s,
        kind:       kind.to_s == "enchantment" ? :enchantment : :standard,
        definition: definition,
      )
    rescue Invalid
      raise
    rescue StandardError => e
      raise Invalid, "Couldn't read that as an archetype: #{e.message}"
    end

    private

    def read_archetype_line(line, definition)
      args = values(line)
      case call_of(line)
      when "ArchetypeData.trait"
        definition["traits"] << { "name" => args[0], "type" => args[1], "default" => args[2] }
      when "ArchetypeData.enchantment"
        read_enchantment(args, definition)
      when "ArchetypeData.shift" then definition["shifts"] << shift(args)
      when "ArchetypeData.timer" then definition["timers"] << timer(args)
      when "ArchetypeData.sign" then definition["signs"] << sign(args)
      when "ArchetypeData.method"
        definition["methods"] << {
          "name"  => args[0],
          "spell" => args[1],
          "on"    => args[2] || "instance",
        }
      end
    end

    def read_enchantment(args, definition)
      name, body = args
      forms = []
      Array.wrap(body).each { |line|
        inner = values(line)
        case call_of(line)
        when "EnchantmentData.form"
          forms << { "name" => inner[0], "start" => inner[1] == true }
        when "EnchantmentData.shift" then definition["shifts"] << shift(inner)
        when "EnchantmentData.timer" then definition["timers"] << timer(inner)
        end
      }
      definition["enchantments"] << { "name" => name, "forms" => forms }
    end

    def shift(args)
      name, cooldown, body = args
      routes = Array.wrap(body).filter_map { |line|
        next unless call_of(line) == "Route.new"

        enchantment, from, to = values(line)
        { "enchantment" => enchantment, "from" => from, "to" => to }
      }
      { "name" => name, "cooldown" => cooldown, "routes" => routes }
    end

    def timer(args)
      name, armed_while, body = args
      timer = { "name" => name, "while" => armed_while, "at" => {} }
      Array.wrap(body).each { |line|
        inner = values(line)
        case call_of(line)
        when "TimerData.at"
          timer["at"].merge!("from" => inner[0], "sign" => inner[1], "amount" => inner[2])
        when "TimerData.gap" then timer["at"]["gap"] = inner[0]
        when "TimerData.fallback"
          timer["at"]["fallback"] = { "sign" => inner[0], "amount" => inner[1] }
        when "TimerData.every" then timer["every"] = inner[0]
        when "TimerData.eachSlot" then timer["each_slot"] = inner[0]
        when "TimerData.onlyWhen" then timer["only_when"] = inner[0]
        when "TimerData.send" then timer["send"] = inner[0]
        when "TimerData.showProgress" then timer["progress"] = inner[0]
        end
      }
      timer
    end

    def sign(args)
      name, mode, body = args
      parts = Array.wrap(body).filter_map { |line|
        kind = call_of(line).delete_prefix("Sign.")
        next unless kind.in?(%w[is sign])

        target, instance, held, negated = values(line)
        { kind => target, "instance" => instance, "held" => held, "not" => negated }.compact
      }
      { "name" => name, "mode" => mode, "parts" => parts }
    end

    def call_of(line)
      "#{line.objname}.#{line.methodname}"
    end

    # Each argument as a value: quoted strings unquoted, nil/true/false and
    # numbers as themselves, a content block as its lines.
    def values(line)
      Array.wrap(line.args).map { |arg|
        next arg if arg.is_a?(::Array)

        text = arg.to_s.strip
        case text
        when "nil" then nil
        when "true" then true
        when "false" then false
        when /\A-?\d+\z/ then text.to_i
        when /\A".*"\z/m then ::JSON.parse(text)
        else text
        end
      }
    end
  end
end

module JilClasses
  # Reads back what CopyText writes: the `Class.define(...)` lines, parsed by
  # the Jil parser and walked into a definition. Nothing in them is run.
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
      opening = ::Jil::Parser.from_code(@text).find { |line|
        line.objname.to_s == "Class" && line.methodname.to_s == "define"
      }
      raise Invalid, "Nothing here starts with Class.define" if opening.nil?

      name, kind, body = values(opening)
      definition = {
        "values"   => [],
        "machines" => [],
        "events"   => [],
        "checks"   => [],
        "timers"   => [],
        "methods"  => [],
      }
      Array.wrap(body).each { |line| read_class_line(line, definition) }
      Result.new(
        name: name.to_s, kind: kind.to_s == "machine" ? :machine : :standard,
        definition: definition
      )
    rescue Invalid
      raise
    rescue StandardError => e
      raise Invalid, "Couldn't read that as a class: #{e.message}"
    end

    private

    def read_class_line(line, definition)
      args = values(line)
      case call_of(line)
      when "ClassData.value"
        definition["values"] << { "name" => args[0], "type" => args[1], "default" => args[2] }
      when "ClassData.machine"
        read_machine(args, definition)
      when "ClassData.event" then definition["events"] << event(args)
      when "ClassData.timer" then definition["timers"] << timer(args)
      when "ClassData.check" then definition["checks"] << check(args)
      when "ClassData.method"
        definition["methods"] << {
          "name" => args[0],
          "task" => args[1],
          "on"   => args[2] || "instance",
        }
      end
    end

    def read_machine(args, definition)
      name, body = args
      states = []
      Array.wrap(body).each { |line|
        inner = values(line)
        case call_of(line)
        when "MachineData.state" then states << { "name" => inner[0], "start" => inner[1] == true }
        when "MachineData.event" then definition["events"] << event(inner)
        when "MachineData.timer" then definition["timers"] << timer(inner)
        end
      }
      definition["machines"] << { "name" => name, "states" => states }
    end

    def event(args)
      name, cooldown, body = args
      routes = Array.wrap(body).filter_map { |line|
        next unless call_of(line) == "Route.new"

        machine, from, to = values(line)
        { "machine" => machine, "from" => from, "to" => to }
      }
      { "name" => name, "cooldown" => cooldown, "routes" => routes }
    end

    def timer(args)
      name, armed_while, body = args
      timer = { "name" => name, "while" => armed_while, "at" => {} }
      Array.wrap(body).each { |line|
        inner = values(line)
        case call_of(line)
        when "TimerData.at" then timer["at"].merge!(
          "from" => inner[0], "sign" => inner[1],
          "amount" => inner[2]
        )
        when "TimerData.gap" then timer["at"]["gap"] = inner[0]
        when "TimerData.fallback" then timer["at"]["fallback"] =
                                         { "sign" => inner[0], "amount" => inner[1] }
        when "TimerData.every" then timer["every"] = inner[0]
        when "TimerData.eachSlot" then timer["each_slot"] = inner[0]
        when "TimerData.onlyWhen" then timer["only_when"] = inner[0]
        when "TimerData.send" then timer["send"] = inner[0]
        end
      }
      timer
    end

    def check(args)
      name, mode, body = args
      parts = Array.wrap(body).filter_map { |line|
        kind = call_of(line).delete_prefix("Check.")
        next unless kind.in?(%w[is check])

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

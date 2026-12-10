module JilClasses
  # A class's definition written out as Jil-style lines, for copying into a
  # note or another account. Each machine holds its states, the events that
  # move only it and the timers armed while one of its states holds; the rest
  # sit on the class.
  class CopyText
    def initialize(klass)
      @klass = klass
      @spec = klass.spec
      @taken = ::Hash.new(0)
    end

    def text
      lines = [opening(0, @klass.name, "Class.define", @klass.name, @klass.kind)]
      lines.concat(@spec.values.map { |value| value_line(value) })
      @spec.machines.each { |machine| lines.concat(machine_lines(machine)) }
      cross_events.each { |event| lines.concat(event_lines(1, "ClassData", event)) }
      class_timers.each { |timer| lines.concat(timer_lines(1, "ClassData", timer)) }
      @spec.checks.each { |check| lines.concat(check_lines(check)) }
      @spec.jil_methods.each { |method|
        args = [method["name"], method["task"], method["on"]]
        lines << line(1, method["name"], "ClassData.method", *args)
      }
      lines << "})::Class"
      lines.join("\n")
    end

    private

    def value_line(value)
      args = [value["name"], value["type"], default_text(value)]
      line(1, value["name"], "ClassData.value", *args)
    end

    def machine_lines(machine)
      name = machine["name"]
      states = machine["states"].pluck("name")
      lines = [opening(1, name, "ClassData.machine", name)]
      machine["states"].each { |state|
        args = [state["name"], state["start"] == true]
        lines << line(2, state["name"], "MachineData.state", *args, cast: :MachineData)
      }
      machine_events(name).each { |event| lines.concat(event_lines(2, "MachineData", event)) }
      @spec.timers.select { |timer| timer["while"].in?(states) }.each { |timer|
        lines.concat(timer_lines(2, "MachineData", timer))
      }
      lines << "  })::ClassData"
    end

    def machine_events(name)
      @spec.events.select { |event| event["routes"].pluck("machine").uniq == [name] }
    end

    def cross_events
      @spec.events.reject { |event| event["routes"].pluck("machine").uniq.length == 1 }
    end

    def class_timers
      @spec.timers.reject { |timer| @spec.state?(timer["while"]) }
    end

    def event_lines(depth, owner, event)
      cooldown = event["cooldown"] ? duration(event["cooldown"]) : nil
      lines = [opening(depth, event["name"], "#{owner}.event", event["name"], cooldown)]
      event["routes"].each { |route|
        args = [route["machine"], route["from"], route["to"]]
        lines << line(depth + 1, "route", "Route.new", *args, cast: :Route)
      }
      lines << "#{pad(depth)}})::#{owner}"
    end

    def timer_lines(depth, owner, timer)
      at = timer["at"]
      fallback = at["fallback"]
      setting = ->(name, method, *args) {
        line(depth + 1, name, "TimerData.#{method}", *args, cast: :TimerData)
      }
      lines = [opening(depth, timer["name"], "#{owner}.timer", timer["name"], timer["while"])]
      lines << setting.call("at", :at, at["from"], at["sign"], amount(at["amount"]))
      lines << setting.call("gap", :gap, amount(at["gap"])) if at["gap"]
      if fallback
        lines << setting.call("fallback", :fallback, fallback["sign"], amount(fallback["amount"]))
      end
      lines << setting.call("every", :every, amount(timer["every"])) if timer["every"]
      lines << setting.call("each", :eachSlot, true) if timer["each_slot"]
      lines << setting.call("when", :onlyWhen, timer["only_when"]) if timer["only_when"]
      lines << setting.call("send", :send, timer["send"]) if timer["send"]
      lines << "#{pad(depth)}})::#{owner}"
    end

    def check_lines(check)
      lines = [opening(1, check["name"], "ClassData.check", check["name"], check["mode"])]
      check["parts"].each { |part|
        kind, target = part["is"].present? ? ["is", part["is"]] : ["check", part["check"]]
        held = part["held"] && duration(part["held"])
        args = [target, part["instance"], held, part["not"] == true]
        lines << line(2, "part", "Check.#{kind}", *args, cast: :Check)
      }
      lines << "  })::ClassData"
    end

    def default_text(value)
      default = value["default"]
      case value["type"]
      when "duration" then default && duration(default)
      when "schedule" then Array.wrap(default).join(" ")
      else default
      end
    end

    def amount(raw)
      raw.is_a?(::Integer) ? duration(raw) : raw
    end

    def duration(seconds)
      ::StateMachines::Duration.exact(seconds)
    end

    def line(depth, name, call, *args, cast: :ClassData)
      "#{pad(depth)}#{var(name)} = #{call}(#{quoted(args)})::#{cast}"
    end

    # The first line of a call whose last argument is a block of lines.
    def opening(depth, name, call, *args)
      "#{pad(depth)}#{var(name)} = #{call}(#{quoted(args)}, {"
    end

    def quoted(args)
      args.map { |arg| q(arg) }.join(", ")
    end

    def pad(depth)
      "  " * depth
    end

    # A camelCase variable name, numbered when one is already taken.
    def var(name)
      base = name.to_s.camelize(:lower).gsub(/\W/, "").presence || "item"
      @taken[base] += 1
      @taken[base] == 1 ? base : "#{base}#{@taken[base]}"
    end

    def q(value)
      case value
      when nil then "nil"
      when true, false, ::Numeric then value.to_s
      else value.to_s.to_json
      end
    end
  end
end

module StateMachines
  # What a class declares, in one normalized shape. Every duration is stored in
  # seconds; a value name may stand in for any amount, so a timer follows the
  # value when someone changes it.
  #
  #   values:   [{ name, type, default }]
  #   machines: [{ name, states: [{ name, start, color }] }]
  #   events:   [{ name, cooldown, routes: [{ machine, from, to }] }]
  #   checks:   [{ name, mode: all|any, parts: [{ is | check, instance, held, not }] }]
  #   timers:   [{ name, while, at: { from, sign, amount, gap, fallback }, every,
  #                each_slot, only_when, send }]
  #   methods:  [{ name, task, on: instance|class }]
  #
  # A `machine`-kind class has one machine, always called `state`. An
  # `extension` is what an instance adds on top of its class: checks and
  # timers only.
  class Definition
    VALUE_TYPES = %w[duration schedule date string number boolean].freeze
    STANDALONE = "state".freeze
    METHOD_RX = /\A[a-z][A-Za-z0-9_]*\z/
    TIME_RX = /\A([01]?\d|2[0-3]):[0-5]\d\z/
    MIN_EVERY = 60
    # Answered before a class's own names are looked at: the first three by
    # every Jil class (Jil::Methods::Base#base_execute), the rest by every
    # instance (Jil::Methods::StateObject).
    BUILT_IN_METHODS = %w[
      new
      inspect
      presence
      name
      destroy!
      fire!
      timer
      setTimer!
      moveTimer!
      skipTimer!
      restartTimer!
      reset!
    ].freeze

    attr_reader :raw, :kind

    def self.normalize(raw, kind:)
      raw = raw.to_h.deep_stringify_keys
      out = {}
      unless kind == :extension
        out["values"] = Array.wrap(raw["values"]).map { |value| normalize_value(value) }
        out["machines"] = normalize_machines(raw, kind)
        machine_of = out["machines"].each_with_object({}) { |machine, map|
          machine["states"].each { |state| map[state["name"]] = machine["name"] }
        }
        out["events"] = Array.wrap(raw["events"]).map { |event|
          normalize_event(event, machine_of, kind)
        }
        out["methods"] = Array.wrap(raw["methods"]).map { |method|
          {
            "name" => method["name"].to_s.strip,
            "task" => method["task"].to_s.strip,
            "on"   => method["on"].to_s == "class" ? "class" : "instance",
          }
        }
      end
      out["checks"] = Array.wrap(raw["checks"]).map { |check| normalize_check(check) }
      out["timers"] = Array.wrap(raw["timers"]).map { |timer| normalize_timer(timer) }
      out
    end

    # The class's definition with an instance's own checks and timers added.
    def self.merge(base, extension)
      base = base.to_h.deep_stringify_keys
      extension = extension.to_h.deep_stringify_keys
      base.merge(
        "checks" => Array.wrap(base["checks"]) + Array.wrap(extension["checks"]),
        "timers" => Array.wrap(base["timers"]) + Array.wrap(extension["timers"]),
      )
    end

    def self.normalize_value(value)
      type = value["type"].to_s.downcase.presence || "string"
      {
        "name"    => value["name"].to_s.strip,
        "type"    => type,
        "default" => cast_value(type, value["default"]),
      }
    end

    # The stored form of a value of this type. Integers handed to a duration
    # are seconds; see Duration for the typed forms.
    def self.cast_value(type, raw)
      case type.to_s
      when "duration" then Duration.seconds(raw)
      when "schedule" then schedule_times(raw)
      when "date" then raw.presence && (raw.respond_to?(:iso8601) ? raw.iso8601 : raw.to_s)
      when "number" then raw.presence && (raw.to_s.include?(".") ? raw.to_f : raw.to_i)
      when "boolean" then ::ActiveModel::Type::Boolean.new.cast(raw) || false
      else raw.to_s
      end
    end

    # "9" and "9:30" become "09:00" and "09:30". Anything else is kept as
    # typed, so the check against TIME_RX refuses it rather than it quietly
    # turning into midnight.
    def self.schedule_times(raw)
      list = raw.is_a?(::Array) ? raw : raw.to_s.split(/[\s,·]+/)
      list.map { |time| time.to_s.strip }.compact_blank.map { |time|
        hours, mins = time.match(/\A(\d{1,2})(?::(\d{2}))?\z/)&.captures
        hours ? format("%<hours>02d:%<mins>02d", hours: hours.to_i, mins: mins.to_i) : time
      }.uniq.sort
    end

    def self.normalize_machines(raw, kind)
      machines = Array.wrap(raw["machines"])
      if kind == :machine
        states = machines.first&.dig("states") || raw["states"]
        machines = [{ "name" => STANDALONE, "states" => states }]
      end
      machines.map { |machine|
        states = Array.wrap(machine["states"]).map { |state|
          state = { "name" => state } unless state.is_a?(::Hash)
          {
            "name"  => state["name"].to_s.strip,
            "start" => ::ActiveModel::Type::Boolean.new.cast(state["start"]) || false,
            "color" => state["color"].presence,
          }.compact
        }
        states.first["start"] = true if states.any? && states.none? { |state| state["start"] }
        { "name" => machine["name"].to_s.strip, "states" => states }
      }
    end

    def self.normalize_event(event, machine_of, kind)
      routes = Array.wrap(event["routes"]).map { |route|
        machine = route["machine"].presence
        machine ||= STANDALONE if kind == :machine
        machine ||= machine_of[route["to"].to_s]
        {
          "machine" => machine.to_s,
          "from"    => route["from"].to_s.strip,
          "to"      => route["to"].to_s.strip,
        }
      }
      {
        "name"     => event["name"].to_s.strip,
        "cooldown" => Duration.seconds(event["cooldown"]),
        "routes"   => routes,
        "disabled" => disabled(event),
      }.compact
    end

    def self.normalize_check(check)
      parts = Array.wrap(check["parts"]).map { |part|
        {
          "is"       => part["is"].presence&.to_s,
          "check"    => part["check"].presence&.to_s,
          "instance" => part["instance"].presence&.to_s,
          "held"     => Duration.seconds(part["held"]),
          "not"      => ::ActiveModel::Type::Boolean.new.cast(part["not"]) || nil,
        }.compact
      }
      mode = check["mode"].to_s == "any" ? "any" : "all"
      { "name" => check["name"].to_s.strip, "mode" => mode, "parts" => parts }
    end

    def self.normalize_timer(timer)
      at = timer["at"].to_h
      fallback = at["fallback"].presence&.then { |fb|
        { "sign" => sign(fb["sign"]), "amount" => amount(fb["amount"]) }.compact
      }
      {
        "name"      => timer["name"].to_s.strip,
        "while"     => timer["while"].presence&.to_s,
        "at"        => {
          "from"     => at["from"].presence&.to_s || "entered",
          "sign"     => sign(at["sign"]),
          "amount"   => amount(at["amount"]),
          "gap"      => amount(at["gap"]),
          "fallback" => fallback,
        }.compact,
        "every"     => amount(timer["every"]),
        "each_slot" => (true if ::ActiveModel::Type::Boolean.new.cast(timer["each_slot"])),
        "only_when" => timer["only_when"].presence&.to_s,
        "send"      => timer["send"].presence&.to_s,
        "disabled"  => disabled(timer),
      }.compact
    end

    # Kept only when switched off, so a definition that never used it reads
    # the same as before.
    def self.disabled(item)
      true if ::ActiveModel::Type::Boolean.new.cast(item["disabled"])
    end

    def self.sign(raw)
      raw.to_s == "-" ? "-" : "+"
    end

    # A value's name stays a name; anything else is a duration.
    def self.amount(raw)
      return nil if raw.nil? || raw == ""
      return raw.to_s if raw.is_a?(::String) && raw.match?(NAME_RX)

      Duration.seconds(raw)
    end

    def initialize(raw, kind: :standard)
      @raw = raw.to_h.deep_stringify_keys
      @kind = kind.to_sym
    end

    def standalone?
      @kind == :machine
    end

    def values = Array.wrap(raw["values"])
    def machines = Array.wrap(raw["machines"])
    def events = Array.wrap(raw["events"])
    def checks = Array.wrap(raw["checks"])
    def timers = Array.wrap(raw["timers"])
    def jil_methods = Array.wrap(raw["methods"])

    def value(name) = values.find { |item| item["name"] == name.to_s }
    def machine(name) = machines.find { |item| item["name"] == name.to_s }
    def event(name) = events.find { |item| item["name"] == name.to_s }
    def check(name) = checks.find { |item| item["name"] == name.to_s }
    def timer(name) = timers.find { |item| item["name"] == name.to_s }
    def jil_method(name) = instance_methods.find { |item| item["name"] == name.to_s }
    def class_method(name) = class_methods.find { |item| item["name"] == name.to_s }

    # Called on an instance (`whisper.quietFor(30)`, with Keyword.Self) or on
    # the class itself (`Pet.feedAll()`, a singleton).
    def instance_methods = jil_methods.reject { |item| item["on"] == "class" }
    def class_methods = jil_methods.select { |item| item["on"] == "class" }

    def state_names
      machines.flat_map { |machine| machine["states"].pluck("name") }
    end

    def machine_of(state)
      machines.find { |machine|
        machine["states"].any? { |item|
          item["name"] == state.to_s
        }
      }&.dig("name")
    end

    def start_state(machine_name)
      states = machine(machine_name)&.dig("states") || []
      (states.find { |state| state["start"] } || states.first)&.dig("name")
    end

    def state?(name) = state_names.include?(name.to_s)
    def check?(name) = check(name).present?

    # Other instances this definition reads. A change to any of them makes
    # each instance holding this definition look at its checks again.
    def watched_instances
      checks.flat_map { |check| check["parts"].filter_map { |part| part["instance"] } }.uniq
    end

    # The getter Jil reads a machine's state through: `.sleep_state` on a
    # class, `.state` on a standalone machine.
    def state_getter(machine_name)
      standalone? ? "state" : "#{machine_name}_state"
    end

    def since_getter(machine_name)
      standalone? ? "since" : "#{machine_name}_since"
    end

    # Checks ordered so each comes after every check it reads.
    def ordered_checks
      @ordered_checks ||= (
        done = []
        visit = ->(check, path) {
          return if done.include?(check)
          if path.include?(check["name"])
            raise Error, "Checks read each other in a loop: #{(path + [check["name"]]).join(" → ")}"
          end

          check["parts"].each { |part|
            next if part["instance"] || part["check"].blank?

            inner = check(part["check"])
            visit.call(inner, path + [check["name"]]) if inner
          }
          done << check
        }
        checks.each { |check| visit.call(check, []) }
        done
      )
    end

    # Timers ordered so each comes after the timer it is measured from.
    def ordered_timers
      @ordered_timers ||= (
        done = []
        visit = ->(timer, path) {
          return if done.include?(timer)

          if path.include?(timer["name"])
            loop_names = (path + [timer["name"]]).join(" → ")
            raise Error, "Timers are measured from each other in a loop: #{loop_names}"
          end

          anchor = timer(timer.dig("at", "from"))
          visit.call(anchor, path + [timer["name"]]) if anchor
          done << timer
        }
        timers.each { |timer| visit.call(timer, []) }
        done
      )
    end

    # Every method name Jil gets from this definition, with what made it.
    def generated_methods
      list = []
      machines.each { |machine|
        list << [state_getter(machine["name"]), "machine #{machine["name"]}"]
        list << [since_getter(machine["name"]), "machine #{machine["name"]}"]
      }
      state_names.each { |state| list << ["#{state}?", "state #{state}"] }
      checks.each { |check| list << ["#{check["name"]}?", "check #{check["name"]}"] }
      events.each { |event| list << ["#{event["name"]}!", "event #{event["name"]}"] }
      values.each { |value|
        list << [value["name"], "value #{value["name"]}"]
        list << ["#{value["name"]}!", "value #{value["name"]}"]
      }
      instance_methods.each { |method| list << [method["name"], "method #{method["name"]}"] }
      list
    end

    # The names a class answers to itself: the finders and its singletons.
    def generated_class_methods
      list = %w[find create all].map { |name| [name, "every class"] }
      class_methods.each { |method| list << [method["name"], "method #{method["name"]}"] }
      list
    end

    def errors
      @errors ||= collect_errors
    end

    def valid?
      errors.empty?
    end

    # What stops an instance being made: somewhere to stand in every machine.
    def instance_errors
      machines.filter_map { |machine|
        next if machine["states"].any?

        label = standalone? ? "This machine" : "Machine `#{machine["name"]}`"
        "#{label} needs a state before it can have an instance"
      }
    end

    private

    def collect_errors
      list = []
      list.concat(name_errors)
      list.concat(machine_errors)
      list.concat(event_errors)
      list.concat(check_errors)
      list.concat(timer_errors)
      list.concat(value_errors)
      list.concat(method_errors)
      list.concat(order_errors) if list.empty?
      list
    end

    def name_errors
      named = {
        "machine" => standalone? ? [] : machines.pluck("name"),
        "state"   => state_names,
        "check"   => checks.pluck("name"),
        "event"   => events.pluck("name"),
        "value"   => values.pluck("name"),
        "timer"   => timers.pluck("name"),
      }
      list = []
      named.each { |what, names|
        names.each { |name|
          list << "A #{what} needs a name" if name.blank?
          next if name.blank?

          unless name.match?(NAME_RX)
            list << "#{what.capitalize} name `#{name}` must be lowercase words joined by _"
          end
          list << "`#{name}` is a reserved name" if name.in?(RESERVED_NAMES)
        }
        names.tally.each { |name, count|
          list << "Two #{what}s are called `#{name}`" if count > 1 && name.present?
        }
      }
      # Machines and checks share the trigger payload's keys; states, checks
      # and the rest share the generated method names.
      clash = (named["machine"] & named["check"])
      clash.each { |name| list << "`#{name}` is both a machine and a check" }
      generated_class_methods.group_by(&:first).each { |method, sources|
        next if sources.length < 2

        from = sources.map(&:last).uniq.join(" and ")
        list << "`.#{method}` on the class would come from both #{from}"
      }
      generated_methods.group_by(&:first).each { |method, sources|
        next if sources.length < 2

        list << "`.#{method}` would come from both #{sources.map(&:last).uniq.join(" and ")}"
      }
      taken = (generated_methods + generated_class_methods).select { |pair|
        pair.first.in?(BUILT_IN_METHODS)
      }
      taken.uniq.each { |method, source|
        list << "`.#{method}` from #{source} is already a method every instance has"
      }
      list
    end

    # A class can be saved half-built and filled in on its page. An instance
    # needs somewhere to stand in every machine, so that's checked when one is
    # made (see #instance_errors).
    def machine_errors
      []
    end

    def event_errors
      events.flat_map { |event|
        list = []
        list << "Event `#{event["name"]}` goes nowhere" if event["routes"].empty?
        event["routes"].each { |route|
          states = machine(route["machine"])&.dig("states")&.pluck("name")
          if states.nil?
            list << "Event `#{event["name"]}` names no machine for `#{route["to"]}`"
            next
          end
          label = "Event `#{event["name"]}`"
          unless route["to"].in?(states)
            list << "#{label} goes to `#{route["to"]}`, not a #{route["machine"]} state"
          end
          next if route["from"] == "*" || route["from"].in?(states)

          list << "#{label} starts from `#{route["from"]}`, not a #{route["machine"]} state"
        }
        list
      }
    end

    def check_errors
      checks.flat_map { |check|
        list = []
        list << "Check `#{check["name"]}` has nothing to check" if check["parts"].empty?
        check["parts"].each { |part|
          if part["is"].blank? && part["check"].blank?
            list << "Check `#{check["name"]}` has a part that names no state or check"
          elsif part["instance"].blank? && part["is"].present? && !state?(part["is"])
            list << "Check `#{check["name"]}` reads `#{part["is"]}`, which is not a state"
          elsif part["instance"].blank? && part["check"].present? && !check?(part["check"])
            list << "Check `#{check["name"]}` reads `#{part["check"]}`, which is not a check"
          end
        }
        list
      }
    end

    def timer_errors
      timers.flat_map { |timer|
        list = []
        label = "Timer `#{timer["name"]}`"
        if timer["while"].present? && !state?(timer["while"]) && !check?(timer["while"])
          list << "#{label} runs while `#{timer["while"]}`, which is not a state or check"
        end
        from = timer.dig("at", "from")
        unless from == "entered" || timer(from) || value_of_type(from, %w[date schedule])
          list << "#{label} is measured from `#{from}`, not a timer or a date or schedule value"
        end
        amounts = [
          timer.dig("at", "amount"),
          timer.dig("at", "gap"),
          timer["every"],
          timer.dig("at", "fallback", "amount"),
        ]
        amounts.each { |amount|
          next unless amount.is_a?(::String)
          next if value_of_type(amount, %w[duration])

          list << "#{label} uses `#{amount}`, which is not a duration value"
        }
        if timer.dig("at", "gap") && !value_of_type(from, %w[schedule])
          list << "#{label} has a gap, which only a schedule value uses"
        end
        if timer["each_slot"] && !value_of_type(from, %w[schedule])
          list << "#{label} goes off at each time on a list, which only a schedule value has"
        end
        if timer["each_slot"] && timer["every"]
          list << "#{label} can't both repeat every so often and go off at each time on its list"
        end
        if timer["every"].is_a?(::Integer) && timer["every"] < MIN_EVERY
          list << "#{label} repeats more often than once a minute"
        end
        if timer["only_when"].present? && !state?(timer["only_when"]) && !check?(timer["only_when"])
          list << "#{label} waits for `#{timer["only_when"]}`, which is not a state or check"
        end
        if timer["send"].present? && !event(timer["send"])
          list << "#{label} sends `#{timer["send"]}`, which is not an event"
        end
        list
      }
    end

    def value_errors
      values.flat_map { |value|
        list = []
        label = "Value `#{value["name"]}`"
        list << "#{label} has an unknown type `#{value["type"]}`" unless value["type"].in?(VALUE_TYPES)
        times = Array.wrap(value["default"])
        if value["type"] == "schedule" && !times.all? { |time| time.match?(TIME_RX) }
          list << "#{label} holds a time that isn't HH:MM"
        end
        list
      }
    end

    def method_errors
      jil_methods.flat_map { |method|
        list = []
        list << "Method `#{method["name"]}` must start lowercase" unless method["name"].match?(METHOD_RX)
        list << "Method `#{method["name"]}` names no function task" if method["task"].blank?
        list
      }
    end

    def order_errors
      ordered_checks
      ordered_timers
      []
    rescue Error => e
      [e.message]
    end

    def value_of_type(name, types)
      value(name)&.then { |value| value["type"].in?(types) }
    end
  end
end

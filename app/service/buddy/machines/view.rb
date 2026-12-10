module Buddy
  module Machines
    # An instance as the model reads it: each machine's state with since when
    # and for how long, each check, every timer that is running with when it
    # is due or went off, the values, and what each event would move from
    # here. Times are on the asker's wall clock with how far off they are, so
    # the model reads "3:07pm, in 42m" rather than converting a stamp itself.
    module View
      module_function

      def call(object, user)
        zone = Buddy::Day.zone(user)
        engine = ::StateMachines::Engine.new(object)
        spec = engine.spec
        view = engine.view
        timers, idle = spec.timers.partition { |timer| object.data.dig("timers", timer["name"]).present? }
        {
          instance:    object.name,
          class:       object.class_name,
          states:      view[:machines].map { |machine| state_entry(machine, zone) },
          checks:      view[:checks].map { |check|
            { check: check[:name], holds: check[:value], since: clock(check[:since], zone) }.compact
          },
          timers:      timers.map { |timer| timer_entry(object, timer, zone) },
          idle_timers: idle.map { |timer| idle_entry(timer) },
          values:      spec.values.map { |item| value_entry(engine, item, zone) },
          events:      spec.events.map { |event| event_entry(object, event) },
        }
      end

      def state_entry(machine, zone)
        {
          machine: machine[:name],
          state:   machine[:state],
          since:   clock(machine[:since], zone),
          for:     span(machine[:since]),
          by:      machine[:event],
        }.compact
      end

      def timer(object, name, user)
        timer = object.spec.timer(name)
        return nil if timer.nil?

        timer_entry(object, timer, Buddy::Day.zone(user))
      end

      def timer_entry(object, timer, zone)
        record = object.data.dig("timers", timer["name"]) || {}
        entry = { timer: timer["name"], **timer_when(record, timer, zone) }
        entry[:repeats] = "every #{::StateMachines::Duration.format(timer["every"])}" if timer["every"].is_a?(::Integer)
        entry[:repeats] = "each scheduled time" if timer["each_slot"]
        entry[:sends] = timer["send"] if timer["send"].present?
        entry[:only_when] = timer["only_when"] if timer["only_when"].present? && !record["waiting"]
        entry
      end

      # `due` with `in` is still ahead; `went_off` or `was_due` with `ago` has
      # passed, which is the one a reply must never give as still to come.
      def timer_when(record, timer, zone)
        due = parse(record["due"])
        if record.blank?
          { running: false }
        elsif record["skipped"]
          { skipped: true }
        elsif record["waiting"]
          { was_due: clock(due, zone), holding_until: timer["only_when"] }
        elsif due.present? && due > ::Time.current
          { due: clock(due, zone), in: span(due) }
        elsif due.present?
          { was_due: clock(due, zone), ago: span(due) }
        elsif record["fired_at"].present?
          { went_off: clock(record["fired_at"], zone), ago: span(record["fired_at"]) }
        else
          {}
        end
      end

      def idle_entry(timer)
        [timer["name"], (timer["while"] && "runs while #{timer["while"]}")].compact.join(" - ")
      end

      def value_entry(engine, item, zone)
        name = item["name"]
        stored = engine.object.data.fetch("values", {}).key?(name)
        entry = { value: name, is: shown_value(item["type"], engine.value(name), zone) }
        entry[:default] = shown_value(item["type"], item["default"], zone) if stored
        entry
      end

      def shown_value(type, raw, zone)
        case type
        when "duration" then raw.nil? ? nil : ::StateMachines::Duration.format(raw)
        when "schedule" then Array.wrap(raw).map { |time| Buddy::Clock.at(::Time.zone.parse(time.to_s)) }.join(", ")
        when "date" then clock(raw, zone)
        else raw
        end
      end

      # The event, and what it would move from here: "nap_toggle: sleep awake
      # → napping", or that it would move nothing.
      def event_entry(object, event)
        moves = event["routes"].group_by { |route| route["machine"] }.filter_map { |machine, routes|
          current = object.data.dig("states", machine, "state")
          route = routes.find { |item| item["from"] == current } || routes.find { |item| item["from"] == "*" }
          "#{machine} #{current} → #{route["to"]}" if route
        }
        "#{event["name"]}: #{moves.any? ? moves.join(", ") : "moves nothing from here"}"
      end

      def clock(time, zone)
        local = Buddy::Clock.zoned(time, zone)
        return nil if local.nil?

        today = ::Time.current.in_time_zone(zone).to_date
        case (local.to_date - today).to_i
        when 0 then Buddy::Clock.at(local)
        when 1 then "tomorrow #{Buddy::Clock.at(local)}"
        when -1 then "yesterday #{Buddy::Clock.at(local)}"
        else Buddy::Clock.date_at(local)
        end
      end

      def span(time)
        time = parse(time)
        return nil if time.nil?

        ::StateMachines::Duration.format((::Time.current - time).abs.round)
      end

      def parse(value)
        return nil if value.blank?
        return value if value.respond_to?(:strftime)

        ::Time.zone.parse(value.to_s)
      rescue ::ArgumentError
        nil
      end
    end
  end
end

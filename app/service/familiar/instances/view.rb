module Familiar
  module Instances
    # An instance as the model reads it: each enchantment's form with since
    # when and for how long, each sign, every timer that is running with when
    # it is due or went off, the traits, and what each shift would move from
    # here. Times are on the asker's wall clock with how far off they are, so
    # the model reads "3:07pm, in 42m" rather than converting a stamp itself.
    module View
      module_function

      def call(object, user)
        zone = Familiar::Day.zone(user)
        engine = ::Enchantments::Engine.new(object)
        spec = engine.spec
        view = engine.view
        timers, idle = spec.timers.partition { |timer| object.data.dig("timers", timer["name"]).present? }
        {
          instance:     object.name,
          archetype:    object.archetype_name,
          enchantments: view[:enchantments].map { |enchantment| form_entry(enchantment, zone) },
          signs:        view[:signs].map { |sign|
            { sign: sign[:name], holds: sign[:holds], since: clock(sign[:since], zone) }.compact
          },
          timers:       timers.map { |timer| timer_entry(object, timer, zone) },
          idle_timers:  idle.map { |timer| idle_entry(timer) },
          traits:       spec.traits.map { |item| trait_entry(engine, item, zone) },
          shifts:       spec.shifts.map { |shift| shift_entry(object, shift) },
        }
      end

      def form_entry(enchantment, zone)
        {
          enchantment: enchantment[:name],
          form:        enchantment[:form],
          since:       clock(enchantment[:since], zone),
          for:         span(enchantment[:since]),
          by:          enchantment[:shift],
        }.compact
      end

      def timer(object, name, user)
        timer = object.spec.timer(name)
        return nil if timer.nil?

        timer_entry(object, timer, Familiar::Day.zone(user))
      end

      def timer_entry(object, timer, zone)
        record = object.data.dig("timers", timer["name"]) || {}
        entry = { timer: timer["name"], **timer_when(record, timer, zone) }
        entry[:repeats] = "every #{::Enchantments::Duration.format(timer["every"])}" if timer["every"].is_a?(::Integer)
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

      def trait_entry(engine, item, zone)
        name = item["name"]
        stored = engine.object.data.fetch("traits", {}).key?(name)
        entry = { trait: name, is: shown_trait(item["type"], engine.trait(name), zone) }
        entry[:default] = shown_trait(item["type"], item["default"], zone) if stored
        entry
      end

      def shown_trait(type, raw, zone)
        case type
        when "duration" then raw.nil? ? nil : ::Enchantments::Duration.format(raw)
        when "schedule" then Array.wrap(raw).map { |time| Familiar::Clock.at(::Time.zone.parse(time.to_s)) }.join(", ")
        when "date" then clock(raw, zone)
        else raw
        end
      end

      # The shift, and what it would move from here: "nap_toggle: sleep awake
      # → napping", or that it would move nothing.
      def shift_entry(object, shift)
        by_enchantment = shift["routes"].group_by { |route| route["enchantment"] }
        moves = by_enchantment.filter_map { |enchantment, routes|
          current = object.data.dig("forms", enchantment, "form")
          route = routes.find { |item| item["from"] == current } || routes.find { |item| item["from"] == "*" }
          "#{enchantment} #{current} → #{route["to"]}" if route
        }
        "#{shift["name"]}: #{moves.any? ? moves.join(", ") : "moves nothing from here"}"
      end

      def clock(time, zone)
        local = Familiar::Clock.zoned(time, zone)
        return nil if local.nil?

        today = ::Time.current.in_time_zone(zone).to_date
        case (local.to_date - today).to_i
        when 0 then Familiar::Clock.at(local)
        when 1 then "tomorrow #{Familiar::Clock.at(local)}"
        when -1 then "yesterday #{Familiar::Clock.at(local)}"
        else Familiar::Clock.date_at(local)
        end
      end

      def span(time)
        time = parse(time)
        return nil if time.nil?

        ::Enchantments::Duration.format((::Time.current - time).abs.round)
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

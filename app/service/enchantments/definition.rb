module Enchantments
  # What an archetype declares, in one normalized shape. Every duration is
  # stored in seconds; a trait's name may stand in for any amount, so a timer
  # follows the trait when someone changes it.
  #
  #   traits:       [{ name, type, default }]
  #   enchantments: [{ name, forms: [{ name, start, color }] }]
  #   shifts:       [{ name, cooldown, routes: [{ enchantment, from, to }] }]
  #   signs:        [{ name, mode: all|any, parts: [{ is | sign, instance, held, not }] }]
  #   timers:       [{ name, while, at: { from, sign, amount, gap, fallback }, every,
  #                    each_slot, only_when, send }]
  #   methods:      [{ name, spell, on: instance|class }]
  #
  # A timer's `sign` is the direction of its offset, "+" or "-", not a sign
  # from `signs`.
  #
  # An `enchantment`-kind archetype has one enchantment, always called `form`.
  # An `extension` is what an instance adds on top of its archetype: signs and
  # timers, and `local`.
  #
  #   local: what a hearth tablet does for this instance by itself, so it keeps
  #          working while the server can't be reached (Familiar::HearthOffline):
  #     hearth_tags: [group]   hearths watching any of these groups carry it
  #     log_name:    the event name a press is logged under
  #     presses:  [{ button, choose: [{ when, shift, log, traits }] }]
  #     triggers: [{ entity, to } or { event, match }, then shift, traits,
  #                debounce, and `instance` for one this instance reads]
  #     effects:  [{ on | off | timer, face, say, sound, ring, hass, offline }]
  #   A press's `button` is the name of the spell its hearth button casts; the
  #   first choice whose `when` (a form or sign) holds is the one taken. A trait
  #   value is "now", or "+<duration trait>" for that long from now. A sound is
  #   notes as a hearth Sound sends them, [[ms, hz, volume, wave], ...]; an
  #   `offline` effect plays only while the tablet can't reach the server.
  class Definition
    TRAIT_TYPES = %w[duration schedule date string number boolean].freeze
    STANDALONE = "form".freeze
    METHOD_RX = /\A[a-z][A-Za-z0-9_]*\z/
    TIME_RX = /\A([01]?\d|2[0-3]):[0-5]\d\z/
    # A Home Assistant entity id, and what a hearth change may set a date trait to.
    ENTITY_RX = /\A[a-z_]+\.[a-z0-9_]+\z/
    TRAIT_VALUE_RX = /\A(now|\+[a-z][a-z0-9_]*)\z/
    MIN_EVERY = 60
    # Answered before an archetype's own names are looked at: the first three
    # by every archetype (Arcana::Runes::Base#base_execute), the rest by every
    # instance (Arcana::Runes::ArchetypeInstance).
    BUILT_IN_METHODS = %w[
      new
      inspect
      presence
      name
      destroy!
      shift!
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
        out["traits"] = Array.wrap(raw["traits"]).map { |trait| normalize_trait(trait) }
        out["enchantments"] = normalize_enchantments(raw, kind)
        enchantment_of = out["enchantments"].each_with_object({}) { |enchantment, map|
          enchantment["forms"].each { |form| map[form["name"]] = enchantment["name"] }
        }
        out["shifts"] = Array.wrap(raw["shifts"]).map { |shift|
          normalize_shift(shift, enchantment_of, kind)
        }
        out["methods"] = Array.wrap(raw["methods"]).map { |method|
          {
            "name"  => method["name"].to_s.strip,
            "spell" => method["spell"].to_s.strip,
            "on"    => method["on"].to_s == "class" ? "class" : "instance",
          }
        }
      end
      out["signs"] = Array.wrap(raw["signs"]).map { |sign| normalize_sign(sign) }
      out["timers"] = Array.wrap(raw["timers"]).map { |timer| normalize_timer(timer) }
      # Kept only when there is some, so a definition that never had it reads
      # the same as before.
      out["local"] = normalize_local(raw["local"]) if raw["local"].present?
      out
    end

    def self.normalize_local(raw)
      raw = raw.to_h
      {
        "hearth_tags" => Array.wrap(raw["hearth_tags"]).map { |tag| tag.to_s.strip }.compact_blank,
        "log_name"    => raw["log_name"].to_s.strip.presence,
        "presses"     => Array.wrap(raw["presses"]).map { |press|
          {
            "button" => press["button"].to_s.strip,
            "choose" => Array.wrap(press["choose"]).map { |choice| normalize_choice(choice) },
          }
        },
        "triggers"    => Array.wrap(raw["triggers"]).map { |trigger| normalize_trigger(trigger) },
        "effects"     => Array.wrap(raw["effects"]).map { |effect| normalize_effect(effect) },
      }.compact
    end

    def self.normalize_choice(choice)
      {
        "when"   => choice["when"].presence&.to_s,
        "shift"  => choice["shift"].presence&.to_s,
        "log"    => choice["log"].presence&.to_s,
        "traits" => local_traits(choice["traits"]),
      }.compact
    end

    def self.normalize_trigger(trigger)
      {
        "instance" => trigger["instance"].presence&.to_s,
        "entity"   => trigger["entity"].presence&.to_s,
        "to"       => trigger["to"].presence&.to_s,
        "event"    => trigger["event"].presence&.to_s,
        "match"    => trigger["match"].presence&.to_h&.transform_values(&:to_s),
        "shift"    => trigger["shift"].presence&.to_s,
        "traits"   => local_traits(trigger["traits"]),
        "debounce" => trigger["debounce"].presence&.to_i,
      }.compact
    end

    def self.normalize_effect(effect)
      hass = effect["hass"].presence&.to_h
      {
        "on"      => effect["on"].presence&.to_s,
        "off"     => effect["off"].presence&.to_s,
        "timer"   => effect["timer"].presence&.to_s,
        "face"    => effect["face"].presence&.to_s,
        "say"     => effect["say"].presence&.to_s,
        "sound"   => normalize_notes(effect["sound"]),
        "ring"    => (true if ::ActiveModel::Type::Boolean.new.cast(effect["ring"])),
        "offline" => (true if ::ActiveModel::Type::Boolean.new.cast(effect["offline"])),
        "hass"    => hass && {
          "domain"  => hass["domain"].to_s,
          "service" => hass["service"].to_s,
          "data"    => hass["data"].to_h,
        },
      }.compact
    end

    # Kept as numbers where they are numbers, and as typed where they aren't,
    # so the check can name what's wrong.
    def self.normalize_notes(raw)
      return nil if raw.blank?
      return raw.to_s unless raw.is_a?(::Array)

      raw.map { |note|
        Array.wrap(note).map { |part| part.is_a?(::String) && part.match?(/\A-?\d+(\.\d+)?\z/) ? part.to_f : part }
      }
    end

    def self.local_traits(raw)
      return nil if raw.blank?

      raw.to_h.to_h { |name, value| [name.to_s, value.to_s] }
    end

    # The archetype's definition with an instance's own signs and timers added.
    def self.merge(base, extension)
      base = base.to_h.deep_stringify_keys
      extension = extension.to_h.deep_stringify_keys
      merged = base.merge(
        "signs"  => Array.wrap(base["signs"]) + Array.wrap(extension["signs"]),
        "timers" => Array.wrap(base["timers"]) + Array.wrap(extension["timers"]),
      )
      extension["local"].present? ? merged.merge("local" => extension["local"]) : merged
    end

    def self.normalize_trait(trait)
      type = trait["type"].to_s.downcase.presence || "string"
      {
        "name"    => trait["name"].to_s.strip,
        "type"    => type,
        "default" => cast_trait(type, trait["default"]),
      }
    end

    # The stored form of a trait of this type. Integers handed to a duration
    # are seconds; see Duration for the typed forms.
    def self.cast_trait(type, raw)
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

    def self.normalize_enchantments(raw, kind)
      enchantments = Array.wrap(raw["enchantments"])
      if kind == :enchantment
        forms = enchantments.first&.dig("forms") || raw["forms"]
        enchantments = [{ "name" => STANDALONE, "forms" => forms }]
      end
      enchantments.map { |enchantment|
        forms = Array.wrap(enchantment["forms"]).map { |form|
          form = { "name" => form } unless form.is_a?(::Hash)
          {
            "name"  => form["name"].to_s.strip,
            "start" => ::ActiveModel::Type::Boolean.new.cast(form["start"]) || false,
            "color" => form["color"].presence,
          }.compact
        }
        forms.first["start"] = true if forms.any? && forms.none? { |form| form["start"] }
        { "name" => enchantment["name"].to_s.strip, "forms" => forms }
      }
    end

    def self.normalize_shift(shift, enchantment_of, kind)
      routes = Array.wrap(shift["routes"]).map { |route|
        enchantment = route["enchantment"].presence
        enchantment ||= STANDALONE if kind == :enchantment
        enchantment ||= enchantment_of[route["to"].to_s]
        {
          "enchantment" => enchantment.to_s,
          "from"        => route["from"].to_s.strip,
          "to"          => route["to"].to_s.strip,
        }
      }
      {
        "name"     => shift["name"].to_s.strip,
        "cooldown" => Duration.seconds(shift["cooldown"]),
        "routes"   => routes,
        "disabled" => disabled(shift),
      }.compact
    end

    def self.normalize_sign(sign)
      parts = Array.wrap(sign["parts"]).map { |part|
        {
          "is"       => part["is"].presence&.to_s,
          "sign"     => part["sign"].presence&.to_s,
          "instance" => part["instance"].presence&.to_s,
          "held"     => Duration.seconds(part["held"]),
          "not"      => ::ActiveModel::Type::Boolean.new.cast(part["not"]) || nil,
        }.compact
      }
      mode = sign["mode"].to_s == "any" ? "any" : "all"
      { "name" => sign["name"].to_s.strip, "mode" => mode, "parts" => parts }
    end

    def self.normalize_timer(timer)
      at = timer["at"].to_h
      fallback = at["fallback"].presence&.then { |fb|
        { "sign" => direction(fb["sign"]), "amount" => amount(fb["amount"]) }.compact
      }
      {
        "name"      => timer["name"].to_s.strip,
        "while"     => timer["while"].presence&.to_s,
        "at"        => {
          "from"     => at["from"].presence&.to_s || "entered",
          "sign"     => direction(at["sign"]),
          "amount"   => amount(at["amount"]),
          "gap"      => amount(at["gap"]),
          "fallback" => fallback,
        }.compact,
        "every"     => amount(timer["every"]),
        "each_slot" => (true if ::ActiveModel::Type::Boolean.new.cast(timer["each_slot"])),
        "only_when" => timer["only_when"].presence&.to_s,
        "send"      => timer["send"].presence&.to_s,
        "progress"  => (true if ::ActiveModel::Type::Boolean.new.cast(timer["progress"])),
        "disabled"  => disabled(timer),
      }.compact
    end

    # Kept only when switched off, so a definition that never used it reads
    # the same as before.
    def self.disabled(item)
      true if ::ActiveModel::Type::Boolean.new.cast(item["disabled"])
    end

    def self.direction(raw)
      raw.to_s == "-" ? "-" : "+"
    end

    # A trait's name stays a name; anything else is a duration.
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
      @kind == :enchantment
    end

    def traits = Array.wrap(raw["traits"])
    def enchantments = Array.wrap(raw["enchantments"])
    def shifts = Array.wrap(raw["shifts"])
    def signs = Array.wrap(raw["signs"])
    def timers = Array.wrap(raw["timers"])
    def arcana_runes = Array.wrap(raw["methods"])
    def local = raw["local"].to_h

    def trait(name) = traits.find { |item| item["name"] == name.to_s }
    def enchantment(name) = enchantments.find { |item| item["name"] == name.to_s }
    def shift(name) = shifts.find { |item| item["name"] == name.to_s }
    def sign(name) = signs.find { |item| item["name"] == name.to_s }
    def timer(name) = timers.find { |item| item["name"] == name.to_s }
    def arcana_method(name) = instance_methods.find { |item| item["name"] == name.to_s }
    def class_method(name) = class_methods.find { |item| item["name"] == name.to_s }

    # Called on an instance (`whisper.quietFor(30)`, with Keyword.Self) or on
    # the archetype itself (`Pet.feedAll()`, a singleton).
    def instance_methods = arcana_runes.reject { |item| item["on"] == "class" }
    def class_methods = arcana_runes.select { |item| item["on"] == "class" }

    def form_names
      enchantments.flat_map { |enchantment| enchantment["forms"].pluck("name") }
    end

    def enchantment_of(form_name)
      enchantments.find { |enchantment|
        enchantment["forms"].any? { |item|
          item["name"] == form_name.to_s
        }
      }&.dig("name")
    end

    def start_form(enchantment_name)
      forms = enchantment(enchantment_name)&.dig("forms") || []
      (forms.find { |form| form["start"] } || forms.first)&.dig("name")
    end

    def form?(name) = form_names.include?(name.to_s)
    def sign?(name) = sign(name).present?

    # Other instances this definition reads. A change to any of them makes
    # each instance holding this definition look at its signs again.
    def instances_read
      signs.flat_map { |sign| sign["parts"].filter_map { |part| part["instance"] } }.uniq
    end

    # The getter Arcana reads an enchantment's form through: `.sleep_form` on
    # an archetype, `.form` on a standalone enchantment.
    def form_getter(enchantment_name)
      standalone? ? STANDALONE : "#{enchantment_name}_form"
    end

    def since_getter(enchantment_name)
      standalone? ? "since" : "#{enchantment_name}_since"
    end

    # Signs ordered so each comes after every sign it reads.
    def ordered_signs
      @ordered_signs ||= (
        done = []
        visit = ->(sign, path) {
          return if done.include?(sign)
          if path.include?(sign["name"])
            raise Error, "Signs read each other in a loop: #{(path + [sign["name"]]).join(" → ")}"
          end

          sign["parts"].each { |part|
            next if part["instance"] || part["sign"].blank?

            inner = sign(part["sign"])
            visit.call(inner, path + [sign["name"]]) if inner
          }
          done << sign
        }
        signs.each { |sign| visit.call(sign, []) }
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

    # Every method name Arcana gets from this definition, with what made it.
    def generated_methods
      list = []
      enchantments.each { |enchantment|
        list << [form_getter(enchantment["name"]), "enchantment #{enchantment["name"]}"]
        list << [since_getter(enchantment["name"]), "enchantment #{enchantment["name"]}"]
      }
      form_names.each { |form| list << ["#{form}?", "form #{form}"] }
      signs.each { |sign| list << ["#{sign["name"]}?", "sign #{sign["name"]}"] }
      shifts.each { |shift| list << ["#{shift["name"]}!", "shift #{shift["name"]}"] }
      traits.each { |trait|
        list << [trait["name"], "trait #{trait["name"]}"]
        list << ["#{trait["name"]}!", "trait #{trait["name"]}"]
      }
      instance_methods.each { |method| list << [method["name"], "method #{method["name"]}"] }
      list
    end

    # The names an archetype answers to itself: the finders and its singletons.
    def generated_class_methods
      list = %w[find create all].map { |name| [name, "every archetype"] }
      class_methods.each { |method| list << [method["name"], "method #{method["name"]}"] }
      list
    end

    def errors
      @errors ||= collect_errors
    end

    def valid?
      errors.empty?
    end

    # What stops an instance being made: somewhere to stand in every
    # enchantment. An archetype itself can be saved half-built and filled in
    # on its page, so this is checked only when an instance is made.
    def instance_errors
      enchantments.filter_map { |enchantment|
        next if enchantment["forms"].any?

        label = standalone? ? "This enchantment" : "Enchantment `#{enchantment["name"]}`"
        "#{label} needs a form before it can have an instance"
      }
    end

    private

    def collect_errors
      list = []
      list.concat(name_errors)
      list.concat(shift_errors)
      list.concat(sign_errors)
      list.concat(timer_errors)
      list.concat(trait_errors)
      list.concat(method_errors)
      list.concat(local_errors)
      list.concat(order_errors) if list.empty?
      list
    end

    def name_errors
      named = {
        "enchantment" => standalone? ? [] : enchantments.pluck("name"),
        "form"        => form_names,
        "sign"        => signs.pluck("name"),
        "shift"       => shifts.pluck("name"),
        "trait"       => traits.pluck("name"),
        "timer"       => timers.pluck("name"),
      }
      list = []
      named.each { |what, names|
        names.each { |name|
          list << "Every #{what} needs a name" if name.blank?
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
      # Enchantments and signs share the invocation payload's keys; forms,
      # signs and the rest share the generated method names.
      clash = (named["enchantment"] & named["sign"])
      clash.each { |name| list << "`#{name}` is both an enchantment and a sign" }
      generated_class_methods.group_by(&:first).each { |method, sources|
        next if sources.length < 2

        from = sources.map(&:last).uniq.join(" and ")
        list << "`.#{method}` on the archetype would come from both #{from}"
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

    def shift_errors
      shifts.flat_map { |shift|
        list = []
        label = "Shift `#{shift["name"]}`"
        list << "#{label} goes nowhere" if shift["routes"].empty?
        shift["routes"].each { |route|
          forms = enchantment(route["enchantment"])&.dig("forms")&.pluck("name")
          if forms.nil?
            list << "#{label} names no enchantment for `#{route["to"]}`"
            next
          end
          unless route["to"].in?(forms)
            list << "#{label} goes to `#{route["to"]}`, not a #{route["enchantment"]} form"
          end
          next if route["from"] == "*" || route["from"].in?(forms)

          list << "#{label} starts from `#{route["from"]}`, not a #{route["enchantment"]} form"
        }
        list
      }
    end

    def sign_errors
      signs.flat_map { |sign|
        list = []
        label = "Sign `#{sign["name"]}`"
        list << "#{label} has nothing to read" if sign["parts"].empty?
        sign["parts"].each { |part|
          if part["is"].blank? && part["sign"].blank?
            list << "#{label} has a part that names no form or sign"
          elsif part["instance"].blank? && part["is"].present? && !form?(part["is"])
            list << "#{label} reads `#{part["is"]}`, which is not a form"
          elsif part["instance"].blank? && part["sign"].present? && !sign?(part["sign"])
            list << "#{label} reads `#{part["sign"]}`, which is not a sign"
          end
        }
        list
      }
    end

    def timer_errors
      timers.flat_map { |timer|
        list = []
        label = "Timer `#{timer["name"]}`"
        if timer["while"].present? && !form?(timer["while"]) && !sign?(timer["while"])
          list << "#{label} runs while `#{timer["while"]}`, which is not a form or sign"
        end
        from = timer.dig("at", "from")
        unless from == "entered" || timer(from) || trait_of_type(from, %w[date schedule])
          list << "#{label} is measured from `#{from}`, not a timer or a date or schedule trait"
        end
        amounts = [
          timer.dig("at", "amount"),
          timer.dig("at", "gap"),
          timer["every"],
          timer.dig("at", "fallback", "amount"),
        ]
        amounts.each { |amount|
          next unless amount.is_a?(::String)
          next if trait_of_type(amount, %w[duration])

          list << "#{label} uses `#{amount}`, which is not a duration trait"
        }
        if timer.dig("at", "gap") && !trait_of_type(from, %w[schedule])
          list << "#{label} has a gap, which only a schedule trait uses"
        end
        if timer["each_slot"] && !trait_of_type(from, %w[schedule])
          list << "#{label} goes off at each time on a list, which only a schedule trait has"
        end
        if timer["each_slot"] && timer["every"]
          list << "#{label} can't both repeat every so often and go off at each time on its list"
        end
        if timer["every"].is_a?(::Integer) && timer["every"] < MIN_EVERY
          list << "#{label} repeats more often than once a minute"
        end
        if timer["only_when"].present? && !form?(timer["only_when"]) && !sign?(timer["only_when"])
          list << "#{label} waits for `#{timer["only_when"]}`, which is not a form or sign"
        end
        if timer["send"].present? && !shift(timer["send"])
          list << "#{label} sends `#{timer["send"]}`, which is not a shift"
        end
        list
      }
    end

    def trait_errors
      traits.flat_map { |trait|
        list = []
        label = "Trait `#{trait["name"]}`"
        unless trait["type"].in?(TRAIT_TYPES)
          list << "#{label} has an unknown type `#{trait["type"]}`"
        end
        times = Array.wrap(trait["default"])
        if trait["type"] == "schedule" && !times.all? { |time| time.match?(TIME_RX) }
          list << "#{label} holds a time that isn't HH:MM"
        end
        list
      }
    end

    def method_errors
      arcana_runes.flat_map { |method|
        list = []
        list << "Method `#{method["name"]}` must start lowercase" unless method["name"].match?(METHOD_RX)
        list << "Method `#{method["name"]}` names no sigil" if method["spell"].blank?
        list
      }
    end

    def order_errors
      ordered_signs
      ordered_timers
      []
    rescue Error => e
      [e.message]
    end

    def local_errors
      return [] if local.blank?

      list = []
      Array.wrap(local["presses"]).each { |press|
        label = "Hearth press `#{press["button"]}`"
        list << "Every hearth press needs the spell its button casts" if press["button"].blank?
        list << "#{label} has nothing to do" if press["choose"].blank?
        Array.wrap(press["choose"]).each { |choice|
          list.concat(local_step_errors(label, choice))
          if choice["when"].present? && !form?(choice["when"]) && !sign?(choice["when"])
            list << "#{label} looks at `#{choice["when"]}`, which is not a form or sign"
          end
        }
      }
      Array.wrap(local["triggers"]).each { |trigger|
        label = "Hearth trigger `#{trigger["entity"] || trigger["event"]}`"
        if trigger["entity"].blank? && trigger["event"].blank?
          list << "Every hearth trigger needs a Home Assistant entity or event"
        end
        if trigger["entity"].present? && !trigger["entity"].match?(ENTITY_RX)
          list << "#{label} isn't an entity id like binary_sensor.doggy_door"
        end
        list << "#{label} changes nothing" if trigger["shift"].blank? && trigger["traits"].blank?
        if trigger["instance"].present?
          unless instances_read.any? { |name| name.casecmp?(trigger["instance"]) }
            list << "#{label} moves #{trigger["instance"]}, which no sign here reads"
          end
        else
          list.concat(local_step_errors(label, trigger))
        end
      }
      Array.wrap(local["effects"]).each { |effect|
        names = effect.slice("on", "off", "timer").compact
        label = "Hearth effect `#{names.values.first}`"
        list << "Every hearth effect needs one form, sign or timer it answers" if names.length != 1
        %w[on off].each { |key|
          next if effect[key].blank? || form?(effect[key]) || sign?(effect[key])

          list << "#{label} answers `#{effect[key]}`, which is not a form or sign"
        }
        if effect["timer"].present? && !timer(effect["timer"])
          list << "#{label} answers `#{effect["timer"]}`, which is not a timer"
        end
        notes = effect["sound"]
        if notes.present? && !(notes.is_a?(::Array) && notes.all? { |note| note_ok?(note) })
          list << "#{label} has a sound that isn't [[ms, hz, volume, wave], ...]"
        end
        hass = effect["hass"]
        if hass && (hass["domain"].blank? || hass["service"].blank?)
          list << "#{label} calls Home Assistant without a domain and service"
        end
      }
      list
    end

    def note_ok?(note)
      note.is_a?(::Array) && note.length.between?(2, 4) && note.first(3).all?(::Numeric)
    end

    def local_step_errors(label, step)
      list = []
      if step["shift"].present? && !shift(step["shift"])
        list << "#{label} sends `#{step["shift"]}`, which is not a shift"
      end
      step["traits"].to_h.each { |name, value|
        list << "#{label} sets `#{name}`, which is not a date trait" unless trait_of_type(name, %w[date])
        unless value.match?(TRAIT_VALUE_RX)
          list << "#{label} sets `#{name}` to `#{value}`; it takes now or +<duration trait>"
          next
        end
        amount = value.delete_prefix("+")
        if value.start_with?("+") && !trait_of_type(amount, %w[duration])
          list << "#{label} counts from `#{amount}`, which is not a duration trait"
        end
      }
      list
    end

    def trait_of_type(name, types)
      trait(name)&.then { |trait| trait["type"].in?(types) }
    end
  end
end

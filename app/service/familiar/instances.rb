module Familiar
  # The Arcana instances a household keeps (a pet, a kennel, a gate), found by
  # name, and the one way the familiar's talents change them. Every change goes
  # through Enchantments::Engine, the same as an Arcana line or a page button,
  # so the attuned spells run exactly as they would for anything else. What
  # the model reads back is Familiar::Instances::View.
  module Instances
    module_function

    TIMER_ACTIONS = %i[set_timer move_timer skip_timer restart_timer].freeze
    TRAIT_ACTIONS = %i[set_trait reset_trait].freeze
    CHANGES = [:shift, *TIMER_ACTIONS, *TRAIT_ACTIONS].freeze

    # Household-wide: the dog is one person's row and everyone in the house
    # asks about her.
    def instances(user)
      ::Instance.where(user_id: user.chore_household_user_ids).includes(:archetype)
    end

    # Case, spaces, underscores and a possessive don't matter: "the laundry
    # gate", "LaundryGate" and "Whisper's" all find theirs. The asker's own
    # instance wins over a housemate's of the same name.
    def find(user, name)
      wanted = squash(name.to_s.sub(/['\u2019]s\z/i, "").sub(/\Athe\s+/i, ""))
      return nil if wanted.blank?

      found = instances(user).select { |object| squash(object.name) == wanted }
      found.find { |object| object.user_id == user.id } || found.first
    end

    def squash(text)
      text.to_s.downcase.gsub(/[^a-z0-9]/, "")
    end

    def names(user)
      instances(user).map(&:name).sort
    end

    def missing!(user, name)
      known = names(user)
      raise "nothing their house tracks is called #{name.to_s.inspect} - it tracks nothing yet" if known.empty?

      raise "nothing their house tracks is called #{name.to_s.inspect} - it tracks #{known.join(", ")}"
    end

    # What a call names, spelled the way the definition spells it.
    def item_name(raw)
      raw.to_s.strip.downcase.gsub(/[\s-]+/, "_")
    end

    # Raises, with the names that do exist, when the call can't be carried out
    # as asked. Returns the canonical name it acts on.
    def check!(object, action, payload)
      spec = object.spec
      name = item_name(payload[:name])
      kind = (
        if action == :shift
          :shift
        elsif TIMER_ACTIONS.include?(action)
          :timer
        else
          :trait
        end
      )
      options = spec.public_send(:"#{kind}s").pluck("name")
      raise "#{action} needs `name`: one of #{object.name}'s #{kind}s - #{options.join(", ")}" if name.blank?
      unless options.include?(name)
        raise "#{object.name} has no #{kind} `#{name}`. Its #{kind}s: #{options.join(", ").presence || "none"}"
      end
      if spec.public_send(kind, name)["disabled"]
        raise "The #{kind} #{name} is switched off on #{object.archetype_name}, so it does nothing"
      end

      case action
      when :set_timer then raise "set_timer needs `at`, the time it should go off" if payload[:at].blank?
      when :move_timer
        raise "move_timer needs `minutes` - positive for later, negative for earlier" if payload[:minutes].to_i.zero?
      when :set_trait then check_trait!(object, spec.trait(name), payload[:value])
      when :restart_timer
        anchor = spec.timer(spec.timer(name).dig("at", "from"))
        raise "#{name} is measured from #{anchor["name"]}; restart #{anchor["name"]} instead" if anchor
      end
      name
    end

    def check_trait!(object, definition, raw)
      label = "#{object.name}'s #{definition["name"]}"
      raise "set_trait needs `value`" if raw.to_s.strip.empty?

      readable = (
        case definition["type"]
        when "duration" then ::Enchantments::Duration.typed(raw.to_s)&.negative? == false
        when "schedule"
          times = ::Enchantments::Definition.schedule_times(raw)
          times.all? { |time| time.match?(::Enchantments::Definition::TIME_RX) }
        when "number" then raw.to_s.strip.match?(/\A-?\d+(\.\d+)?\z/)
        when "boolean" then raw.to_s.strip.match?(/\A(true|false|yes|no|on|off)\z/i)
        when "date" then (::Time.zone.parse(raw.to_s) rescue nil).present?
        else true
        end
      )
      return if readable

      shape = {
        "duration" => "a length like 30m, 90m or 1h30m",
        "schedule" => "times of day like 12:00 17:00 22:00",
        "number"   => "a number",
        "boolean"  => "true or false",
        "date"     => "a date and time",
      }[definition["type"]]
      raise "#{label} is #{shape}, not #{raw.to_s.inspect}"
    end

    # -- Changing ------------------------------------------------------------

    # Carries out a change and reports the instance as it now stands. `revert`
    # puts the whole row back the way it was, which a dispel applies through
    # Familiar::Reverter; the walk restores the wake-up vow the engine moved
    # alongside it, since that row is on the dispel allowlist.
    def change!(object, payload, ctx)
      action = payload[:action].to_s.to_sym
      name = payload[:name].to_s
      object.reload
      before = object.data.deep_dup
      engine = ::Enchantments::Engine.new(object)
      moved = (
        case action
        when :shift then engine.shift!(name)
        when :set_timer then engine.set_timer!(name, ctx.resolve_time(payload[:at]))
        when :move_timer then engine.move_timer!(name, payload[:minutes].to_i * 60)
        when :skip_timer then engine.skip_timer!(name)
        when :restart_timer then engine.restart_timer!(name)
        when :set_trait then engine.set_trait!(name, trait_for(object, name, payload[:value], ctx))
        when :reset_trait then engine.reset_trait!(name)
        else raise "#{action} isn't a change"
        end
      )
      object.reload
      changed = moved != false && object.data != before
      {
        instance: object.name,
        did:      did(action, name, payload),
        changed:  changed,
        timer:    (View.timer(object, name, ctx.user) if TIMER_ACTIONS.include?(action)),
        now:      View.call(object, ctx.user),
        how:      changed ? CHANGED_HOW : unchanged_how(object, action, name),
        revert:   (revert_for(object, before) if changed),
      }.compact
    end

    CHANGED_HOW = "It's done, and `now` is the instance as it stands after the change - every time in it " \
                  "is already their local clock. Say what changed from those times, briefly; never " \
                  "work a time out yourself.".freeze

    def unchanged_how(object, action, name)
      reason = (
        if action == :shift
          "no route of `#{name}` starts from where #{object.name} is now (see `now`), or it was " \
            "sent moments ago and is cooling down"
        elsif TIMER_ACTIONS.include?(action)
          timer = object.spec.timer(name)
          "`#{name}` isn't running#{" - it only runs while #{timer["while"]}" if timer&.dig("while")}"
        else
          "`#{name}` already held that"
        end
      )
      "Nothing changed: #{reason}. Tell them plainly it was already that way; don't say it's done."
    end

    # Dates are read on their wall clock, the same as any time the model
    # writes. Everything else is handed over as typed and cast by the engine.
    def trait_for(object, name, raw, ctx)
      object.spec.trait(name)&.dig("type") == "date" ? ctx.resolve_time(raw.to_s) : raw.to_s
    end

    def did(action, name, payload)
      case action
      when :shift then "sent #{name}"
      when :set_timer then "set #{name}"
      when :move_timer
        minutes = payload[:minutes].to_i
        "moved #{name} #{::Enchantments::Duration.format(minutes.abs * 60)} #{minutes.negative? ? "earlier" : "later"}"
      when :skip_timer then "skipped #{name}"
      when :restart_timer then "restarted #{name}"
      when :set_trait then "set #{name} to #{payload[:value]}"
      when :reset_trait then "reset #{name}"
      end
    end

    def revert_for(object, before)
      {
        op:      :updated,
        model:   :Instance,
        id:      object.id,
        before:  { "data" => before },
        summary: "state of #{object.name}",
      }
    end
  end
end

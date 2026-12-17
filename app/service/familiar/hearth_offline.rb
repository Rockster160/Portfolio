module Familiar
  # What a hearth tablet needs to keep an instance moving by itself while the
  # server can't be reached, and what it sends back once it can.
  #
  # An instance opts in with a `local` block on its definition (see
  # Enchantments::Definition): the hearth groups that carry it, how a press of
  # one of its spell buttons changes it, the Home Assistant events that change
  # it, and what the tablet does when a form, sign or timer comes up. The
  # tablet runs the same engine over the same data (enchantment_engine.js), acts
  # on a press at once, and queues the press for here.
  #
  # A press sent here names the button's spell and the choice the tablet took,
  # never a shift of its own: what that choice does is read from the
  # definition as it is here, so a tablet can't make an instance do anything its
  # definition doesn't already say.
  #
  # Home Assistant triggers are never sent. The server hears the same device
  # through Home Assistant's own queue, so a trigger sent from here as well
  # would move a toggle twice.
  module HearthOffline
    class NotFound < StandardError; end
    class Refused < StandardError; end

    module_function

    # Everything the tablet needs: each instance this hearth carries and every
    # instance their signs read, with the definition laid out, the data as it
    # stands, and the order signs and timers are worked out in.
    def bundle(hearth)
      owner = hearth.user
      carried = carried_instances(hearth)
      read = read_instances(owner, carried)
      {
        server_time: Time.current.utc.iso8601(3),
        timezone:    owner.timezone.presence || Time.zone.tzinfo.name,
        instances:   (carried + read).map { |instance| instance_wire(instance, carried: carried.include?(instance)) },
        buttons:     button_spells(hearth),
      }
    end

    # Applies one press the tablet already acted on, as of when it was made.
    # `key` makes it happen once, however many times it's sent.
    #
    # The shift and traits land at the press's moment, so its timers count
    # from then. The log goes in with that moment too, which is what tells the
    # spell watching those events that the change it would make is already
    # made. Then the button's spell is cast unpressed, which only redraws its
    # tile for what the instance is now.
    def apply(hearth:, instance_name:, button:, choice:, at:, key:, actor: nil)
      raise Refused, "the press has no id" if key.blank?

      instance = carried_instances(hearth).find { |item| item.name.casecmp?(instance_name.to_s) }
      raise NotFound, "this hearth carries no #{instance_name}" if instance.nil?

      step = press_step(instance, button, choice)
      return { status: :duplicate } unless OnceKey.claim("hearth-offline:#{key}")

      begin
        at = [at || Time.current, Time.current].min
        traits = resolved_traits(instance, step["traits"], at)
        status = ::Enchantments::Engine.new(instance).apply_at!(at, shift: step["shift"], traits: traits)
        log_event(instance, step["log"], at, actor) if status != :superseded && step["log"].present?
        redraw_button(hearth, button, actor)
        { status: status }
      rescue StandardError
        OnceKey.where(key: "hearth-offline:#{key}").delete_all
        raise
      end
    end

    # Tells every hearth that could be carrying this instance what it is now,
    # so a change made here (a Home Assistant button, Arcana, the Familiar)
    # reaches the tablets without them asking.
    def changed(instance)
      return unless carried_anywhere?(instance)

      users = [instance.user_id] + Array(instance.user.chore_household_user_ids)
      payload = {
        id:      :enchantments,
        channel: :enchantments,
        data:    { instance: instance_wire(instance, carried: local_of(instance).present?) },
      }
      ::User.where(id: users.uniq).find_each { |user| ::MonitorChannel.broadcast_to(user, payload) }
    rescue StandardError => e
      # A tablet that misses this catches up on its next fetch; the change
      # that set it off has already been made and must not fail now.
      ::Rails.logger.warn("[HearthOffline] broadcast failed for #{instance.name}: #{e.message}")
    end

    def carried_instances(hearth)
      tags = hearth.chore_tags.map(&:downcase)
      return [] if tags.empty?

      ::Instance.where(user_id: hearth.user_id).includes(:archetype).select { |instance|
        local_of(instance)["hearth_tags"].to_a.any? { |tag| tags.include?(tag.downcase) }
      }
    end

    def read_instances(owner, carried)
      names = carried.flat_map(&:reads_instances).uniq - carried.map { |item| item.name.downcase }
      return [] if names.empty?

      ::Instance.where(user_id: owner.id).where("lower(name) IN (?)", names).includes(:archetype).to_a
    end

    def instance_wire(instance, carried:)
      spec = instance.spec
      definition = ::Enchantments::Definition.merge(instance.archetype.definition, instance.definition)
      definition = definition.except("local", "methods") unless carried
      {
        name:       instance.name,
        archetype:  instance.archetype_name,
        carried:    carried,
        definition: definition,
        order:      {
          signs:  spec.ordered_signs.pluck("name"),
          timers: spec.ordered_timers.pluck("name"),
        },
        data:       instance.data,
        created_at: instance.created_at&.utc&.iso8601(3),
      }
    end

    # Which spell each of this hearth's spell buttons casts, by button id: how
    # the tablet finds the press a button stands for.
    def button_spells(hearth)
      tags = hearth.chore_tags.reject { |tag| tag.casecmp?(::Conversation::HEARTH_ALL_TAG) }
      return {} if tags.empty?

      hearth.user.hearth_spell_buttons.for_hearth(tags).includes(:spell).to_h { |button|
        [button.id.to_s, button.spell&.name]
      }.compact
    end

    def local_of(instance)
      instance.definition.to_h["local"].to_h
    end

    def carried_anywhere?(instance)
      return true if local_of(instance)["hearth_tags"].present?

      ::Instance.where(user_id: instance.user_id).reading(instance.name.downcase).any? { |reader|
        local_of(reader)["hearth_tags"].present?
      }
    end

    def press_step(instance, button, choice)
      press = local_of(instance)["presses"].to_a.find { |item| item["button"].to_s.casecmp?(button.to_s) }
      raise NotFound, "#{instance.name} has no press for #{button}" if press.nil?

      step = press["choose"].to_a[choice.to_i] if choice.to_s.match?(/\A\d+\z/)
      raise Refused, "#{button} has no choice #{choice}" if step.nil?

      step
    end

    # "now" is the press's moment; "+quiet_length" is that long after it.
    def resolved_traits(instance, traits, at)
      spec = instance.spec
      current = instance.data.to_h["traits"].to_h
      traits.to_h.to_h { |name, value|
        if value == "now"
          [name, at]
        else
          amount_name = value.delete_prefix("+")
          default = spec.trait(amount_name)&.dig("default")
          amount = current.key?(amount_name) ? current[amount_name] : default
          [name, at + amount.to_i.seconds]
        end
      }
    end

    def log_event(instance, notes, at, actor)
      name = local_of(instance)["log_name"].presence || instance.name
      event = ::ActionEvent.create!(user: instance.user, name: name, notes: notes, timestamp: at)
      ::ActionEventNotifier.notify(instance.user, event, :added, auth: :cast, auth_id: actor&.id)
    end

    def redraw_button(hearth, spell_name, actor)
      button = hearth.user.hearth_spell_buttons.joins(:spell).find_by(spells: { name: spell_name })
      spell = button&.spell
      return if spell.nil?

      ::Arcana::Casting.async_call(
        spell.user, spell.code, { "execute" => false, "hearth_id" => hearth.id },
        spell: spell, auth: :cast, auth_id: actor&.id
      )
    end
  end
end

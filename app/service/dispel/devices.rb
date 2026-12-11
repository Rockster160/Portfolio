module Dispel
  # Things outside the database an interaction changed, through one adapter per
  # integration. Each adapter reads the state before it writes and records the
  # pair; a write that leaves the state where it was records nothing, so an
  # already-high fan has nothing to dispel.
  #
  # Putting one back reads it again first: still what the interaction left →
  # write the old state; anything else → somebody changed it since, keep it.
  module Devices
    module_function

    def adapters
      {
        "hass"       => Hass,
        "tesla"      => Tesla,
        "navigation" => Navigation,
      }
    end

    def revert(effect)
      adapter = adapters[effect.target_type]
      return [:skipped, "Kept the #{effect.title}, it can't be put back"] if adapter.nil?

      adapter.revert(effect)
    end

    def record(type, id, before:, after:, label:)
      return if before.nil? || before == after

      ::Interaction.current&.record_effect!(
        kind:        :device,
        op:          :written,
        target_type: type,
        target_id:   id,
        before:      before,
        after:       after,
        label:       label,
      )
    end

    # Something that left the house and can't be called back - a print, a
    # text, a push, a request to a service nothing here knows how to dispel.
    # Kept only so the reply can say so.
    def one_way(type, label)
      return if ::Interaction.current.nil? || ::Dispel.reverting?

      ::Interaction.current.record_effect!(
        kind:        :one_way,
        op:          :sent,
        target_type: type,
        label:       label,
      )
    end
  end
end

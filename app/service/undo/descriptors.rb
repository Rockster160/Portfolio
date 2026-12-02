module Undo
  # The bridge for Buddy tools whose rows aren't on the allowlist yet (boxes,
  # job notes, glossary terms...). Each one already hands back a `revert:`
  # descriptor that Buddy::Reverter knows how to apply, so the descriptor is
  # kept as the effect and put back through it. As those models become
  # Undoable, their tools stop needing one and this shrinks.
  module Descriptors
    module_function

    # Called with the tool's result once it has run. Models already on the
    # allowlist are skipped: their rows were captured as they were written,
    # and recording both would put them back twice.
    def record(interaction, data)
      return if interaction.nil? || !data.is_a?(Hash)

      Buddy::Reverter.descriptors(data).each { |descriptor|
        descriptor = Buddy::Reverter.normalize(descriptor)
        next unless Buddy::Reverter.reversible?(descriptor)
        next if covered?(descriptor)

        write(interaction, descriptor)
      }
    end

    def revert(effect)
      descriptor = effect.before.to_h
      inverse = inverse_of(descriptor)
      Buddy::Reverter.call(descriptor)
      write(Interaction.current, inverse) if inverse
      :applied
    rescue RuntimeError => e
      [:skipped, "Kept the #{effect.title}, #{e.message}"]
    end

    def covered?(descriptor)
      model = Buddy::Reverter::MODELS[descriptor[:model].to_s]
      ::Undoable.allowed?(model&.safe_constantize)
    end

    def write(interaction, descriptor)
      interaction&.record_effect!(
        kind:        :descriptor,
        op:          :written,
        target_type: descriptor[:model] || descriptor["model"],
        target_id:   descriptor[:id] || descriptor["id"],
        before:      descriptor.as_json,
        label:       label_for(descriptor),
      )
    end

    # A descriptor's summary says what undoing it does ("removed the Shower
    # log"); the thing itself is what follows the verb.
    def label_for(descriptor)
      summary = (descriptor[:summary] || descriptor["summary"]).to_s
      summary.sub(/\A(removed|deleted|put|unmarked|unlearn)\s+(the\s+)?/i, "")
    end

    # The descriptor that puts back what applying this one takes away, read
    # BEFORE it is applied. A create's comes from Reverter; an update's is the
    # same columns as they stand now.
    def inverse_of(descriptor)
      descriptor = Buddy::Reverter.normalize(descriptor)
      case descriptor[:op].to_s
      when "created" then Buddy::Reverter.inverse(descriptor)
      when "updated"
        record = Buddy::Reverter.find_record(descriptor)
        keys = descriptor[:before].to_h.keys.map(&:to_s)
        return if record.nil? || descriptor[:model].to_s.in?(%w[ByteConversation HotLinks])

        descriptor.merge(before: record.attributes.slice(*keys)).as_json
      end
    end
  end
end

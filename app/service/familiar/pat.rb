module Familiar
  # Somebody tapped the pet. Unless it's asleep, it flashes something fun
  # (Faces::TAPPED) for a moment, its mood eases a little lighter underneath, and on a hearth whatever
  # dream it was showing is put away until the next draw or a newer dream.
  #
  # The lighter mood is a nudge of the reading the current face stands for,
  # kept beside it so taps in a row add up: the first one off neutral rarely
  # changes the face, a few more land somewhere happier. Once anything else
  # moves the mood, the kept reading no longer matches and the next tap starts
  # from the new face.
  module Pat
    module_function

    LIGHT = { warmth: 0.85, play: 0.6, weight: 0.15, strain: 0.0 }.freeze
    PULL = 0.2
    READING = "pat_reading".freeze

    # { expression:, flash:, dream_dismissed_at: } as broadcast to every screen
    # showing the conversation.
    def call(conversation, at: Time.current)
      theme = conversation.familiar_theme
      mood = lighter(conversation)
      meta = conversation.metadata.to_h
      meta = meta.merge(READING => mood && { "face" => mood[:face].to_s, "reading" => mood[:reading] })
      meta = meta.merge("dream_dismissed_at" => at.iso8601(3)) if conversation.hearth?
      conversation.update!(metadata: meta)
      ::Familiar::ExpressionState.set(conversation, mood[:face]) if mood && mood[:face].to_s != conversation.familiar_expression.to_s

      asleep = ::Familiar::Faces::SYSTEM.include?(conversation.familiar_expression.to_s.to_sym)
      result = {
        expression:         conversation.familiar_expression.to_s,
        flash:              asleep ? nil : (::Familiar::Faces::TAPPED & ::Familiar::Faces.selectable(theme)).sample&.to_s,
        dream_dismissed_at: conversation.dream_dismissed_at&.iso8601(3),
      }
      broadcast(conversation, result)
      # A yelling pet is told it was heard.
      ::Familiar::HearthYell.clear!(conversation) if conversation.hearth?
      result
    end

    # The face a little lighter than the current one, and the reading it was
    # chosen from. Nil when the pet is wearing something that isn't a mood
    # (asleep), which a tap doesn't talk it out of.
    def lighter(conversation)
      theme = conversation.familiar_theme
      current = conversation.familiar_expression.presence || ::Familiar::Faces.default
      kept = conversation.metadata.to_h[READING].to_h
      reading = kept["reading"].to_h.symbolize_keys if kept["face"].to_s == current.to_s
      reading ||= ::Familiar::Faces.profile(current, theme)&.slice(*::Familiar::Faces::AXES)
      return nil if reading.blank?

      lighter = ::Familiar::Faces::AXES.to_h { |axis|
        value = reading[axis].to_f
        [axis, (value + ((LIGHT[axis] - value) * PULL)).round(3)]
      }
      skip = ::Familiar::Faces::IRRITATED + ::Familiar::Faces::TENDER
      face = ::Familiar::Faces.nearest(theme, lighter, skip:)
      face && { face:, reading: lighter }
    end

    # Everyone who can see the conversation: a shared hearth's whole household,
    # else its owner.
    def broadcast(conversation, result)
      owner = conversation.user
      viewers = conversation.hearth? && conversation.shared? ? owner.chore_household_user_ids : [owner.id]
      data = { kind: :familiar_pat, conversation_id: conversation.id, **result }
      ::User.where(id: viewers).find_each do |viewer|
        ::MonitorChannel.broadcast_to(viewer, { id: :familiar, channel: :familiar, data: })
      end
    rescue StandardError => e
      Rails.logger.warn("[Familiar] pat broadcast failed: #{e.class}: #{e.message}")
    end
  end
end

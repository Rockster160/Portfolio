module Familiar
  # Central point for the pet's expression. Two distinct concepts live here,
  # and keeping them separate is the whole point:
  #
  #   * The MOOD — `conversations.familiar_expression`. A persistent face that
  #     stays put until something DELIBERATELY changes it: a `[[mood: X]]`
  #     marker, an explicit check-in, or sleep/wake. It does NOT drift back to a
  #     default on its own. `set` is the only path that writes the column. Mood
  #     is per-conversation — each Familiar thread rests on its own face.
  #
  #   * "thinking" — a TRANSIENT overlay shown while a turn is in flight. It is
  #     never written to the column (so it can't clobber the stored mood) and
  #     never persists: the client drops it the instant reply text starts
  #     streaming, and `settle!` is a server-side backstop that re-asserts the
  #     stored mood at turn end.
  #
  # Broadcasts carry `transient:` so the client knows which concept it's being
  # told about: `transient: true` → overlay only (don't touch stored mood);
  # `transient: false` → a real mood the client should remember and rest on.
  # They also carry `conversation_id` so the client only paints the face when
  # that thread is the one on screen.
  module ExpressionState
    module_function

    # Turn starting: show the "thinking" overlay without touching the mood.
    def thinking!(conversation)
      return if conversation.nil?

      broadcast(conversation, :thinking, transient: true)
    end

    # A greeting gesture: the pet waves. Transient exactly like `thinking` —
    # never written to the column, cleared back to the stored mood by `settle!`
    # at turn end — so it shows through the greeting reply and then the pet rests
    # on its real mood. Only sent when this pet has wave art, so one without
    # simply doesn't wave rather than painting its neutral face; drop in a
    # `face_wave.png` later and it waves with no code change.
    def wave!(conversation)
      return if conversation.nil?
      return unless can_wave?(conversation)

      broadcast(conversation, :wave, transient: true)
    end

    # The turn-start overlay for a greeting turn: wave if the pet can, otherwise
    # the ordinary thinking overlay. A briefing and a greet-back both open on a
    # greeting (see Familiar::Personality), so this is the face while one is written.
    def greet!(conversation)
      return if conversation.nil?

      can_wave?(conversation) ? wave!(conversation) : thinking!(conversation)
    end

    # Does this pet have the wave gesture drawn? (Gated the same way the thinking
    # overlay is: a pet with no art for it just doesn't do it.)
    def can_wave?(conversation)
      Familiar::Faces.valid?(conversation.familiar_theme, :wave)
    end

    # Turn ended (or any point we want the pet off "thinking"): re-assert the
    # stored mood so the client drops the overlay. The mood itself is unchanged
    # — this never picks a default, it just echoes what's already persisted.
    def settle!(conversation)
      return if conversation.nil?

      broadcast(conversation, conversation.familiar_expression, transient: false)
    end

    # Put a named face on, if this pet has it and isn't already wearing it.
    #
    # Lived in Familiar::SideEffects as `apply_mood` while the model set the face
    # by emitting `[[mood:]]`. It doesn't any more, and a mood helper inside the
    # module for markers-the-model-emits was the leftover shape of that. The
    # callers left are the ones that were never the model: a canned ritual
    # announcement and a proposal line, both of which come with a face already
    # chosen in Ruby.
    def wear(conversation, expression)
      return if conversation.nil?

      face  = expression.to_s.downcase.strip
      theme = conversation.familiar_theme
      # `selectable?` not `valid?` — a delivered mood may never be a
      # system/transitional face (e.g. `thinking`). Those would leave the pet
      # resting on a non-mood face.
      return unless Familiar::Faces.selectable?(theme, face)
      return if conversation.familiar_expression == face

      set(conversation, face)
    end

    # Persist + broadcast a real mood change. The ONLY writer of the column.
    # Used by `[[mood:]]` markers, check-ins, and sleep/wake.
    def set(conversation, expression)
      return if conversation.nil?

      expression = expression.to_s
      # Validate against the faces THIS conversation's theme actually renders —
      # Byte and Moss have different sets, so a single hardcoded list would
      # either reject valid faces or accept ones that render blank.
      return unless Familiar::Faces.valid?(conversation.familiar_theme, expression)

      conversation.update_column(:familiar_expression, expression)
      broadcast(conversation, expression, transient: false)
    end

    # Back to resting after a stretch of silence (FamiliarExpressionResetWorker).
    #
    # The mood is deliberately persistent — it stays where a check-in, a marker,
    # or sleep put it rather than drifting on its own, because a face that
    # changes unprompted reads as a glitch (that was the old cycler job). But a
    # mood set an hour ago has stopped being a mood and become a leftover, so
    # after a lull the pet rests rather than holding an expression about a
    # conversation that ended.
    def reset!(conversation)
      return if conversation.nil?
      return if conversation.familiar_expression.to_s == Familiar::Faces.default.to_s

      set(conversation, Familiar::Faces.default)
    end

    # Back-compat shim for the old event-based callers. Turn start shows the
    # thinking overlay; every other event just settles the pet back onto its
    # stored mood. No event forces a mood any more — the mood persists until
    # a marker / check-in / sleep explicitly moves it. (This is the fix for
    # "the face changed for a second then reverted": nothing reverts it now.)
    def transition!(conversation, event, **_opts)
      return if conversation.nil?

      event.to_sym == :turn_started ? thinking!(conversation) : settle!(conversation)
    end

    class << self
      private

      def broadcast(conversation, expression, transient:)
        MonitorChannel.broadcast_to(conversation.user, {
          id:      :familiar,
          channel: :familiar,
          data:    {
            kind:            :familiar_expression,
            conversation_id: conversation.id,
            expression:      expression.to_s,
            transient:       transient,
          },
        })
      rescue StandardError => e
        Rails.logger.warn("[Familiar] expression broadcast failed: #{e.class}: #{e.message}")
      end
    end
  end
end

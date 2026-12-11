module Familiar
  # The face a hearth's pet is HOLDING — a condition that is true right now and
  # shows until it stops being true: a standing omen that names a face or a
  # mood (the laundry gate's "up to no good" look), or a mood a spell holds with
  # no words at all. The hearth's own hero layers these over the mood
  # client-side (see familiar/hero.js holds); this is the same answer worked out on
  # the server, so a hearth opens already wearing it and the index card shows
  # it, instead of both painting the mood until the browser has caught up.
  #
  # Every face that wants the pet carries a strength (Familiar::FaceStrength), the
  # mood included, and the strongest shows - the same rule as the hero's. An
  # omen's outranks a real mood, and a dream's shows only over an idle one,
  # unless the omen or dream was raised with a strength of its own.
  module HearthFace
    module_function

    DREAM_FACE = :thinking

    # What the hearth's pet should show: the strongest face wanting it, mood
    # included.
    def for(hearth)
      showing(hearth) || hearth.familiar_expression
    end

    # The strongest standing condition's face, whatever the mood.
    def held(hearth)
      held_want(hearth)&.first
    end

    # The face that beats the mood, or nil when the mood is the strongest.
    # `chore_dream` is a hot chore the hearth itself is dreaming of (see
    # Familiar::HearthDream), which only the hearth's own page knows.
    def showing(hearth, chore_dream: false)
      top = [held_want(hearth), dream_want(hearth, chore_dream:)].compact.max_by(&:last)
      return nil if top.nil? || top.last < Familiar::FaceStrength.mood(hearth.familiar_expression)

      top.first
    end

    def idle?(expression)
      expression.blank? || expression.to_s == Familiar::Faces.default.to_s
    end

    # The face of the dream this hearth shows: the newest one aimed at it, else
    # thinking over a hot chore it is dreaming of.
    def dream_face(hearth, chore_dream: false)
      dream_want(hearth, chore_dream:)&.first
    end

    # [face, strength] for the strongest standing omen with a look. The one
    # standing longest wins a tie.
    def held_want(hearth)
      wants = aimed_omens(hearth).filter_map { |omen|
        face = omen.face_for(hearth.familiar_theme) unless omen.dream?
        [face, omen.strength] if face.present?
      }
      wants.max_by.with_index { |(_, strength), i| [strength, -i] }
    end

    # [face, strength] for the dream the hearth shows. One raised before the pet
    # was last tapped has been put away (see Familiar::Pat).
    def dream_want(hearth, chore_dream: false)
      dismissed = hearth.dream_dismissed_at
      dream = Familiar::Omens.dreams(hearth.user).find { |a|
        overlap?(a.groups, hearth.chore_tags) && (dismissed.nil? || a.last_raised_at > dismissed)
      }
      if dream
        # A dream that asks for a look gets it, or nothing on a pet without it;
        # one that asks for none thinks.
        asks = dream.mood || dream.expression
        face = asks ? dream.face_for(hearth.familiar_theme) : DREAM_FACE.to_s
        return face && [face, dream.strength]
      end

      [DREAM_FACE.to_s, Familiar::FaceStrength::DREAM] if chore_dream
    end

    def aimed_omens(hearth)
      Familiar::Omens.outstanding(hearth.user).select { |a| overlap?(a.groups, hearth.chore_tags) }
    end

    # Tell everyone who can see this owner's hearths what each is holding now.
    # The index cards follow this; the hearth itself works it out live.
    def broadcast!(owner)
      ::Conversation.active.familiar.hearth.where(user_id: owner.id).find_each do |hearth|
        held  = held_want(hearth)
        dream = dream_want(hearth)
        data  = {
          kind:            :hearth_face,
          conversation_id: hearth.id,
          expression:      held&.first,
          strength:        held&.last,
          dream:           dream&.first,
          dream_strength:  dream&.last,
        }
        viewers = hearth.shared? ? owner.chore_household_user_ids : [owner.id]
        ::User.where(id: viewers).find_each do |viewer|
          ::MonitorChannel.broadcast_to(viewer, { id: :familiar, channel: :familiar, data: data })
        end
      end
    rescue StandardError => e
      Rails.logger.warn("[Familiar] hearth face broadcast failed: #{e.class}: #{e.message}")
    end

    # Any shared group, case-insensitive, like groupsOverlap in hearth_scope.js. A
    # feed's groups may arrive as a list or a comma string.
    def overlap?(groups, tags)
      groups = groups.split(",") if groups.is_a?(String)
      groups = Array(groups).map { |g| g.to_s.strip.downcase }
      tags = Array(tags).map { |t| t.to_s.downcase }
      groups.intersect?(tags)
    end
  end
end

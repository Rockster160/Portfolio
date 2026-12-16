module Familiar
  # A follow-up that a chore or a logged event would settle, watching for it.
  #
  # "We need to trim Fae's nails" is answered the moment somebody marks Trim
  # Fae's Nails done, and nobody says so to Familiar. Left alone, the follow-up
  # waits for its check-in and asks about something finished days ago. So the
  # background pass can hang a watch on the row (Compile::Toolbox#watch_for),
  # and when the thing happens the same model takes another look at it
  # (Familiar::CheckInReview.revisit!) and closes, moves or rewords it.
  #
  # Kept on the row, not as a Lookout. A lookout is something a person asked
  # for: it is listed with their reminders, shown to their pet and offered for
  # cancelling. This is the background pass keeping its own notes in order, and
  # nothing about it is said to anyone.
  #
  # One-shot: the watch comes off when it fires, and the review puts another on
  # if the row should keep watching.
  module LoreWatch
    module_function

    # What a watch can be hung on: the named conditions resolved against the
    # person's real chores and events (Familiar::LookoutCondition), and only
    # the ones that say a thing got DONE.
    CONDITIONS = %w[chore event].freeze

    SCOPE_CACHE_KEY = "familiar:lore_watch_scopes".freeze
    SCOPE_CACHE_TTL = 5.minutes

    # Puts a watch on `lore` for `condition` on `target`, or raises with a
    # sentence the model can act on.
    def arm!(lore, condition:, target:)
      condition = condition.to_s
      raise "watch for one of: #{CONDITIONS.join(", ")}" unless CONDITIONS.include?(condition)

      ctx = Familiar::TalentContext.new(lore.user)
      if condition == "chore" && ctx.resolve_chore(target).nil?
        raise "they have no chore called #{target.to_s.inspect} - " \
              "search for the one it is about, or watch nothing"
      end

      resolved = Familiar::LookoutCondition.resolve({ when: condition, target: target }, ctx)
      watch = {
        "scope"      => resolved.scope.to_s,
        "attunement" => resolved.attunement,
        "past"       => resolved.past,
        "human"      => resolved.human,
      }
      lore.update!(metadata: lore.metadata.to_h.merge("watch" => watch))
      bust_scope_cache!
      resolved.human
    end

    def disarm!(lore)
      return unless watch_of(lore)

      lore.update!(metadata: lore.metadata.to_h.except("watch"))
      bust_scope_cache!
    end

    def watch_of(lore)
      watch = lore.metadata.to_h["watch"]
      watch.is_a?(Hash) && watch["attunement"].present? ? watch : nil
    end

    # "next time you finish Trim Fae's Nails", for the lore page and the review.
    def label(lore)
      watch_of(lore)&.dig("human")
    end

    # On the end of the line the background pass reads a row as, so a watch is
    # something it can see, change and stop rather than a setting it can't.
    def suffix(lore)
      watching = label(lore)
      watching ? " (watching: #{watching})" : ""
    end

    # Called with every invocation, beside Familiar::LookoutMatcher, so it bails
    # on one cache read for any scope no watch is on.
    def dispatch(user, scope, raw_data)
      return if user.nil? || watched_scopes.exclude?(scope.to_s)

      payload = Familiar::LookoutMatcher.normalize_payload(raw_data)
      watching(user, scope).each { |lore|
        watch = watch_of(lore)
        next unless ::Arcana::AttunementMatch.call(watch["attunement"], scope.to_s, payload)

        disarm!(lore)
        FamiliarLoreWatchWorker.perform_async(lore.id, watch["past"])
      }
    rescue StandardError => e
      # Riding on somebody's chore completion: never take it down with us.
      Familiar::Errors.report(
        section: "lore_watch.dispatch", exception: e, user: user, extra: { scope: scope },
      )
    end

    def watching(user, scope)
      Lore.where(user: user).live.where("metadata -> 'watch' ->> 'scope' = ?", scope.to_s).to_a
    end

    def watched_scopes
      Rails.cache.fetch(SCOPE_CACHE_KEY, expires_in: SCOPE_CACHE_TTL) {
        watched = Lore.live.where("metadata ? 'watch'")
        watched.pluck(Arel.sql("metadata -> 'watch' ->> 'scope'")).compact.uniq
      }
    end

    def bust_scope_cache!
      Rails.cache.delete(SCOPE_CACHE_KEY)
    end
  end
end

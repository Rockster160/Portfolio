module Familiar
  # Is this chore already recorded for this person, on the day the new
  # completion would land?
  #
  # `merge_key` on `complete_chore` settles that question WITHIN one card, so
  # two identical calls in a single reply collapse into one row. It cannot see
  # a row written two minutes ago on the card above, and that is the shape this
  # went wrong in: a sentence clarifying WHICH pair of chores somebody meant,
  # read as a fresh request, writes two more completions against the same two
  # chores they were already credited for.
  #
  # The talent's own description has told the model to reach for
  # `edit_chore_completion` in exactly this case since it was written. Prose is
  # advice; this is the part that holds.
  module ChoreDuplicate
    module_function

    # A chore meant to be done SEVERAL times a day says so on `target_count`,
    # and for those a second row on the same day is the whole point - four
    # glasses of water is four completions. Only the once-a-day ones are
    # checked, so nothing that legitimately repeats can trip this.
    #
    # `before` leaves out what was recorded from then on: the turn asking has
    # already run its own earlier steps, and two completions it was asked for
    # in one go are not a repeat of each other.
    def existing(chore, user, at: nil, before: nil)
      return nil unless chore.target_count.to_i == 1

      when_done = at.present? ? (::Time.zone.parse(at.to_s) || ::Time.current) : ::Time.current
      scope = ChoreCompletion.where(
        chore_id: chore.id,
        user_id:  user.id,
        day_key:  ::ChoreDay.current(user, at: when_done),
      )
      scope = scope.where(created_at: ...before) if before
      scope.order(completed_at: :desc).first
    end

    def check!(chore, user, at: nil, before: nil)
      row = existing(chore, user, at: at, before: before)
      return nil if row.nil?

      # Who marked it and when, so the reply can say so. A row somebody else
      # logged on their behalf otherwise reads as a refusal for no reason.
      at_time = row.completed_at.in_time_zone(user.timezone)
      by      = row.recorded_by_user && " (#{row.recorded_by_user.first_name} marked it for them)"
      raise "#{chore.name} is already marked done for #{user.first_name} on " \
            "#{::ChoreDay.current(user, at: row.completed_at).strftime("%b %-d")} at " \
            "#{::Familiar::Clock.at(at_time, zone: user.timezone)}#{by} - tell them that. " \
            "To change that one use edit_chore_completion, and to take it off " \
            "use remove_chore_completion"
    end
  end
end

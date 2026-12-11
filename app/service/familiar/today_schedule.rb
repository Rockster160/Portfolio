module Familiar
  # When the morning briefing goes out, and whether it goes out at all.
  #
  # It used to be a hardcoded 8:30 inside Familiar::TodayScheduler, on an
  # every-minute cron - which made the one message the familiar sends unprompted every
  # day the only thing about the familiar nobody could change. It's now an ordinary
  # recurring FamiliarReminder carrying the `today_briefing` talent as its `action`.
  #
  # That's the whole design, and the reason there is no new machinery: a
  # reminder already knows how to repeat, how to be moved, and how to be
  # cancelled. `move_reminder` changes the hour, `cancel_reminder` stops it, the
  # reminders panel lists it, and `upcoming_reminders` puts it in front of the familiar
  # so it can answer when the next one is due.
  #
  # WHAT the briefing says stays in Rails (Familiar::TodayBriefing owns the
  # prompt). This is only about when, and whether.
  module TodaySchedule
    module_function

    DEFAULT = "08:30".freeze
    # What the person sees on the row in the reminders panel. Never parsed —
    # `metadata.today_briefing` is what identifies it, since a body is something
    # they can edit.
    BODY    = "Today briefing".freeze
    TALENT  = :today_briefing

    # Every Today reminder this user has ever had, cancelled ones included.
    #
    # `ensure!` asks about ALL of them and `scheduled?` asks only about the live
    # one, and the difference is the point: a cancelled row still answers "have
    # they already been set up", so calling ensure! again can't hand back the
    # thing they switched off.
    def all_for(user)
      scope = FamiliarReminder.where(user_id: user.id)
      scope = scope.where("familiar_reminders.metadata ->> 'today_briefing' = 'true'")
      scope.order(:id)
    end

    def for(user)
      all_for(user).merge(FamiliarReminder.pending).first
    end

    def scheduled?(user)
      self.for(user).present?
    end

    def briefing?(reminder)
      reminder.metadata.is_a?(Hash) && reminder.metadata["today_briefing"].present?
    end

    # Their own thread, never the wall tablet: on a kiosk the briefing would be
    # read by whoever walked into the kitchen while the person it was written
    # for got nothing. Re-resolved every time it fires and written back to the
    # row, because the thread stored when the reminder was made goes stale the
    # moment they make another one their primary.
    def follow_primary!(reminder)
      return unless briefing?(reminder)

      conversation = Conversation.for_self_initiated(reminder.user)
      return if conversation.nil? || conversation.id == reminder.conversation_id

      reminder.update!(conversation: conversation)
    end

    # `at` is the LATEST the briefing may land, not the time it always lands.
    #
    # Moving the schedule onto a reminder took `at` literally, and a flat 08:30
    # is wrong on exactly the mornings a briefing matters: it lands in the same
    # minute as a block that starts at 08:30, and on a morning with a 9:25
    # appointment half an hour's drive away it arrives five minutes after
    # somebody needed to be in the car.
    #
    # So the old rule comes back: thirty minutes before DEPARTURE for the first
    # thing that starts before the cutoff, which is the start minus the known
    # drive minus the half hour. Never later than `at` - this only pulls
    # forward, and a day with nothing early keeps the time they chose.
    #
    # Applied when the occurrence is SET (created, and rolled forward after each
    # fire) rather than swept for, so there's no new job. The gap that leaves is
    # an early item added to tomorrow after this morning's briefing has already
    # rolled the clock - it briefs at `at` on that day. Worth knowing before
    # reaching for a sweep to close it: it costs a job running all day to catch
    # a case that a calendar synced ahead of time mostly doesn't produce.
    LEAD      = 30.minutes
    CUTOFF_HR = 10

    def fire_time(user, at)
      return at if at.nil?

      first = first_event_before_cutoff(user, at)
      return at if first.nil?

      [first.start_at - drive_minutes(first).minutes - LEAD, at].min
    rescue StandardError => e
      Familiar::Errors.report(section: "today_schedule.fire_time", exception: e, user: user)
      at
    end

    # The perceived day's earliest OWNED, non-cancelled, timed event before the
    # cutoff - nil if none. Perceived-day bounded (3am rollover) so this agrees
    # with the rest of Familiar about which day it is.
    def first_event_before_cutoff(user, now)
      agenda_ids = Agenda.where(user_id: user.id).pluck(:id)
      return nil if agenda_ids.empty?

      day_start, = Familiar::Day.range(user, now: now)
      cutoff     = Familiar::Day.at(user, hour: CUTOFF_HR, now: now)

      # A series they hid in the agenda's filters must not decide when the
      # briefing goes out either - it would pull the morning forward for
      # something they have said they don't want to see.
      scope = AgendaItem.where(agenda_id: agenda_ids).where.not(status: :cancelled)
      scope = AgendaPreference.for(user).apply_visible_scope(scope)
      scope.where(all_day: [false, nil]).where(start_at: day_start.utc...cutoff.utc).order(:start_at).first
    end

    # Known drive time (minutes) from the travel-chain sync on the item's
    # metadata; 0 when there's none.
    def drive_minutes(item)
      travel = item.metadata.is_a?(Hash) ? item.metadata["travel"] : nil
      mins   = travel.is_a?(Hash) ? travel["travel_minutes"].to_i : 0
      mins.positive? ? mins : 0
    end

    # The reminder, made if one has never been made. Idempotent, and
    # deliberately does NOT reinstate a cancelled one - that's "stop sending me
    # this", and it has to survive the next time anything calls this, or
    # cancelling becomes a thing that undoes itself overnight.
    def ensure!(user, at: DEFAULT)
      all_for(user).first || create!(user, at: at)
    end

    def create!(user, at: DEFAULT)
      conversation = Conversation.for_self_initiated(user)
      raise "no conversation to brief #{user.username} in" if conversation.nil?

      clock    = at.to_s.match?(/\A\d{1,2}:\d{2}\z/) ? at.to_s : DEFAULT
      reminder = FamiliarReminder.new(
        user:         user,
        conversation: conversation,
        body:         BODY,
        recurrence:   { "freq" => "daily", "at" => clock },
        # The talent NAME, never a resolved id - re-resolved every time it fires,
        # the same way a scheduled sigil is.
        action:       { "talent" => TALENT.to_s, "payload" => {} },
        metadata:     { "today_briefing" => true },
      )
      reminder.fire_at = fire_time(user, reminder.next_fire_at(from: Time.current))
      reminder.save!
      reminder
    end
  end
end

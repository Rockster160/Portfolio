module Familiar
  # One place that decides how a reminder READS: its glyph, its label, and the
  # line underneath saying when it goes off.
  #
  # Two surfaces show the same rows and can do different things with them. The
  # in-thread list the familiar posts when asked ("here's what you've got set") is a
  # snapshot you can strike a row off. The Reminders panel in the drawer is a
  # manager: it also shows the ones you've turned off, so switching one back on
  # is possible. What a row SAYS is identical in both, so it's decided here
  # rather than twice.
  #
  # Two record types share the list. A FamiliarReminder fires at a time; a
  # Lookout fires when something happens. From the person's side they're the
  # same promise, so they're one list with a glyph telling them apart.
  module ReminderPresenter
    module_function

    LIMIT = 50

    # Time-based first (soonest on top), then condition lookouts (oldest first).
    #
    # `include_off` is the whole difference between the two surfaces. In a
    # thread a cancelled reminder is gone and listing it would be noise; in the
    # manager it has to stay visible, or turning one off is a one-way door.
    def rows(user, include_off: false)
      reminder_rows(user, include_off) + lookout_rows(user, include_off) + cycle_rows(user)
    end

    # A work/break rhythm. It isn't a reminder and it isn't a lookout, but it's a
    # standing thing that will keep asking for their attention, which is what
    # this list is FOR — and until it was on here the only way to stop one was
    # to swipe a countdown away and hope.
    #
    # One row per rhythm, not per block: a cycle is a dozen timer rows over an
    # afternoon and the person thinks of it as one thing.
    def cycle_rows(user)
      Familiar::TimerCycle.live_cycles(user).map { |live|
        {
          type:       :cycle,
          record_id:  live[:id],
          glyph:      "⏲",
          label:      live[:cycle]["label"].to_s.presence || "Work rhythm",
          sublabel:   Familiar::TimerCycle.describe(user, live[:cycle]),
          enabled:    true,
          body:       live[:cycle]["label"].to_s,
          at:         nil,
          recurring:  true,
          anchored:   false,
          attunement: nil,
          custom:     false,
          templated:  false,
          expires_on: nil,
        }
      }
    rescue StandardError => e
      Familiar::Errors.report(section: "reminder_presenter.cycle_rows", exception: e, user: user)
      []
    end

    def reminder_rows(user, include_off)
      scope = FamiliarReminder.where(user_id: user.id, fired_at: nil)
      scope = scope.where(cancelled_at: nil) unless include_off
      scope.order(:fire_at).limit(LIMIT).map { |r|
        {
          type:       :reminder,
          record_id:  r.id,
          glyph:      reminder_glyph(r),
          label:      r.body.to_s.truncate(80),
          sublabel:   when_text(r, user),
          enabled:    r.cancelled_at.nil?,
          # The editor writes back into these, so they're the raw values rather
          # than the display ones - `label` is truncated and `sublabel` is
          # prose, and round-tripping either would quietly rewrite the reminder.
          body:       r.body.to_s,
          # An anchored one has no clock to hand back: its time is a
          # consequence of the thing it hangs off, so the editor shows neither a
          # when nor a repeat and `sublabel` carries the rule instead.
          at:         (edit_time(r, user) unless r.anchored?),
          recurring:  r.recurring?,
          anchored:   r.anchored?,
          # Both row types carry the same keys so the editor reads one shape.
          attunement: nil,
          custom:     false,
          templated:  false,
          expires_on: nil,
        }.merge(recurrence_fields(r))
      }
    end

    # The repeat RULE, in the vocabulary the calendar has always used (see
    # Recurrence). A reminder used to carry four frequencies with no interval,
    # no nth-weekday and no end date, so "every second Tuesday" was something
    # the calendar could express and a reminder could not.
    #
    # Handed over already normalized, so a row still written in the old shape
    # edits as though it had always been in the new one.
    def recurrence_fields(reminder)
      # An anchored reminder repeats, but not on a rule of its OWN - its next
      # time comes from the thing it hangs off, and a half-filled repeat editor
      # over the top of that is an invitation to overwrite it.
      return NO_RECURRENCE if reminder.anchored? || !reminder.recurring?

      rule = reminder.rule
      {
        freq:         rule.freq.to_s,
        by_day:       rule.by_day,
        by_month_day: Array(reminder.normalized_recurrence["by_month_day"]).map(&:to_i),
        interval:     rule.interval,
        unit:         rule.unit.to_s,
        by_set_pos:   rule.set_pos,
        starts_on:    rule.starts_on&.iso8601,
        until_on:     rule.until_on&.iso8601,
      }
    end

    NO_RECURRENCE = {
      freq:         nil,
      by_day:       [],
      by_month_day: [],
      interval:     nil,
      unit:         nil,
      by_set_pos:   nil,
      starts_on:    nil,
      until_on:     nil,
    }.freeze

    # What the time field starts on. A recurrence only has an hour to move, so
    # it hands back "HH:MM" for a `time` input; a one-off hands back a whole
    # local datetime. The controller reads them apart the same way.
    def edit_time(reminder, user)
      if reminder.recurring?
        hour, minute = reminder.time_of_day
        return format("%<hour>02d:%<minute>02d", hour: hour, minute: minute)
      end

      reminder.fire_at&.in_time_zone(user.timezone)&.strftime("%Y-%m-%dT%H:%M")
    end

    # A reminder that RUNS something is a different animal from one that tells
    # you something, and until you see them side by side there's no way to know
    # which you set. The glyph is the whole tell, so it earns its place here in
    # a way one repeated on every line in the thread does not.
    def reminder_glyph(reminder)
      return "⚡" if reminder.command
      return "🔁" if reminder.recurring?

      "⏰"
    end

    def lookout_rows(user, include_off)
      scope = Lookout.where(user_id: user.id, fired_at: nil)
        .where("expires_at IS NULL OR expires_at > ?", Time.current)
      # A `cancel` lookout is the ENDING of a reminder, not a rule of its own. It
      # already shows on that reminder's row, and listed separately it's a
      # second thing to switch off — where switching off the stopper leaves the
      # repeat running with nothing left to end it.
      scope = scope.where.not(kind: :cancel)
      scope = scope.where(cancelled_at: nil) unless include_off
      scope.order(:created_at).limit(LIMIT).map { |w|
        {
          type:       :lookout,
          record_id:  w.id,
          glyph:      lookout_glyph(w.invoked_scope),
          label:      w.body.to_s.truncate(80),
          sublabel:   lookout_when(w),
          enabled:    w.cancelled_at.nil?,
          body:       w.body.to_s,
          # A lookout has no clock to move - it fires on a condition.
          at:         nil,
          recurring:  false,
          anchored:   false,
          # The condition as an Arcana attunement. A named condition (deploy,
          # arriving somewhere, finishing a chore) writes one too, so every
          # lookout can be edited the same way.
          attunement: w.attunement.presence,
          custom:     w.custom?,
          # A repeating lookout's body is a TEMPLATE (see Familiar::LookoutMatcher),
          # so the editor can offer the placeholders. A one-shot goes through
          # the model, where the body is a brief rather than a line to print.
          templated:  !w.one_shot,
          # When it stops looking out. A date rather than a timestamp: "only
          # today" is what people mean, and the sweeper reads end-of-day.
          expires_on: expiry_date(w, user)&.iso8601,
        }.merge(NO_RECURRENCE)
      }
    end

    # Find one back from the type + id a client hands us. Scoped to the user, so
    # an id belonging to someone else reads as absent rather than forbidden.
    def find(user, type, id)
      case type.to_s
      when "reminder" then FamiliarReminder.where(user_id: user.id).find_by(id: id)
      when "lookout" then Lookout.where(user_id: user.id).find_by(id: id)
      end
    end

    # A reminder aimed at someone else says so on the row. Without it the two
    # are indistinguishable in the list, and "did that go to them or to me?"
    # has no answer short of opening it.
    def when_text(reminder, user)
      base   = anchor_text(reminder, user)
      base ||= reminder.recurring? ? recurrence_text(reminder) : Familiar::Clock.day_at(reminder.fire_at, zone: user.timezone)
      base   = "#{base}, #{stops_at(reminder)}" if stops_at(reminder)
      return base if reminder.notify_user_id.blank?

      "to #{reminder.notify_user&.first_name || "someone else"} · #{base}"
    end

    # An anchored reminder says the RULE, with the time it currently works out
    # to after it. The time alone was what the row showed, and "Thu 11:30am" is
    # a true sentence about the wrong thing: it reads as a one-off on Thursday,
    # where what is set is every interview there will ever be.
    #
    # And a standing rule with nothing booked has no time at all. That row still
    # has to read as something that is set, or parking it would be the same
    # silent failure as refusing it.
    def anchor_text(reminder, user)
      return nil unless reminder.anchored?

      said = ::Anchor.describe(reminder.anchor) || reminder.anchor
      return "#{said} · nothing on it yet" if reminder.fire_at.blank?

      "#{said} · next #{Familiar::Clock.day_at(reminder.fire_at, zone: user.timezone)}"
    end

    # The rule that ENDS it, which lives on a separate lookout and so was
    # invisible here — the list showed a repeat with no ending next to a
    # companion that had just promised one, which reads as the promise being
    # false. It's the same row as far as anyone using this is concerned.
    def stops_at(reminder)
      lookout = Lookout.where(user_id: reminder.user_id, kind: :cancel, cancelled_at: nil, fired_at: nil)
        .find { |w| w.cancels_reminder_id == reminder.id }
      return nil if lookout.nil?

      Familiar::LookoutCondition.until_phrase(lookout.metadata.to_h["human_when"].presence || lookout.body)
    end

    def recurrence_text(reminder)
      rec  = reminder.normalized_recurrence
      hhmm = (Time.zone.parse(rec["at"].to_s) rescue nil)
      tstr = hhmm ? Familiar::Clock.at(hhmm) : rec["at"].to_s
      ends = rec["until_on"].present? ? " until #{rec["until_on"]}" : ""
      # A window covering the whole day is not a window, and naming its edges
      # is how "until 11:59pm" turned up on a rule that ends when a print does.
      return "#{repeat_phrase(rec)}#{ends}" if all_day?(rec)

      "#{repeat_phrase(rec)} at #{tstr}#{ends}"
    end

    # Round the clock: `every_minutes` stepping from midnight to the last
    # minute of the day.
    def all_day?(rec)
      rec["every_minutes"].to_i.positive? && rec["at"].to_s == "00:00" && rec["until_at"].to_s >= "23:59"
    end

    DAY_NAMES = {
      "sun" => "Sunday",
      "mon" => "Monday",
      "tue" => "Tuesday",
      "wed" => "Wednesday",
      "thu" => "Thursday",
      "fri" => "Friday",
      "sat" => "Saturday",
    }.freeze
    ORDINAL_NAMES = { 1 => "first", 2 => "second", 3 => "third", 4 => "fourth", -1 => "last" }.freeze

    # The rule in words, shared by the panel's sublabel and schedule_reminder's
    # receipt so the two can never describe the same rule differently.
    def repeat_phrase(rec)
      rec = rec.with_indifferent_access
      # An intraday window is a rule about MINUTES that happens to recur across
      # days, so the day pattern is the small half of it and reading only that
      # half describes a different reminder. Asked to check a printer every 30
      # minutes, the chip came back "Byte will remind you every day at 5:19pm"
      # over a row that was going to nudge fourteen times before midnight
      # (dev 4091). The row was right; the read-back was a different reminder.
      return intraday_phrase(rec) if rec[:every_minutes].to_i.positive?

      case rec[:freq].to_s
      when "daily"    then "every day"
      when "weekdays" then "every weekday"
      when "weekly"   then "every #{named_days(rec[:by_day])}"
      when "yearly"   then "once a year"
      when "monthly"  then monthly_phrase(rec)
      when "custom"   then custom_phrase(rec)
      else                 "on a schedule"
      end
    end

    # "every 30 min", and the day pattern only when it's something other than
    # the plain every-day it nearly always is.
    def intraday_phrase(rec)
      step  = Familiar::Timers.humanize_seconds(rec[:every_minutes].to_i * 60)
      shape = rec[:freq].to_s
      band  = (" on #{repeat_phrase(rec.except(:every_minutes))}" unless shape == "daily")

      "every #{step}#{band}"
    end

    def monthly_phrase(rec)
      return "day #{Array(rec[:by_month_day]).join(", ")} monthly" if rec[:by_set_pos].blank?

      "the #{ORDINAL_NAMES[rec[:by_set_pos].to_i] || rec[:by_set_pos]} #{named_days(rec[:by_day])} monthly"
    end

    def custom_phrase(rec)
      count = rec[:interval].to_i
      unit  = rec[:unit].to_s.presence || "day"
      count > 1 ? "every #{count} #{unit}s" : "every #{unit}"
    end

    def named_days(keys)
      names = Array(keys).filter_map { |k| DAY_NAMES[k.to_s] }
      names.presence&.to_sentence || "week"
    end

    def lookout_glyph(scope)
      case scope.to_s
      when "travel"           then "📍"
      when "chore_completion" then "✅"
      when "event"            then "📝"
      when "agenda_item"      then "📅"
      when "deploy"           then "🚀"
      when "item", "list", "section" then "🧾"
      # A custom attunement can name any scope, so this is a real fallback now
      # rather than a defensive one.
      else "🔔"
      end
    end

    # Plain description on top; for a hand-written lookout, its attunement goes
    # underneath as the detail line. The description says what they asked for,
    # the attunement says what's actually being matched - and when a custom lookout
    # fires on something surprising, that second line is the only thing that
    # explains it.
    def lookout_when(lookout)
      phrase = (lookout.metadata.is_a?(Hash) ? lookout.metadata["human_when"].to_s.presence : nil)
      phrase ||= lookout.invoked_scope.to_s
      # A lookout that stops on its own should say so on the row. Otherwise the
      # only way to tell a standing lookout from a today-only one is to open it.
      phrase = "#{phrase} · until #{expiry_phrase(lookout)}" if lookout.expires_at.present?
      return phrase if lookout.attunement.blank?

      "#{phrase}\n#{lookout.attunement}"
    end

    def expiry_date(lookout, user)
      return nil if lookout.expires_at.blank?

      lookout.expires_at.in_time_zone(user.timezone).to_date
    end

    def expiry_phrase(lookout)
      ends  = expiry_date(lookout, lookout.user)
      today = Time.current.in_time_zone(lookout.user.timezone).to_date
      return "tonight" if ends <= today
      return "tomorrow" if ends == today + 1

      ends.strftime("%b %-e")
    end
  end
end

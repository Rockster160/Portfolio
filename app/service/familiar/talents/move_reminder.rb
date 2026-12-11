Familiar::Talents.register(
  name:        :move_reminder,
  summary:     "Change WHEN a reminder fires, or reword it - including snoozing one that just " \
               "went off.",
  description: <<~TXT,
    Change WHEN a reminder fires, and optionally reword it. Use for "move the
    tomato reminder to 3", "make that an hour later", "change the dryer one to
    2:15", "actually remind me about it tomorrow morning".

    This also SNOOZES one that just went off. "Send me that again tomorrow at
    6", "remind me about this later", "not now, push it an hour" - said in
    reply to a reminder landing - all mean this. **When `answering_reminder` is
    in your RIGHT NOW block, that IS the one they mean: pass its `id` as
    `match`.** It is there only when a reminder was the last thing said to them,
    which is the only situation this paragraph is about, and an id cannot land
    on the reminder next to the one they meant. Re-arming the one they're
    looking at is right; making a fresh one from scratch loses whatever else was
    on it.

    Reach for this instead of `schedule_reminder` any time the thing they're
    talking about already exists. Setting a second one leaves the first alive,
    so the original still goes off at the hour they just told you was wrong -
    which is the whole reason they asked.

    `match` is a substring of the reminder text or its numeric id from
    `upcoming_reminders`. `at` is the new time as an ISO-8601 datetime with
    offset; convert "3pm" / "an hour later" / "tomorrow morning" using the local
    time in the RIGHT NOW block. For a repeating reminder the clock time is
    taken from `at` and the recurrence keeps its shape - a daily 9am moved to
    9:30 is still daily.

    This is for ONE reminder on a clock. When the one they mean carries a
    `plan` id and they're talking about the whole thing - "push the garage
    stuff back an hour" - that's `edit_plan` with `shift`, which moves every
    part together. A lookout's condition, what it runs, or anything else about
    a plan is `edit_plan` too.
  TXT
  args:        {
    match: { type: :string, required: true,  description: "The `answering_reminder` id when there is one; otherwise a substring of the reminder text, or its numeric id" },
    at:    { type: :string, required: true,  description: "New fire time (ISO-8601 datetime with offset)" },
    text:  { type: :string, required: false, description: "New wording, only if they changed what it should say" },
  },
  # Matches whatever is pending right now, which is never the same set twice.
  ritual_step: false,
  confirm:     ->(payload, ctx) {
    needle = payload[:match].to_s.strip
    # Pending FIRST, then anything that went off in the last few hours. A
    # one-shot stamps `fired_at` and drops out of `pending` the moment it
    # lands, and the moment it lands is exactly when someone says "send me that
    # again tomorrow at 6" - so a lookup that skips fired rows answers the most
    # natural snooze there is with "couldn't find that reminder to move it",
    # and the whole thing has to be dictated a second time.
    scope  = FamiliarReminder.where(user_id: ctx.user.id, cancelled_at: nil)
    recent = scope.where(fired_at: nil).or(scope.where(fired_at: Familiar::Talents::SNOOZE_WINDOW.ago..))

    reminder = if needle.match?(/\A\d+\z/)
      recent.find_by(id: needle.to_i)
    else
      # The one that JUST WENT OFF wins, then still-pending ones, then the
      # soonest. A daily that fired this morning and a one-off tonight can
      # share a word, and normally the live one is what they mean - but a
      # reminder landing and a sentence about it arriving twenty seconds later
      # is the snooze this talent's own description is written around, and there
      # the one they mean is the one they're looking at.
      #
      # `fired_at` can't express that for a RECURRING row: firing stamps
      # `last_fired_at` and rolls `fire_at` forward a day, leaving `fired_at`
      # nil forever. So `find { fired_at.nil? }` matched every candidate and
      # the whole thing collapsed to `order(:fire_at).first` - which, for
      # reminders whose next fire is a day out, is arbitrary: with two daily
      # rows of the same name, the one that just fired is not the one that gets
      # moved. The receipt then reads correctly about the WRONG row, so nothing
      # looks wrong until the other one
      # stopped coming.
      #
      # The recency test runs INSIDE the pending set rather than across all
      # matches, which is what keeps it from undoing the rule above it: a
      # one-shot stamps `last_fired_at` alongside `fired_at`
      # (Familiar::ReminderFirer), so ranking on it globally would hand a terminal
      # row that went off twenty minutes ago the win over a live one. Pending
      # still beats fired; this only decides which of several PENDING rows is
      # the one in front of them, where `fire_at` had no way to say.
      #
      # SNOOZE_WINDOW is reused rather than a tighter reply window invented:
      # it is already the talent's answer to "recent enough that they might be
      # answering it", and a second threshold would be a guess with nothing
      # behind it.
      matches   = recent.where("LOWER(body) LIKE ?", "%#{needle.downcase}%").order(:fire_at).to_a
      window    = Familiar::Talents::SNOOZE_WINDOW.ago
      live      = matches.select { |r| r.fired_at.nil? }
      just_rang = live.select { |r| r.last_fired_at.present? && r.last_fired_at >= window }
      just_rang.max_by(&:last_fired_at) || live.first || matches.first
    end
    raise "no reminder matching #{needle.inspect}" if reminder.nil?

    # An anchored one's time comes from the thing it hangs off, so a clock
    # written over the top is undone the next time that thing moves. Refused
    # with the rule said out loud: "moved it to 9" followed by it going off at
    # the old time is worse than being told no.
    if reminder.anchored?
      raise "that one goes off #{::Anchor.describe(reminder.anchor)}, so there's no time to move - " \
            "cancel it and set a new one to change the rule"
    end

    fire_at = ctx.resolve_time(payload[:at])
    raise "couldn't work out the new time" if fire_at.nil?
    raise "that time has already gone by" if fire_at < Time.current

    zoned    = fire_at.in_time_zone(ctx.user.timezone)
    when_str = Familiar::Clock.day_at(zoned)
    # A recurring reminder keeps its shape and only the hour moves, so the
    # recurrence carries the new HH:MM and `fire_at` is recomputed from it.
    recurrence = (reminder.recurrence.merge("at" => zoned.strftime("%H:%M")) if reminder.recurring?)

    {
      summary:  "Move #{reminder.body.truncate(40).inspect} to #{when_str}?",
      resolved: {
        reminder_id: reminder.id,
        fire_at_iso: fire_at.iso8601,
        recurrence:  recurrence,
        was:         Familiar::Clock.day_at(reminder.fire_at, zone: ctx.user.timezone),
      },
    }
  },
  label:       ->(payload, ctx) {
    fire_at  = Time.zone.parse(payload[:fire_at_iso].to_s) rescue nil
    when_str = fire_at ? Familiar::Clock.day_at(fire_at, zone: ctx.user.timezone) : payload[:at].to_s
    reminder = FamiliarReminder.find_by(id: payload[:reminder_id])
    { title: (reminder&.body).to_s.truncate(60), sub: "moved to #{when_str}" }
  },
  execute:     ->(payload, ctx) {
    reminder = FamiliarReminder.where(user_id: ctx.user.id).find(payload[:reminder_id])
    # Clearing `fired_at` is what makes a snooze a snooze: a one-shot that
    # already went off is terminal, and a new `fire_at` on its own would sit
    # there being ignored by the firer.
    attrs    = { fire_at: Time.zone.parse(payload[:fire_at_iso].to_s), fired_at: nil }
    attrs[:recurrence] = payload[:recurrence] if payload[:recurrence].present?
    attrs[:body]       = payload[:text].to_s.first(500) if payload[:text].to_s.strip.present?
    reminder.update!(attrs)

    { reminder_id: reminder.id, fire_at: reminder.fire_at.iso8601, was: payload[:was], body: reminder.body }
  },
  # Moving a nudge is as safe and reversible as setting one, so it matches
  # schedule_reminder: it runs on the spot with a receipt rather than a checkbox.
  auto:        true,
  receipt:     ->(result, ctx) {
    fire_at = (Time.zone.parse(result[:fire_at].to_s) rescue nil)
    # `friendly_future` already writes "at 7:12pm" / "tomorrow at 9am", so a
    # "to" in front of it reads "moved that reminder to at 7:12pm".
    "#{ctx.familiar_name} moved that reminder #{ctx.friendly_future(fire_at)}"
  },
)

Familiar::Talents.register(
  name:         :alarm,
  summary:      "Rings OUT LOUD until acknowledged: \"wake me at 6:30\", \"alarm in 20 minutes\", \"an " \
               "alarm when the washer's done\". Any wake-up is this. A silent nudge in the thread " \
               "is schedule_reminder.",
  description:  <<~TXT,
    Set an ALARM: it rings out loud and keeps ringing until they acknowledge it,
    and pushes to their phone the same moment. "Wake me at 6:30", "alarm in 20
    minutes", "set an alarm for the next time the washer finishes".

    The distinction that matters is being LOOKED AT versus being HEARD.
    `remind_when` and `schedule_reminder` put a line in the thread and send one
    push - fine for something they'll deal with when they next pick up their
    phone. This makes a noise in the room that doesn't stop on its own. Reach
    for it whenever they say ALARM, or say something that only works if it
    interrupts them: waking up, the oven, the laundry, a meeting they cannot be
    late for.

    **One or the other, never both.** An alarm alongside a reminder for the
    same moment is two things going off, and a reply that describes the quiet
    one leaves the thing that will actually wake them unmentioned.

    Say when in exactly ONE of three ways:
      `at`      - a clock time, as an ISO datetime. "6:30 tomorrow", "at 7pm".
      `seconds` - a stretch of time from now. "in 20 minutes" is 1200.
      `when` - a real-world condition, described below.

    An alarm reaches 24 hours out and no further. Anything beyond that is
    `schedule_reminder`, and so is anything that repeats on a calendar
    ("every weekday at 7") - `repeat` here is about a condition happening
    again, not about a daily alarm.

    `set_timer` is still the right talent when they said TIMER. A timer is a
    countdown they're watching (pasta, a rotation); an alarm is a moment they
    want to be interrupted at. Both ring - follow the word they used.

    `label` is what the alarm is for, in their words. It is what they'll see on the lock screen
    and what's read out when it goes off, so write the finished thing rather
    than a description of the request ("remind me about the washer" is not it).
    Open it with a glyph only if it adds something; one is added for you.

    ## Hanging one off a condition

    `when` picks the condition, exactly as it does for `remind_when`:
      "arrive" / "depart" - a place. `target` = the place name.
      "travel" - every arrival and departure anywhere. `target` = "phone",
                 "car" or "both".
      "chore"  - a chore being marked done. `target` = the chore name.
      "event"  - an activity being logged. `target` = the event name.
      "agenda" - something added to a calendar. `target` = the calendar name.
      "whisper" - the dog's day changing. `target` is `up`, `nap`, `bedtime`,
                 `home` or `out`. "Wake me when the puppy gets up" is this.
      "deploy" - a Portfolio deploy finishing. No `target`.
      "call"   - a call on their Mac ending. No `target`.
      "delivery" - a package on their delivery list arriving. `target` is
                 "today", a few words from one package's name, or nothing for
                 any package.
      "custom" - anything else, and that's most of what an alarm is for. Every
                 physical thing in the house - the washer, the dryer, the
                 doorbell, the doors, the printer, the buttons, the sensors -
                 reports in as an ordinary invocation, so it is this. Pass
                 `attunement` instead of `target`.

    **`custom` means calling `read_attunement_guide` first, every time, and it is
    not optional here.** It returns the real attunements off their own automations,
    and copying a key path out of one is the difference between an alarm that
    goes off and one that never does. Both failures look the same from outside:
    silence. An attunement that PARSES is not an attunement that FIRES - a real
    scope with a real key can still never ring, when nothing ever invokes it with that
    value. Copy scope, key and value from what `payloads` actually carry; don't
    reason about what they ought to.

    `when_phrase` (custom only) says what that attunement MEANS in their words -
    "when the washer stops". It's what they'll read in their reminders list.

    `repeat` true makes it a standing alarm ("every time the washer finishes")
    instead of a one-off for the next occurrence. Pair a repeating alarm with
    `expires` whenever they bounded it in time ("today", "while I'm away") -
    an alarm nobody can turn off is worse than one that never rings. Neither
    applies to a clock or duration alarm, which goes off once.

    ## Going off on a hearth

    `hearth` sends it to a hearth screen instead of their phone: when it goes
    off, that hearth's pet yells `label` in its thought bubble and keeps yelling
    until somebody taps the pet. "At 7 yell trim the cat's nails on Bloom",
    "when the dryer's done, have the Kitchen hearth yell it". It takes the
    hearth's name or its pet's name, and works with all three ways of saying
    when. A clock or duration one counts down on that hearth while it runs.
    Nothing rings on the phone.

    `hearth_sound` is what the hearth plays while it yells: `repeat` (the alarm
    cry over and over until the tap, the default), `once` as it starts, or
    `silent` for a yell with no sound at all. `push` also pushes the line it
    leaves in the thread to their phone, only when they asked to be told there
    too.
  TXT
  args:         {
    label:        { type: :string,  required: true,  description: "What the alarm is for, as they'll read it when it goes off" },
    at:           { type: :string,  required: false, description: "Clock time to go off, as an ISO datetime. Within 24 hours." },
    seconds:      { type: :integer, required: false, description: "Go off this many seconds from now (\"in 20 minutes\" = 1200)" },
    when:         { type: :enum,    required: false, values: Familiar::LookoutCondition::CONDITIONS, description: "Condition type, when the alarm hangs off something happening rather than a time" },
    target:       { type: :string,  required: false, description: "Place / chore / event / calendar name the condition is about, or which package for when=delivery (omit for deploy, call and custom)" },
    attunement:   { type: :string,  required: false, description: "Arcana attunement string. Required for when=custom. Read read_attunement_guide first, every time." },
    when_phrase:  { type: :string,  required: false, description: "Plain-language meaning of the attunement (\"when the washer stops\"). Required for when=custom." },
    repeat:       { type: :boolean, required: false, default: false, description: "Ring every time (true) instead of just the next time (false)" },
    expires:      { type: :string,  required: false, description: "Last day it stays armed: \"today\", \"tomorrow\", \"N days/weeks\", or YYYY-MM-DD" },
    hearth:       { type: :string,  required: false, description: "Hearth screen to yell it on instead of ringing the phone, by the hearth's name or its pet's (\"on Bloom\", \"the Kitchen hearth\")" },
    hearth_sound: { type: :enum,    required: false, values: Familiar::Alarms::SOUNDS, description: "With `hearth`: repeat the cry until the pet is tapped (default), play it once, or yell silently" },
    push:         { type: :boolean, required: false, default: false, description: "With `hearth`: also push it to their phone" },
  },
  # Same gating as remind_when: an alarm on a chore completion would announce
  # the household's chores to someone the chore feature is switched off for.
  gated_values: { when: Familiar::LookoutCondition::GATED },
  confirm:      ->(payload, ctx) {
    raise "an alarm needs to say what it's for" if payload[:label].to_s.strip.blank?

    # A clock time and a duration both mean "no condition, just a countdown",
    # but they stay APART all the way through. A duration turned into an
    # absolute moment and back loses the anchoring Familiar::Timers does - "20
    # minutes" measured from when the turn ended instead of when they asked is
    # 19:59, every time. Only a CONDITION needs a lookout.
    at      = payload[:at].to_s.strip
    seconds = payload[:seconds].to_i
    hearth  = (Familiar::Timers.find_hearth!(ctx.user, payload[:hearth]) if payload[:hearth].present?)
    aimed   = (Familiar::Alarms.hearth_settings(hearth, sound: payload[:hearth_sound], push: payload[:push]) if hearth)
    on      = (" on #{hearth.display_name}" if hearth)

    if at.present? || seconds.positive?
      raise "an alarm goes off at a time OR when something happens, not both" if payload[:when].present?

      fire_at = (at.present? ? (ctx.resolve_time(at) || raise("couldn't read #{at.inspect} as a time")) : seconds.seconds.from_now)
      if (reason = Familiar::Alarms.out_of_reach(fire_at))
        raise reason
      end

      when_str = ctx.friendly_future(fire_at)
      next {
        summary:  "Sound an alarm#{on} #{when_str}?",
        resolved: {
          fire_at_iso:  (fire_at.iso8601 if at.present?),
          seconds:      (seconds if at.blank?),
          human_when:   when_str,
          hearth_alarm: aimed,
          hearth_name:  hearth&.display_name,
        }.compact,
      }
    end

    raise "an alarm needs a time (`at` or `seconds`) or a condition (`when`)" if payload[:when].blank?

    condition = Familiar::LookoutCondition.resolve(payload, ctx)
    every     = ActiveModel::Type::Boolean.new.cast(payload[:repeat])
    human = every ? Familiar::LookoutCondition.repeating_phrase(condition.human) : condition.human

    # A bound on how long it stays armed, not a schedule - the condition still
    # decides when it rings.
    expires_at = ctx.end_of_day_for(payload[:expires])
    raise "couldn't read #{payload[:expires].inspect} as a day" if payload[:expires].present? && expires_at.nil?

    framed = "Sound an alarm#{on} #{human}"
    framed = "#{framed}, until #{expires_at.strftime("%b %-e")}" if expires_at

    # Two alarms on one condition is one alarm they can't switch off, since
    # acknowledging is a single tap and the second one starts again underneath
    # it. Worth saying out loud before a duplicate is added silently.
    twin    = ctx.existing_lookout_twin(condition.scope, condition.attunement, owner: condition.owner)
    warning = twin && "One is ALREADY waiting for this: #{twin.body.to_s.truncate(60).inspect}. " \
                      "Setting this leaves both. Say that plainly and offer to retire the old one " \
                      "(cancel_reminder) - don't add a second one silently."

    {
      summary:  ["#{framed}?", warning].compact.join(" "),
      resolved: {
        invoked_scope:  condition.scope,
        attunement:     condition.attunement,
        human_when:     human,
        one_shot:       !every,
        place_known:    condition.place_known != false,
        place_name:     condition.place_name,
        owner_id:       condition.owner.id,
        expires_at_iso: expires_at&.iso8601,
        hearth_alarm:   aimed,
        hearth_name:    hearth&.display_name,
      }.compact,
    }
  },
  label:        ->(payload, _ctx) {
    on = (" on #{payload[:hearth_name]}" if payload[:hearth_name].present?)
    "Alarm#{on} #{payload[:human_when]}: #{payload[:label].to_s.truncate(40)}"
  },
  execute:      ->(payload, ctx) {
    # A clock/duration alarm is a countdown and nothing else - there's no
    # condition to watch for, so no lookout is written.
    if payload[:fire_at_iso].present? || payload[:seconds].to_i.positive?
      shared = {
        user:         ctx.user,
        label:        payload[:label].to_s.strip,
        conversation: ctx.conversation,
        hearth:       payload[:hearth_alarm].presence&.to_h&.stringify_keys,
      }
      timer = (
        if payload[:fire_at_iso].present?
          Familiar::Alarms.at!(fire_at: Time.zone.parse(payload[:fire_at_iso].to_s), **shared)
        else
          Familiar::Alarms.in!(seconds: payload[:seconds].to_i, **shared)
        end
      )
      return { timer_id: timer.id, human_when: payload[:human_when], hearth_name: payload[:hearth_name] }
    end

    # A place we couldn't resolve would store a name-only match that never
    # fires. Report it so Familiar asks where the place is instead of pretending.
    return { unknown_place: true, place_name: payload[:place_name] } if payload[:place_known] == false

    owner_id = payload[:owner_id].presence || ctx.user.id
    owner    = owner_id.to_i == ctx.user.id ? ctx.user : User.find(owner_id)
    metadata = { "human_when" => payload[:human_when].to_s }
    metadata[Familiar::Alarms::HEARTH] = payload[:hearth_alarm].to_h.stringify_keys if payload[:hearth_alarm].present?

    lookout = Lookout.create!(
      user:          owner,
      conversation:  Familiar::CompanionRelay.conversation_for(owner),
      kind:          :alarm,
      body:          payload[:label].to_s.strip.first(500),
      invoked_scope: payload[:invoked_scope].to_s,
      attunement:    payload[:attunement].presence,
      one_shot:      ActiveModel::Type::Boolean.new.cast(payload[:one_shot]),
      expires_at:    (Time.zone.parse(payload[:expires_at_iso].to_s) if payload[:expires_at_iso].present?),
      metadata:      metadata,
    )
    {
      lookout_id:  lookout.id,
      human_when:  payload[:human_when],
      attunement:  lookout.attunement,
      expires_at:  lookout.expires_at&.iso8601,
      hearth_name: payload[:hearth_name],
    }
  },
  # Setting one is safe and reversible (cancel_reminder undoes it), so it runs
  # without a checkbox and drops an activity receipt - same as remind_when.
  auto:         true,
  receipt:      ->(result, ctx) {
    if result[:unknown_place]
      where = result[:place_name].to_s.strip
      "Not sure where #{where.presence || "that"} is - what's the address, or is it on your calendar?"
    elsif result[:timer_id]
      on = (" on #{result[:hearth_name]}" if result[:hearth_name].present?)
      "#{ctx.familiar_name} will sound an alarm#{on} #{result[:human_when]} ⏰"
    else
      on = (" on #{result[:hearth_name]}" if result[:hearth_name].present?)
      line = "#{ctx.familiar_name} will sound an alarm#{on} #{result[:human_when]} ⏰"
      ends = (Time.zone.parse(result[:expires_at].to_s) rescue nil)
      line = "#{line}, until #{ctx.friendly_day(ends)}" if ends
      # A hand-written attunement shows what it's really matching underneath.
      # This is the one moment they can catch one that's subtly wrong, before it
      # sits there for a month not ringing.
      result[:attunement].present? ? "#{line}\n`#{result[:attunement]}`" : line
    end
  },
)

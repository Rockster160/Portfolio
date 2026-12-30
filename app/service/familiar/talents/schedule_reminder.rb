Familiar::Talents.register(
  name:        :schedule_reminder,
  summary:     "Remind them, or a partner: \"at 6\", \"30m before any interview\", \"before I " \
               "go\", \"9pm daily unless I've showered\". Or a message worked out fresh each " \
               "time: \"the forecast every night at 9\", \"a daily countdown to my trip\".",
  description: <<~TXT,
    Schedule a nudge to fire at a future local time. Use when the person
    says "remind me to X at Y", "at 3pm ping me about the vet appt",
    "in an hour tell me to check the oven", etc.

    **A device told to do something later is never this.** "Turn the tv off in
    an hour", "lights off at 11" ask for the thing to HAPPEN then: put the call
    on the clock (`set_timer` with `then_continue` ahead of it for a delay,
    `schedule_sigil` for a clock time). A reminder only posts the words, so
    the TV stays on while the reply says it's handled.

    A reminder arrives once and is gone. If they said "agenda", "calendar",
    or asked for a TASK, they want a row they can see and check off - that's
    `add_agenda_item`, and a reminder is not a substitute for it.

    **A REPEAT THEY HAVE TO ACT ON EACH TIME IS `set_timer(repeat: true)`, NOT
    THIS.** "Check the printer every 30 minutes", "get me back to the cupboards
    every half hour", "make me drink water every hour" - each round asks them
    to go and DO something, and the next round should start when they've done
    it. That's a countdown with a button on the end, which is what set_timer's
    `repeat` builds. Set it here instead and it fires on the clock whether or
    not they acted, so fourteen nudges stack up while they're away from the
    thing. This talent is for a nudge that's true whether or not they're there:
    "remind me at 9", "every Wednesday night", "in an hour".

    **`text` is what they'll READ when it goes off, not what they said to get
    it set.** Their words are a request aimed at you; the reminder is a nudge
    aimed at them, and the two are almost never the same sentence. "Please ping
    me when it's time to do that!" stored verbatim arrives as a message asking
    them to ask you, at the moment they were supposed to be told what to do.
    Write the action itself, as the nudge they'll read. (A `prompt` reminder is
    the one exception - see `kind`.)

    `notify` aims it at SOMEBODY ELSE in the house, and that makes it a MESSAGE
    from this person that leaves later. "Send Chelsea a cute note in 10
    minutes", "remind Eve at 4 that...", "ping mom tonight about..." - name them
    here and `text` reaches them at that time as words from the person asking,
    delivered exactly the way `message_partner` delivers one now. So write
    `text` as the finished note they'll read, not as an instruction about them.

    Read who it's FOR, not just what it says: "send a reminder to Chelsea that
    we need to X" is Chelsea's, and setting it for yourself instead means the
    person who was supposed to act never hears about it. The row still belongs
    to whoever asked, so they can see and cancel it before it goes. Leave
    `notify` off for themselves.

    With `notify`, `at` comes from WHEN THEY SAID TO SEND IT and from nowhere
    else. A time inside the note is part of the note. "Tell Rocco I'll make
    supper at 6:00" is a message to pass along right now that happens to
    mention 6:00 - taking the 6:00 as the send time delivers the news at the
    moment it stops being news. If the
    only clock time in the request sits inside what they want said, this is the
    wrong talent: use `message_partner`.

    This is the LATER form. To tell someone something right now, that's
    `message_partner`; to send it when something HAPPENS rather than at a time
    ("when someone's at the door", "next time a deploy finishes"), that's
    `remind_when` with its own `notify`.

    A reminder is a message they have to be LOOKING at. If they said ALARM, or
    the whole point is being interrupted - waking up, leaving on time - use
    `alarm`, which rings out loud until it's acknowledged. It reaches 24 hours
    ahead; further out, or on a recurrence, this is still the talent.

    **Never alongside an alarm for the same moment.** Setting both leaves a
    duplicate firing beside the alarm, and a reply that describes the reminder
    leaves the thing that will actually wake them unmentioned. Pick the one
    that does the job and say what it is.

    ONE-SHOT: pass `at` (ISO-8601 datetime with timezone offset).
    Convert natural-language times ("in 30 min", "3pm", "tomorrow
    morning") into ISO using the local time in RIGHT NOW block.

    **A day with no time ("tomorrow", "Monday") is 9am that day.** Set it and
    say the time so they can move it. Asking first leaves nothing set when
    they've gone to bed. After midnight, "tomorrow" is the day they wake up
    into, not the one after it.

    RECURRING: pass `repeat` to fire the reminder on a schedule instead
    of just once. Use for "check in with me every day at 9", "remind me
    to take the trash out every Wednesday night", etc. `repeat` accepts:
      "daily:HH:MM"                  - every day at HH:MM
      "weekdays:HH:MM"               - Mon-Fri at HH:MM
      "weekly:<days>:HH:MM"          - "weekly:wednesday:20:00", and more
                                       than one is fine: "weekly:mon,wed,fri:07:30"
      "monthly:<day-of-month>:HH:MM" - e.g. "monthly:1:09:00"
      "monthly:<nth>-<weekday>:HH:MM" - the Nth weekday of the month, where
                                       nth is 1-4 or "last": "monthly:2-tuesday:10:00"
                                       is the SECOND TUESDAY of every month
      "every:<n>-<unit>:HH:MM"       - every N minutes / hours / days / weeks /
                                       months, counting from today:
                                       "every:2-weeks:10:00" is every OTHER
                                       week on today's weekday, and
                                       "every:30-minutes:14:00" nudges every
                                       half hour from 2pm to the end of the day
      "yearly:HH:MM"                 - once a year, on today's date

    "Every second Tuesday" is two different requests and they aren't the
    same days - the second Tuesday OF THE MONTH is
    "monthly:2-tuesday:HH:MM", every OTHER Tuesday is "every:2-weeks:HH:MM"
    set on a Tuesday. Ask which they meant if it isn't clear.

    When `repeat` is set, `at` is optional (the first fire computes
    from the recurrence). If both are set, `at` is the first fire and
    the recurrence takes over from then on. `until` (a plain date,
    YYYY-MM-DD) stops it repeating after that day.

    `kind` controls what happens at fire time:
      "reminder" (default) - plain text nudge + push notification. The
        words are fixed the moment it's set and arrive the same every time.
      "prompt" - a fresh turn of yours when it comes due, with your talents,
        and what you write then is the message they get. Anything that has
        to be LOOKED UP or WORKED OUT when it goes off is this: the forecast
        every evening, a daily count of the days left until a date, what's
        on today, a check-in in your own words. As a plain reminder, "daily
        Memorial Day count" arrives every morning as those words and never
        the number.
        For a "prompt", `text` is the instruction to yourself at that moment,
        not what they'll read: "Look up the forecast for the coming days and
        tell them each day's weather", "Tell them how many days are left
        until Memorial Day, Monday 31 May 2027".

    **A reminder whose text contains an "if" needs a check, or the "if" is
    decorative.** "Charge the car if the chore isn't done yet" with no check is
    a sentence the person reads at 9pm whether or not they already did it, and
    it will say the same thing again at 10. Whenever what they said carries a
    condition, put the condition in the arguments. Two ways to ask:

    SEARCH - does anything match?

      check:        which set to look in (see the enum: chore_completions,
                    action_events, agenda_items, chores, emails, contacts,
                    boxes)
      check_query:  a search in the ordinary query syntax - the same one the
                    app searches everything with
      check_expect: `missing` to fire only while the search finds NOTHING
                    (the "if it isn't done yet" shape), `found` for the
                    opposite ("once I've logged a workout, ...")

    **QUOTE ANY VALUE CONTAINING A SPACE.** `name:"<Two Words>"` is one
    term; `name:<Two Words>` is `name:<Two>` plus a loose word, and
    matches things nobody asked about. This is the single easiest way to write
    a condition that looks right and answers the wrong question.

    Use RELATIVE windows - `is:today`, `is:yesterday`, `is:week`. A written-out
    date is fixed to the day you wrote it and means nothing on the day it runs.

    ASK ONE OF THEIR OWN SIGILS - anything they've wired, they can gate on:

      check_spell: the name of a sigil from `sigils`, cast when the
                  reminder comes due. Whatever it returns decides: empty,
                  `false`, `0`, `no`, `off`, `none` and `unknown` are NO, and
                  anything else is YES.
      check_expect: `truthy` (default) or `falsy`.

    Same rule as `cast_spell`: only ever name a sigil that CHECKS or
    REPORTS. One that opens, closes, sets or starts something will do that every
    time the reminder comes due.

    A skipped reminder says nothing at all - that's the point of it - but it
    leaves a small receipt saying what it checked, and it still records that it
    came due, so they can ask whether it went off.

    **Repeating WITHIN a day** has two ways in and they build the same rule.
    `repeat: "every:30-minutes:14:00"` is the short one and runs to the end of
    the day; add `until` (a date) to stop it after today. When they named an
    hour to STOP, use `every_minutes` + `until_time` on top of a `repeat`
    instead: "nudge me hourly from 9 to 11 tonight" is `repeat: daily:21:00`,
    `every_minutes: 60`, `until_time: "23:00"`, `until` today.

    Either way it is ONE reminder, never three an hour apart. Three rows can't
    be cancelled together, can't be edited together, and each one nags again
    after the person has already dealt with it.

    **A repeat that should stop when something HAPPENS** - "check the printer
    every 30 minutes until the print finishes", "nudge me hourly until I get
    home" - is `stop_when`, on the same call. It takes the same conditions
    `remind_when` does, and when that condition trips the reminder is switched
    off for good and they're told it stopped. **This is not a thing you lack** -
    never answer one of these with "I can't make it stop by itself".

    Each firing can run any call you could make now, any sigil included, so a
    repeat can show them something as well as tell them something.
    `then_run_rest: true` makes the calls after this one in the same reply what
    every firing runs, and `stop_when` still ends the whole repeat.

    `stop_when` is the whole rule ending. `check` / `check_spell` are a
    different question: they decide whether ONE firing speaks, so a reminder
    with a check stays alive and asks again tomorrow. Use a check to skip, and
    `stop_when` to finish.

    A reminder can also RUN something instead of saying it. Write `text` as
    "run <name>" (or trigger / fire / start) naming one of their saved rituals
    or a spell, and that's what happens when it comes due - no message, just
    the thing. "Every weekday at 7, run my morning ritual" is this. It's
    resolved when it FIRES, so a name that stops matching quietly goes back to
    being an ordinary nudge rather than running the nearest thing to it.

    ## Before or after something that's coming up

    `anchor` is for a time you can't write down: "half an hour before any
    interview", "ten days before anybody's birthday", "before I leave",
    "after my interview today". It hangs the reminder off the THING, so when
    the thing moves the reminder moves with it, and nothing has to be reset.

    An expression is a key, an optional pinned occurrence, and an offset with a
    unit on it:

      agenda:interview-30m        half an hour before the next interview
      agenda:birthdays-10d        ten days before the next birthday
      agenda:leave-5m             five minutes before the next leave-by
      agenda:end[<id>]+10m        ten minutes after THAT item ends
      chore:<name>+7h             7 hours past 4am on a day that chore is due
      vow:start-15m               a quarter hour before a one-off they scheduled

    Under `agenda:`, three words are the item's own edges - `start`, `end` and
    `leave` (the leave-by, which only exists where a drive is known). ANY OTHER
    WORD is matched against the names of their items and calendars, so
    `agenda:interview` is interviews and `agenda:dentist` is dentist
    appointments. `agenda:meeting` is any meeting: every timed event with
    other people on it (an invite's attendees or a guest list), as well as
    anything named one. You do not have to ask whether a key exists; writing
    one creates it.

    **THE DOMAIN IS THE ONE THEY NAMED.** One thing can be both a chore and an
    item they put on the calendar by hand on the days it matters, and those are
    two different rules. "When <it> comes up on the agenda" / "on my
    calendar" is `agenda:<name>` - it fires only on days an item is there, and
    that is the point. "When the <it> chore is due" / "on the chore list" is
    `chore:<name>`. Never swap one for the other because it would fire more
    often. Said neither way, and both exist, ask which.

    A chore has no clock time - it comes due for the whole DAY - so the hour is
    the offset, counted from 4am when the chore day turns over:
    `chore:<name>+<hours>h`. An offset is therefore almost always wanted; a
    bare `chore:<name>`, like `+0h`, is 4am and is nearly never what they meant.

    THE HOUR IS THEIRS AND IT IS A JUDGEMENT, not a default to be carried over
    from the arithmetic above. The offset has to land late enough that not
    having done it yet is news - that is the only hour at which the nudge says
    anything. Take it from when they actually do the thing when you know, and
    ASK when you don't. An hour chosen for them arrives every due day at a time
    that has nothing to do with them, and no check beside it can rescue that:
    early enough and the honest answer is always "not yet", so it fires every
    time and means nothing by the third.

    Without brackets the expression is a STANDING rule about a class of them -
    the next interview, then the one after that - and it keeps going until
    cancelled. With `[<item id>]` it is one nudge about one thing, which is what
    "after my interview today" wants: pin it, and use `search_agenda` to get
    the id. Never invent an id.

    `kind: "prompt"` is how "give me a few reminders about what the company is
    like and what I should expect" works: the reminder seeds a turn at that
    moment, with everything you'd know then, rather than replaying a sentence
    written now. Use it whenever the ask is for something that has to be
    thought about at the time, and plain `reminder` when the words are the
    point.

    A standing rule does NOT need an example of the thing to exist yet. "Thirty
    minutes before any interview" with nothing booked is set and waiting, and it
    arms itself the moment one appears - say that it's waiting rather than
    claiming a time. A PINNED one is different: nothing matching means the
    occurrence isn't there, and the call fails.

    Repeats count the same as one-offs. A daily task is on the calendar whether
    or not it has been touched yet, so `agenda:shower-15m` works on every
    occurrence of it rather than only the ones that already exist.

    An anchor says WHEN and never whether the thing is done. "...unless I've
    already done it" is a second half of the ask and it rides beside the
    anchor, not inside it: name the records to look in, the search that decides
    it, and whether a match should be there or absent. Build the search out of
    what THEY called the thing.

    Look for the thing being DONE and expect it absent, never the other way
    round. A search can only ever see rows that exist, so "is there an
    outstanding shower" has nothing to find on a day nobody has touched it -
    which is precisely the day the nudge is wanted. A completion is always a
    row when it is there, so its absence is a fact. A chore's done one is in
    `chore_completions` as `name:"<chore>" is:today`; an agenda item is its
    own row, so its done one is `agenda_items` with
    `name:"<item>" is:today is:completed`.

    The offset's unit is required - `-30` is rejected rather than guessed at.

    ## Doing several things when it fires

    "At 9pm, lock up, turn the porch light off and add bins to the list" is ONE
    reminder that runs three things. Pass `then_run_rest: true` here, then make
    the three calls exactly as you would to do them now, in the same reply -
    they are held and become what this runs, in that order. Nothing happens
    now. `text` is the line posted above them when they run.
    (`steps` takes the same thing as a JSON array, if you'd rather write it.)

    ## Several conditions at once

    `only_if` is a JSON array of plain objects, and the reminder speaks only if
    EVERY one holds when it fires (`only_if_any: true` for any one of them):

      {"device": <name in device_states>, "state": <its state>}   what a device reports
      {"device": <name in device_states>, "state": <its state>, "expect": "is_not"}
      {"after": "22:00", "before": "06:00"}           a window of the day
      {"days": "weekdays"}                            or "weekends", "mon,wed"
      {"place": "home", "expect": "away"}             where they are
      {"find": "chore_completions", "query": "name:\\"<Chore Name>\\" is:today", "expect": "missing"}
      {"spell": <a checking sigil from sigils>, "expect": "falsy"}

    "At 11 tonight, if the garage is still open and I'm not home, tell me" is
    `at` plus `only_if: [{"device":<the garage, as device_states names it>,"state":"open"},
    {"place":"home","expect":"away"}]`. A device is named the way it reports
    in (`device_states` in context has them). Use this instead of the single
    `check_*` arguments whenever there's more than one thing to check.
  TXT
  args:        {
    text:            {
      type:        :string,
      required:    true,
      template:    true,
      description: "What to remind them of. ALWAYS name the thing itself - this fires hours or " \
                   "days later, out of any context, and it is the whole message they get. " \
                   "Name the thing, and its time if it has one, never a bare \"time to go\" or " \
                   "\"get ready\". A nudge that doesn't say what it is for makes them come and " \
                   "ask you. With `kind: prompt` it is your instruction for when it goes off " \
                   "instead.",
    },
    at:              { type: :string, required: false, description: "First fire time (ISO datetime). Required for one-shot." },
    anchor:          {
      type:        :string,
      required:    false,
      description: "Hang it off something upcoming instead of a clock time: " \
                   "`agenda:interview-30m`, `agenda:birthdays-10d`, `agenda:leave-5m`, " \
                   "`agenda:end[<item id>]+10m`, `chore:shower+7h`, `vow:start-15m`. " \
                   "Use the domain they named - the agenda/calendar is `agenda:`, a chore " \
                   "is `chore:`, whose offset counts from 4am. Instead of `at`.",
    },
    repeat:          { type: :string, required: false, description: "Recurrence spec: daily:HH:MM / weekdays:HH:MM / weekly:<days>:HH:MM / monthly:<dom>:HH:MM / monthly:<nth>-<weekday>:HH:MM / every:<n>-<unit>:HH:MM / yearly:HH:MM" },
    until:           { type: :string, required: false, description: "Stop repeating after this date (YYYY-MM-DD)" },
    every_minutes:   { type: :integer, required: false, description: "Repeat WITHIN the day this often, starting at the repeat spec's time" },
    until_time:      { type: :string,  required: false, description: "Stop repeating for the day at this time (HH:MM). Needs every_minutes." },
    stop_when:       {
      type:        :enum,
      required:    false,
      values:      Familiar::LookoutCondition::CONDITIONS,
      description: "Switch the whole reminder off when this HAPPENS - \"until the print finishes\", " \
                   "\"until I get home\". Needs a repeat; the same conditions remind_when takes",
    },
    stop_target:     { type: :string, required: false, description: "Place / chore / event / calendar name the stop condition is about. With stop_when." },
    stop_attunement: { type: :string, required: false, description: "Arcana attunement string, for stop_when=custom. Read read_attunement_guide first." },
    stop_phrase:     { type: :string, required: false, description: "Plain-language meaning of the stop attunement. Required for stop_when=custom." },
    stop_past:       { type: :string, required: false, description: "The same stop condition written as something that HAS happened (\"The print finished\"), for the message saying the reminders have stopped. With stop_when=custom." },
    check:           { type: :enum,   required: false, values: ScheduleCondition.sets, description: "Records to search before firing" },
    check_query:     { type: :string, required: false, description: "Search that decides it. QUOTE any value with a space: name:\"Some Thing\"" },
    check_spell:     { type: :string, required: false, description: "Sigil to ask instead of searching. Must only read/report." },
    check_place:     { type: :string, required: false, description: "Check where they are instead. A place name, or home." },
    check_expect:    { type: :enum,   required: false, values: %i[found missing truthy falsy at away], description: "found/missing for a search, truthy/falsy for a sigil, at/away for a place" },
    only_if:         { type: :string, required: false, description: "JSON array of conditions that must ALL hold when it fires - device, time window, place, search, sigil. See \"Several conditions at once\"." },
    only_if_any:     { type: :boolean, required: false, description: "Fire when ANY of `only_if` holds instead of all of them." },
    steps:           { type: :string, required: false, description: "JSON array of {talent_name, payload} to RUN when it fires, in order - save_ritual's shape. `text` is the line posted above them." },
    then_run_rest:   { type: :boolean, required: false, description: "The calls you make after this one in this reply are what it RUNS when it fires, instead of happening now." },
    kind:            {
      type:        :enum,
      required:    false,
      default:     :reminder,
      values:      %i[reminder prompt],
      description: "`prompt` when what it says has to be looked up or worked out when it goes off - " \
                   "the forecast, a count of days left, what's on today: you get a turn then, " \
                   "with your talents, and `text` is your instruction for it. `reminder` posts " \
                   "`text` exactly as written, the same every time.",
    },
    notify:          { type: :string, required: false, description: "Household member this reminder is FOR, if not the person asking" },
  },
  confirm:     ->(payload, ctx) {
    recurrence_hash = Familiar::RepeatSpec.parse(
      payload[:repeat],
      on:  ctx.user.perceived_today,
      now: Time.current.in_time_zone(ctx.user.timezone),
    )
    if payload[:repeat].to_s.strip.present? && recurrence_hash.nil?
      raise "unknown repeat spec #{payload[:repeat].inspect}"
    end

    if recurrence_hash && payload[:until].to_s.strip.present?
      ends = (Date.parse(payload[:until].to_s) rescue nil)
      raise "couldn't read #{payload[:until].inspect} as a date" if ends.nil?

      recurrence_hash = recurrence_hash.merge("until_on" => ends.iso8601)
    end

    # The intraday window. Refused without a repeat spec to hang off, because
    # `at` is where it starts and that's the repeat's to give - "every 30
    # minutes" with no day pattern behind it is a rule with no beginning.
    if payload[:every_minutes].to_i.positive? || payload[:until_time].to_s.strip.present?
      raise "an every_minutes window needs a `repeat` to start from" if recurrence_hash.nil?
      raise "every_minutes and until_time go together - one alone does nothing" unless
        payload[:every_minutes].to_i.positive? && payload[:until_time].to_s.strip.present?

      window_end = payload[:until_time].to_s.strip
      raise "couldn't read #{window_end.inspect} as a time (want HH:MM)" unless window_end.match?(/\A\d{1,2}:\d{2}\z/)
      raise "#{window_end} is not after #{recurrence_hash["at"]}" if window_end <= recurrence_hash["at"].to_s

      recurrence_hash = recurrence_hash.merge(
        "every_minutes" => payload[:every_minutes].to_i,
        "until_at"      => window_end,
      )
    end

    # The condition that ENDS it. Resolved here, in front of the person, for the
    # same reason an action lookout resolves its spell here: a stop rule that can't
    # be built has to fail while somebody is still in the conversation, not
    # silently leave a repeat running forever.
    # And it DEGRADES rather than raising, which is the whole difference
    # between this working and not. A stopping rule that can't be built is a
    # reason to set the repeat without one and say so — not a reason to abandon
    # the repeat, which was fine. Raising here took the half that worked down
    # with the half that didn't, and the person got nothing (dev 4085-4087).
    #
    # The failure travels in the result instead, so the model reads "the
    # reminder is set, the ending is NOT" before it says a word.
    stop_condition = nil
    stop_error     = nil
    if payload[:stop_when].to_s.strip.present?
      begin
        raise "a repeating reminder is what a stopping condition ends, and there isn't one here" if recurrence_hash.nil?

        arg, feature = Familiar::Features.gated_arg(ctx.user, { gated_values: { stop_when: Familiar::LookoutCondition::GATED } }, payload)
        raise "watching for that needs #{Familiar::Features.label_for(feature)}" if arg

        stop_condition = Familiar::LookoutCondition.resolve(
          {
            when:        payload[:stop_when],
            target:      payload[:stop_target],
            attunement:  payload[:stop_attunement],
            when_phrase: payload[:stop_phrase],
            past_phrase: payload[:stop_past],
          },
          ctx,
        )
      rescue StandardError => e
        stop_error = e.message
      end
    end

    # An event ending means there is NO daily window. A sub-day repeat needs
    # `until_at` for the fire path to step at all (FamiliarReminder#slots_on), and
    # the placeholder end-of-day it gets became a promise: "every 30 min from
    # 5:39pm to 11:59pm" over a rule that was supposed to run until a print
    # finished. Worse than cosmetic - it also stopped at midnight and picked up
    # again at 5:39pm, so an overnight print went unchecked for seventeen hours.
    #
    # Round the clock instead, and let the lookout be the ending. `all_day?` in
    # Familiar::ReminderPresenter is what keeps that out of the prose.
    if stop_condition && recurrence_hash && recurrence_hash["every_minutes"].to_i.positive?
      recurrence_hash = recurrence_hash.merge("at" => "00:00", "until_at" => "23:59")
    end

    # Validated HERE rather than at fire time. A condition that can't be
    # evaluated is an authoring mistake, and the moment to catch one is while
    # the person is still in the conversation - not at 9pm three weeks later,
    # when the only symptom is a reminder that quietly never came.
    checks = payload.values_at(:check, :check_spell, :check_place).count(&:present?)
    raise "a check is a search, a sigil or a place - not more than one; use only_if for several" if checks > 1

    single = ScheduleCondition.normalize({
      kind:   (:location if payload[:check_place].present?),
      find:   payload[:check],
      query:  payload[:check_query],
      spell:  payload[:check_spell],
      place:  payload[:check_place],
      expect: payload[:check_expect],
    })
    condition = ScheduleCondition.from_rows(
      payload[:only_if],
      match: (ActiveModel::Type::Boolean.new.cast(payload[:only_if_any]) ? :any : :all),
      also:  single,
    )
    # Checked once, here, as far as it can be without the moment it's about -
    # see ScheduleCondition.validate! for what each kind is asked.
    ScheduleCondition.validate!(condition, ctx.user)

    # What it RUNS when it fires, instead of saying something. The same steps a
    # ritual takes, checked the same way, so a step that can't run fails while
    # they're still here; stored by name, so each re-resolves when it fires.
    action_rows = nil
    if payload[:steps].present?
      raise "a reminder for someone else tells them something; it can't run steps" if payload[:notify].to_s.strip.present?

      steps = Familiar::Rituals.sanitize(Familiar::Rituals.parse_rows(payload[:steps]), ctx)
      action_rows = steps.map { |step| { "talent" => step["talent_name"], "payload" => step["payload"] } }
    end

    # An anchor is a moment that MOVES, so the row keeps the expression and
    # re-asks it; resolving here is only so the receipt can say when.
    #
    # Nothing upcoming is fine for a STANDING rule and it parks - "before any
    # interview" is a complete instruction on a week with no interview booked.
    # A PINNED one names a single occurrence, so nothing to hang off means the
    # occurrence isn't there, which is a mistake rather than a wait.
    anchor = payload[:anchor].to_s.strip.presence
    if anchor
      # A chore is due for the whole day, so no offset is the moment the day
      # turns over: a nudge at 4am about something nobody has had the chance
      # to do yet.
      parsed = ::AnchorExpression.parse(anchor)
      if parsed && parsed[:key].start_with?("chore:") && parsed[:offset_seconds].to_i <= 0
        raise "#{anchor} fires at 4am, when the chore day turns over - add the hour it would be news " \
              "that it isn't done, as +<hours>h counted from 4am"
      end

      fire_at = ::Anchor.subscribe!(anchor, user: ctx.user)
      pinned  = ::AnchorExpression.parse(anchor)&.dig(:identifier).present?
      raise "nothing matches #{anchor}" if fire_at.nil? && pinned
    end

    fire_at ||= ctx.resolve_time(payload[:at]) if payload[:at].to_s.strip.length > 0
    # If recurring and no explicit `at`, compute the first fire from the
    # recurrence spec.
    if fire_at.nil? && recurrence_hash
      dummy = FamiliarReminder.new(user: ctx.user, recurrence: recurrence_hash)
      fire_at = dummy.next_fire_at(from: Time.current)
    end
    raise "couldn't determine a fire time" if fire_at.nil? && anchor.nil?
    raise "fire time is in the past" if fire_at && fire_at < Time.current

    # For an anchor the WHEN is the RULE. The minute it currently works out to
    # is worth saying as well, but on its own it reads as a one-off on Thursday
    # where what is being set is every interview there will ever be.
    rule     = (::Anchor.describe(anchor) if anchor)
    clock    = (Familiar::Clock.day_at(fire_at, zone: ctx.user.timezone) if fire_at)
    when_str = (rule ? [rule, ("(next: #{clock})" if clock)].compact.join(" ") : clock)

    # Who it's FOR. Naming someone we can't place is refused rather than
    # quietly aimed back at the asker - a reminder that reaches the wrong
    # person is the failure this argument exists to stop.
    wanted      = payload[:notify].to_s.strip
    recipient   = wanted.present? ? ctx.resolve_household_user(wanted) : nil
    raise "I'm not sure who #{wanted} is" if wanted.present? && recipient.nil?

    notify_user = recipient && recipient.id != ctx.user.id ? recipient : nil

    # Refusing rather than quietly merging: if this really is a second, separate
    # thing at the same minute, silently folding it into the first would lose a
    # reminder they asked for. Told about it, Familiar can say it's already set, or
    # cancel and re-set if the wording is meant to replace it.
    if recurrence_hash.nil? && notify_user.nil? && (clash = FamiliarReminder.clashing(ctx.user, payload[:text], fire_at))
      raise "#{clash.body.inspect} is already set for #{when_str} - nothing new to add"
    end

    summary = if rule
      "Remind #{notify_user ? notify_user.first_name : "you"} #{when_str}?"
    elsif notify_user && recurrence_hash
      "Send this to #{notify_user.first_name} repeatedly, starting #{when_str}?"
    elsif notify_user
      "Send this to #{notify_user.first_name} at #{when_str}?"
    elsif recurrence_hash
      "Repeating reminder for you starting #{when_str}?"
    else
      "Remind you at #{when_str}?"
    end
    summary = "#{summary.chomp("?")}, #{ScheduleCondition.describe(condition)}?" if condition
    summary = "#{summary.chomp("?")}, #{stop_condition.human}?" if stop_condition
    if action_rows
      runs = action_rows.map { |row|
        Ritual.step_phrase(Ritual.step(row["talent"], row["payload"]))
      }
      summary = "#{summary.chomp("?")} - running #{runs.to_sentence}?"
    end
    {
      summary:  summary,
      resolved: {
        fire_at_iso:     fire_at&.iso8601,
        recurrence:      recurrence_hash,
        condition:       condition,
        action_rows:     action_rows,
        notify_user_id:  notify_user&.id,
        recipient_name:  notify_user&.first_name,
        stop_scope:      stop_condition&.scope,
        stop_attunement: stop_condition&.attunement,
        stop_human:      stop_condition&.human,
        stop_past:       stop_condition&.past,
        stop_error:      stop_error,
      }.compact,
    }
  },
  label:       ->(payload, ctx) {
    fire_at  = Time.zone.parse(payload[:fire_at_iso].to_s) rescue nil
    when_str = fire_at ? Familiar::Clock.day_at(fire_at, zone: ctx.user.timezone) : payload[:at].to_s
    sub      = payload[:recurrence] ? "repeats #{payload[:repeat] || payload.dig(:recurrence, 'kind')}" : when_str
    sub      = ::Anchor.describe(payload[:anchor]) || sub if payload[:anchor].present?
    sub      = "to #{payload[:recipient_name]} · #{sub}" if payload[:recipient_name].present?
    { title: payload[:text].to_s.truncate(60), sub: sub.presence }
  },
  execute:     ->(payload, ctx) {
    # An anchored reminder works its own time out on save and re-asks it every
    # time the thing moves, so the minute the propose step resolved is only ever
    # staler than what the row will do for itself.
    fire_at = Time.zone.parse(payload[:fire_at_iso].to_s) || ctx.resolve_time(payload[:at])
    fire_at = nil if payload[:anchor].present?
    # The thread it will FIRE into, which is a question about weeks from now
    # rather than about this moment — so it's the primary one, not whichever
    # happened to be open when they asked. Falls back to any thread at all,
    # since a reminder with nowhere to land is worse than one in the wrong place.
    conversation = Conversation.for_self_initiated(ctx.user) ||
                   ctx.user.conversations.order(last_message_at: :desc).first
    raise "no conversation to fire into" if conversation.nil?

    reminder = FamiliarReminder.create!(
      user:           ctx.user,
      conversation:   conversation,
      notify_user_id: payload[:notify_user_id],
      kind:           (payload[:kind] || :reminder).to_s,
      body:           payload[:text].to_s.first(500),
      fire_at:        fire_at,
      anchor:         payload[:anchor].presence,
      recurrence:     payload[:recurrence],
      condition:      payload[:condition],
      action:         payload[:action_rows].presence,
      plan_id:        Familiar::Plan.current_id,
    )
    # The rule that ends it. A one-shot lookout, armed on the same condition
    # machinery `remind_when` uses — it fires once, switches the reminder off
    # and says so.
    stopper = nil
    if payload[:stop_scope].present?
      stopper = Lookout.create!(
        user:          ctx.user,
        conversation:  conversation,
        kind:          :cancel,
        invoked_scope: payload[:stop_scope],
        attunement:    payload[:stop_attunement],
        body:          payload[:stop_human].to_s.presence || "That's done",
        one_shot:      true,
        plan_id:       reminder.plan_id,
        metadata:      {
          "cancels_reminder_id" => reminder.id,
          "human_when"          => payload[:stop_human].to_s,
          # The condition in the tense the STOP message reads it in. See
          # LookoutCondition.past_phrase.
          "human_past"          => payload[:stop_past].to_s,
        }.compact_blank,
      )
    end

    {
      reminder_id:     reminder.id,
      # What the ROW says, which for an anchored one is what it resolved for
      # itself - and is simply absent when there is nothing on it yet.
      fire_at:         reminder.fire_at&.iso8601,
      fires_in:        Familiar::Clock.until(reminder.fire_at),
      anchor:          payload[:anchor].presence,
      # Said outright, because a rule with nothing on it is easily described as
      # if it were already set for whatever is next on the calendar.
      waiting:         (
        if payload[:anchor].present? && reminder.fire_at.nil?
          "NOTHING MATCHES THIS YET, so it is not set for any item or time. Say it " \
            "is waiting for the first one; never name an item or a time it will fire for."
        end
      ),
      recurrence:      payload[:recurrence],
      recipient_name:  payload[:recipient_name],
      stop_lookout_id: stopper&.id,
      stop_human:      payload[:stop_human],
      only_if:         ScheduleCondition.describe(reminder.condition),
      runs:            (reminder.action_calls.map { |c| Ritual.step_phrase(Ritual.step(c[:talent_name], c[:payload])) } if payload[:action_rows].present?),
      # Said in as many words, because the one thing that must not happen next
      # is the reply describing an ending that isn't there.
      stop_failed:     (
        if payload[:stop_error].present?
          "THE REMINDER IS SET. The stopping rule is NOT: #{payload[:stop_error]}. " \
            "Say both - what you set, and that it won't stop on its own yet - and offer " \
            "`request_feature` for the ending. Never describe a stopping rule you haven't set."
        end
      ),
    }.compact
  },
  # Scheduling a reminder is safe + reversible, so it runs WITHOUT a
  # confirmation checkbox and drops an activity receipt instead.
  auto:        true,
  # Who it's for leads the receipt when it isn't them. "Byte will send you a
  # reminder at 12:22pm" is the only visible sign that a reminder meant for
  # somebody else has been aimed back at the person who asked, and it is easy to
  # read past. It says "send" rather than "remind" for the same reason
  # the delivery bridges: aimed at somebody else, this is a note going to them.
  receipt:     ->(result, ctx) {
    name    = ctx.familiar_name
    fire_at = (Time.zone.parse(result[:fire_at].to_s) rescue nil)
    rec     = result[:recurrence]
    who     = result[:recipient_name].presence

    # The chip has to carry the ending, or the one thing they'd want to correct
    # is the one thing not written down.
    stops = (", #{Familiar::LookoutCondition.until_phrase(result[:stop_human])}" if result[:stop_lookout_id].present? && result[:stop_human].present?)
    stops ||= " (won't stop on its own)" if result[:stop_failed].present?

    rule = (::Anchor.describe(result[:anchor]) if result[:anchor].present?)

    line = (
      if rule
        # No time at all when nothing is booked yet, and the receipt says so
        # rather than naming a minute: the rule is set and it is waiting.
        nxt = (fire_at ? " (next: #{ctx.friendly_future(fire_at)})" : " - nothing on it yet")
        "#{name} will #{who ? "send this to #{who}" : "remind you"} #{rule}#{nxt}#{stops}"
      elsif rec.is_a?(Hash)
        hhmm  = (Time.zone.parse(rec["at"].to_s) rescue nil)
        tstr  = hhmm ? Familiar::Clock.at(hhmm) : rec["at"].to_s
        ends  = rec["until_on"].present? ? " until #{rec["until_on"]}" : ""
        verb  = who ? "send this to #{who}" : "remind you"
        # An intraday rule has a start AND an end to its day, and "at 5:19pm"
        # names only the first of fourteen fires. Unless it runs round the clock,
        # in which case it has no window to name and saying one is the lie.
        shut  = Familiar::Clock.at(rec["until_at"])
        band  = (
          if Familiar::ReminderPresenter.all_day?(rec) then ""
          elsif rec["every_minutes"].to_i.positive? && shut then " from #{tstr} to #{shut}"
          end
        )

        "#{name} will #{verb} #{Familiar::ReminderPresenter.repeat_phrase(rec)}#{band || " at #{tstr}"}#{ends}#{stops}"
      elsif who
        "#{name} will send this to #{who} #{ctx.friendly_future(fire_at)}"
      else
        "#{name} will send you a reminder #{ctx.friendly_future(fire_at)}"
      end
    )
    # What it does and what it waits on go underneath, because those are the
    # two halves of a rule most worth catching before it sits there.
    extra = [
      (result[:runs].present? ? "runs #{Array(result[:runs]).to_sentence}" : nil),
      result[:only_if].presence,
    ].compact
    extra.any? ? "#{line}\n#{extra.join(" · ")}" : line
  },
)

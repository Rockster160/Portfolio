Familiar::Talents.register(
  name:         :remind_when,
  summary:      "When something HAPPENS - arriving, leaving, a chore done, an item added, a " \
                "sensor, a reading at 200 - nudge or DO things then: \"when I get home, porch " \
                "light on\", \"once I leave, navigate to X\", \"<their sigil> next time an " \
                "item's added\".",
  description:  <<~TXT,
    Set a reminder that fires when a real-world CONDITION happens, not at a
    clock time. Use for "remind me to X when / the next time I <arrive /
    leave / do> Y". For plain time-based reminders use schedule_reminder.

    This is a nudge that fires once and evaporates. "Add an agenda task to
    shower once I get home" is asking for a row on the AGENDA, so it's
    `add_agenda_item` - the condition just tells you when to put it. Reach
    for this talent only when the nudge itself is the thing they wanted, or
    alongside an agenda item when they want both.

    `when` picks the condition:
      "arrive" - when THIS PERSON gets to a place. `target` = the place name
                 ("Costco", "the gym", "home").
                 e.g. "remind me to grab my prescription next time I'm at Costco".
                 It watches THEIR phone and THEIR car, so it can only ever
                 mean them. Never put another person's name in `target` here:
                 it doesn't watch for her, it watches for them, and the reminder
                 fires when the wrong person gets home.
                 Somebody else arriving is `custom`, and only if something in
                 the house actually reports it - her car, a door, a sensor.
                 `read_attunement_guide` is what says whether anything does. When
                 nothing does, that is a real `request_feature`, and saying so
                 is the honest answer rather than a failure.
                 Every arrival or departure ANYWHERE - no place in what they
                 said, or "wherever I am" - is not this; it's "travel".
      "depart" - when they leave a place. `target` = the place name.
                 With no place named - "when I leave", "the next time I
                 head out", "set the depart check" - the place is where they
                 are NOW: call `check_location` for it. Never take one off
                 their calendar; an event later in the week is not where they
                 are standing.
                 "Anywhere but home" (or anywhere but some other place) is
                 `except: "home"` with no `target`, for either arrive or
                 depart: "tell Chelsea I'm on my way the next time I leave
                 somewhere that isn't home". It is a real lookout, never a
                 `request_feature`. `except` works the same on chore and
                 event ("any chore but the dishes"), and a `custom`
                 attunement excludes with a leading `-` on any term.
      "travel" - EVERY arrival AND departure, anywhere at all. `target` is
                 whose: "phone" (where they are), "car", or "both" (the
                 default). ONE call covers both devices and both directions -
                 "any time my phone or the car arrives or leaves" is
                 `when: "travel"`, `repeat: true`, and nothing else. Never
                 ask them for a place, and never hand-write a `travel`,
                 `tesla_travel` or `trytravel` attunement for this; `trytravel`
                 is every raw report, a Bluetooth blip in the garage included.
                 "When I get home" or any other named place is never this - it
                 is `arrive` with that `target`, whatever runs afterwards.
      "chore"  - when a chore is marked done. `target` = the chore name
                 ("Brush Teeth"). e.g. "next time I brush my teeth, remind
                 me to floss". Never when it comes DUE - that is
                 `schedule_reminder` with a `chore:` anchor.
      "event"  - when they log an activity/event. `target` = the event name
                 ("Coffee", "Workout").
      "agenda" - when something is ADDED to one of their calendars, and only
                 then. `target` = the calendar name ("Ours", "our agenda",
                 "Work").
                 e.g. "whenever something's added to our agenda, let me know".
                 It does NOT fire when an item comes due. "Tell me when
                 Shower is due", "message me when a task comes up" belongs to
                 `schedule_reminder`, hung off the thing itself - an
                 `agenda:` anchor when they said the agenda or calendar, a
                 `chore:` one when they said the chore. "If it isn't done yet"
                 is a state check on that same call; its description has both
                 shapes. Asked for exactly that, a companion set this condition
                 and then said it was set for the due time; the receipt
                 underneath read "when something's added", and the next thing
                 added to that calendar would have fired it.
      "whisper" - the dog's day changing. `target` is one of `up` (she wakes
                 up), `nap` (she goes down for a nap), `bedtime` (she goes down
                 for the night), `home` (she gets back), `out` (she leaves).
                 e.g. "tell me when the puppy wakes up", "let me know when
                 Whisper's home". Anyone in the house can set one, whoever
                 actually logs her events - so never answer one of these with
                 "she's not mine to watch". **Everything about her sleeping is
                 ambiguous** - "goes down", "goes to bed", "goes to sleep" mean
                 her afternoon nap as often as they mean her night, and usually
                 the nap. Ask which they meant unless they said "for the night"
                 or named a nap outright; picking one quietly sets a lookout that
                 fires at the wrong end of the day.
                 Use this rather than `event` or a hand-written attunement: every
                 one of her events is named "Whisper", so an `event` lookout on
                 her fires on pees, walks and dinners too.
      "deploy" - when a Portfolio deploy finishes, whether it succeeded or
                 failed. No `target`, and never ask which deploy, app or
                 branch - there is only one, so "let me know when the next
                 deploy finishes" is this call as it stands. Pair with `repeat: true` for a standing
                 "ping me on every deploy"; you'll be told which outcome it
                 was when it fires.
      "call"   - when a call on their Mac ends: the app on the call lets go of
                 the mic. No `target`. "Until I'm off the call" ends here:
                 "keep X on until I'm off the call" is X now, plus this lookout
                 running whatever turns X off. Never the calendar's end time
                 instead - calls run early and late.
      "delivery" - when a package on their delivery list arrives: its
                 delivered email lands, or it's marked arrived by hand.
                 `target` is which: "today" for the ones due today (overdue
                 ones still expected included), a few words from one
                 package's name ("the desk"), or nothing for any package at
                 all. "Let me know when my Amazon deliveries arrive today" is
                 `target: "today"`, `repeat: true`, `expires: "today"` - one
                 push as each one comes, not just the first.
      "custom" - anything else that happens: a list getting an item, a summons
                 arriving, the car parking - and everything PHYSICAL, which is
                 most of what people actually want watched. The doorbell, the
                 cameras, the door and kennel sensors, the buttons around the
                 house and the printer all report in as ordinary invocations, so
                 "tell me when someone's at the front door" is this. Pass
                 `attunement` instead of `target`. USE ONE OF THE NAMED CONDITIONS
                 ABOVE WHEN ONE FITS - they're resolved against real chores,
                 places and calendars, and a hand-written attunement is not. This
                 is for what they don't cover.

    `attunement` (custom only) is an Arcana attunement string, shaped like
    `item:action:added item:list:name:/^<List Name>$/`. **Call
    `read_attunement_guide` before writing one, every time** - it returns the
    syntax plus the attunements already running on their own automations, and
    copying a real key path from those is the difference between a lookout that
    fires and one that silently never does. Do not guess at payload keys.

    **Not knowing the format is never a reason to decline.** The guide is a
    talent call, in this same turn, and it costs the person nothing. Declining
    without calling it reads as a missing feature when it is a lookup that
    hasn't happened yet. Read the guide, then set the lookout.

    That talent is also how you find out whether something is watchable in the
    first place, by passing what they called it (`about: "doorbell"`). The house
    sensors and cameras appear NOWHERE else you can see - not in `attuned_spells`,
    not in any context section - so your not knowing about a thing is not
    evidence it isn't there. **Search before you tell anyone you can't watch
    something.** Saying there's nothing to watch while automations for it are
    running is the failure this exists to prevent, and repeating it after they
    say it's set up is worse.

    `when_phrase` (custom only) says what that attunement MEANS, in their words:
    "when something is added to the Claude list", "when the car parks at home".
    It's what they'll read in their reminders list; the attunement itself shows
    underneath as the detail. Write it the way they said it, starting with
    "when", and don't describe the syntax - "when item:action:added fires" tells
    them nothing they wanted to know.

    `past_phrase` (custom only) is that same condition once it HAS happened:
    "The print finished", "The car parked at home". It's read back in the
    sentence saying whatever this was holding has now stopped, where the
    "when..." form doesn't fit. The built-in conditions already know their own
    past tense; a custom attunement only has the words you give it.

    `text` is what to remind them of. It fires ONCE by default (the next time
    the condition happens) and is then gone, however often the thing keeps
    reporting. So a reading crossing a number is one lookout as it stands: "let
    me know once the nozzle gets to 200" is an attunement matching a reading of
    200 or more, and it fires on the first one and stops. It waits for the
    next report, so how old the last reading you can see is has no bearing on
    it. Set `repeat` true only if they clearly want it
    every time ("every time I get home...", "whenever X comes up") - a
    standing rule about a thing that recurs is every time, not the next one.

    **A repeating lookout bounded in time needs `expires`, and they say so more
    often than they realise.** "Let me know each time the doorbell sees
    somebody TODAY" is `repeat: true` with `expires: "today"` - without the
    second half it keeps pinging them next week about a day that's over, and
    the only way it stops is somebody noticing and deleting it. Any "today",
    "this week", "while I'm away", "until Friday" is this. A lookout with no
    end is for the standing ones: deploys, the Claude list, the front door
    generally.

    **How you write `text` depends on `repeat`, and it matters.** A one-shot
    fires once and you compose the message then, so `text` can be about the
    intent. A REPEATING one is delivered exactly as written, every single time,
    without you in the loop - it's a feed, and a feed doesn't need you to say
    it in a fresh way sixty times a day. So write those as the finished
    sentence they'll read, naming the thing that happened, not a restatement of
    what they asked for. Whatever the invocation carries -
    the item, the title - is appended for you, so don't try to write it in.
    **Open it with a glyph**, since nothing adds one for you and these land on
    a lock screen where the first character is what's read first.

    `text` is a LIQUID TEMPLATE, which matters as soon as they want anything
    other than a fixed sentence with the detail on the end:
    - `{{ name }}` is what changed, and any other key reads straight off the
      invocation - `{{ list }}`, `{{ section }}`. Writing one of these puts the
      detail where they want it instead of at the end, and nothing is appended.
    - Filters clean it up: `{{ name | remove: ">" | strip }}` for a list whose
      items arrive prefixed, `{{ name | truncate: 40 }}` for a long one.
    - `{% if %}` picks between two messages:
      `{% if outcome == "failed" %}❌ it broke{% else %}🚀 all good{% endif %}`.
    - `{{ now }}`, `{{ today }}`, `{{ weekday }}`, `{{ user }}`, `{{ familiar }}`
      and `{{ greeting }}` are there whatever the invocation was.
    - Arriving and leaving carry `{{ action }}` (`arrived` / `departed`),
      `{{ location }}` and `{{ source }}` (`phone` / `tesla`). "Any time my
      phone or the car arrives or leaves, send me 'Phone: Arrived at Home'" is
      one `travel` lookout with this text:
      `{% if source == "tesla" %}🚗 Car{% else %}📱 Phone{% endif %}: {{ action | capitalize }} {% if action == "arrived" %}at {% endif %}{{ location }}`

    A plain sentence is still the right answer most of the time. Reach for a
    template when they've said something a sentence can't do - where the detail
    goes, what to strip off it, or which of two things to say.

    `banner: true` posts it as a small banner in the thread - the pill a
    receipt is - instead of a message: `text` exactly as written, never
    composed, never unread, and nothing buzzing the phone. For a feed they want
    noted rather than announced: "show my phone and car arriving and leaving
    as banners", "just a banner, not a notification". A glyph opening `text`
    becomes the banner's icon. It is a way of SAYING something, so it doesn't
    combine with `notify`, `run`, `timer`, `ritual` or `steps`.

    `notify` (optional) sends it to a household member instead of the user:
    "whenever I add to our agenda, let Rocco know" → notify="Rocco". It reaches
    them as a message FROM this person, delivered the same way `message_partner`
    delivers one now - so this is also how "message Chelsea when someone's at
    the door" or "tell her the next time a deploy finishes" gets done, and
    `text` should be written as the note they'll actually read. Omit for an
    ordinary reminder-to-self. Must be someone in the household.

    ## Doing something instead of saying something

    `run` turns this from a nudge into an automation: name a spell from
    `attuned_spells` and it is INVOKED when the condition hits, with no model
    in the loop. "Trigger <spell> the next time the doggy door opens" is
    `when: "custom"` with the sensor's attunement and `run:` that spell's
    name from `attuned_spells`.

    `run` can also name a SIGIL from `sigils`, with its arguments in
    `run_args` - the same arguments `cast_spell` takes. "Once I leave
    the event, navigate me to <place>" is `when: "depart"` with `run:` the
    navigate sigil's name and `run_args:` its arguments. That is
    the shape whenever the thing should happen when they GET somewhere or LEAVE
    somewhere, not at a time: `schedule_sigil` guesses a clock time off the
    calendar, and the event never ends on the minute it was booked to.

    **A sentence that opens with one of their sigil names is that
    sigil.** "<sigil> <words> on <where> the next time <thing happens>"
    is `run:` that sigil, its words and its target in `run_args`, hung off
    the condition. The name they used is the thing they want done, so it runs
    as written even when the word sounds like ringing or a message - a
    sigil that shouts on a hearth shouts on that hearth, and nothing else
    makes it shout there.

    **Showing them something when it happens is a sigil too.** A sigil whose
    description says it posts a picture, a frame or a reading into the thread
    posts it there when the lookout runs it, and `text` is the line posted
    above it. "Next time the front door sees somebody, send me the image" is
    the doorbell's attunement, `run:` the camera sigil that posts a frame,
    `run_args:` the doorbell camera, and `text` saying who's at the door - the
    picture arrives with the alert, in one lookout.

    `delay` (seconds, up to 900) waits that long after the condition before
    running it - "ten seconds after the doggy door" is `delay: 10`. It only
    applies with `run`.

    This is a real capability, so don't decline it: one call sets the lookout,
    the wait and what it runs. Use `run` when they want a THING to happen or
    something SHOWN; if they only want to be told, that's `text` as usual.
    `notify` and `run` don't combine - one is a message to another person, the
    other runs in this thread.

    ## Running a chain of things

    `ritual` names one of their saved rituals, and `steps` is a sequence
    written for this lookout alone - the same JSON array `save_ritual` takes, in
    order, waits (`set_timer` with `then_continue: true`) and all. Either one
    runs the whole chain when the condition hits, with no model in the loop:

      "When <thing happens>, wait <minutes they said>, then <spell>"
        when: <the condition>, attunement or target: <the thing happening>,
        steps: [{"talent_name":"set_timer","payload":{"minutes":<minutes they said>,"then_continue":true}},
                {"talent_name":"cast_spell","payload":{"name":<the spell from attuned_spells>}}]

    A single timer with nothing else is still `timer` on its own.

      "Run my <ritual> the next time I get home" -> when: "arrive",
        target: "home", ritual: <that ritual's saved name>

    These are one-offs unless they say every time, exactly like a reminder.
    Use `steps` for anything more than a single spell; `run` is still the one
    for exactly one spell. A chain that is worth keeping for its own sake -
    "and save that as my wind-down" - is `save_ritual` first, then `ritual`
    here. `delay` applies to these too. They don't combine with `run`,
    `timer` or `notify`, and `text` is the line posted above what ran.

    `timer` starts a COUNTDOWN each time the condition hits, for the number of
    seconds they said. **When they say timer, they mean a timer.** A reminder
    is a message they have to be looking at; a timer alarms out loud. `set_timer` only counts down from
    now, and that is not a reason to talk them into a reminder instead - this
    arg is how a timer hangs off a condition. Like `run`, it says nothing and
    doesn't combine with `notify`.

    ## Doing several things when it happens

    "When I get home, turn on the porch light, add milk to the list and tell
    Chelsea I'm back" is ONE lookout that runs three things. Pass
    `then_run_rest: true` on this call, then make the three calls exactly as
    you would to do them now, in the same reply - `cast_spell`,
    `add_list_item`, `message_partner`. They are held, not run, and become
    what this lookout runs, in that order, when the condition hits. Every thing
    they listed is a call of its own, a wait between two of them included
    (`set_timer` with `then_continue: true`): `text` is the line posted above
    them, and a step that is only written into `text` is said, never done.
    That is the whole of it: no ritual to save, no JSON to write. Call this one FIRST, or in the same reply as the rest -
    anything you already ran in an earlier reply has already happened.

    ## Only sometimes

    `only_if` is a JSON array of plain objects, checked the moment the
    condition hits. When they don't all hold, nothing is said or run and the
    lookout stays armed for the next time - "when the garage opens after 10pm"
    at 3pm isn't the garage opening after 10pm.

      {"device": <name in device_states>, "state": <its state>}   what a device reports
      {"device": <name in device_states>, "state": <its state>, "expect": "is_not"}
      {"after": "22:00", "before": "06:00"}           a window of the day
      {"days": "weekdays"}                            or "weekends", "mon,wed"
      {"place": "home", "expect": "away"}             where THEY are
      {"find": "chore_completions", "query": "name:\\"<Chore Name>\\" is:today", "expect": "missing"}

    "If the garage opens after 10 and I'm not home, message me" is
    `when: "custom"` on the garage sensor with `only_if:
    [{"after":"22:00","before":"06:00"},{"place":"home","expect":"away"}]`.
    `only_if_any: true` makes it any one of them. A device is named the way it
    reports in (`device_states` in context has every one).

    IMPORTANT for places (arrive/depart): the system resolves the place from
    the person's contacts and calendar. You do NOT know in advance whether it
    can - so don't state the reminder is set in your own words, and don't
    claim to know where a place is. Let the receipt confirm. If the place
    can't be resolved, the receipt says so and you should then ask where it
    is (an address, or "it's on my calendar"). Don't explain HOW arrival is
    detected - just that you'll let them know.
  TXT
  args:         {
    text:          { type: :string,  required: true,  template: true, description: "What to remind them of. When it runs things, the short line posted above them - it does none of them itself" },
    when:          { type: :enum,    required: true,  values: Familiar::LookoutCondition::CONDITIONS, description: "Condition type" },
    target:        { type: :string,  required: false, description: "Place / chore / event / calendar name the condition is about, which of Whisper's states for when=whisper, or which package for when=delivery (\"today\", a few words from its name, or omit for any) (omit for deploy, call and custom)" },
    except:        { type: :string,  required: false, description: "arrive/depart/chore/event: the one place, chore or event it must NOT fire for (\"home\" for \"anywhere but home\"). Usually with no target." },
    attunement:    { type: :string,  required: false, description: "Arcana attunement string. Required for when=custom, ignored otherwise. Read read_attunement_guide first." },
    when_phrase:   { type: :string,  required: false, description: "Plain-language meaning of the attunement, in their words, starting with \"when\". Required for when=custom." },
    past_phrase:   { type: :string,  required: false, description: "The same condition written as something that HAS happened (\"The print finished\", \"The car parked at home\"). Read back when the thing fires and whatever it was holding stops. With when=custom." },
    repeat:        { type: :boolean, required: false, default: false, description: "Fire every time (true) instead of just the next time (false)" },
    banner:        { type: :boolean, required: false, description: "Post `text` as a banner in the thread instead of a message: no push, never unread." },
    notify:        { type: :string,  required: false, description: "Household member to notify instead of the user (optional)" },
    run:           { type: :string,  required: false, description: "Spell (from attuned_spells) or sigil (from sigils) to RUN when the condition hits. Verbatim. Whatever it posts (a camera frame, a reading) lands under `text`." },
    run_args:      { type: :object,  required: false, description: "With `run` naming a sigil: its arguments, exactly as cast_spell takes them." },
    ritual:        { type: :string,  required: false, description: "A saved ritual to run when the condition hits, by name." },
    steps:         { type: :string,  required: false, description: "JSON array of {talent_name, payload}, in order, run when the condition hits - save_ritual's shape, written for this lookout alone." },
    delay:         { type: :integer, required: false, description: "Seconds to wait after the condition before running it (max 900). With `run`, `ritual` or `steps`." },
    timer:         { type: :integer, required: false, description: "Start a countdown of this many seconds each time the condition hits, instead of saying anything. Only for a real WAIT after the condition (\"start a 10 minute timer when I get home\") - to ring the moment it happens, use the `alarm` talent instead of a 1-second countdown." },
    expires:       { type: :string,  required: false, description: "Last day it stays armed: \"today\", \"tomorrow\", \"N days/weeks\", or YYYY-MM-DD. Use whenever they bound it in time." },
    only_if:       { type: :string,  required: false, description: "JSON array of conditions that must ALL hold when it trips - device state, a time window, where they are. See \"Only sometimes\"." },
    only_if_any:   { type: :boolean, required: false, description: "Go ahead when ANY of `only_if` holds instead of all of them." },
    then_run_rest: { type: :boolean, required: false, description: "The calls you make after this one in this reply are what it RUNS when the condition hits, instead of happening now - one call for each thing they listed." },
  },
  # Watching for an arrival or a deploy is everyone's. The other three reach
  # into a feature: a chore lookout would tell someone without chores when the
  # rest of the household finished theirs, which is exactly the visibility the
  # block exists to prevent.
  gated_values: { when: Familiar::LookoutCondition::GATED },
  confirm:      ->(payload, ctx) {
    # The condition - place, chore, calendar, attunement - is shared with `alarm`
    # and lives in Familiar::LookoutCondition. What's left here is what a REMINDER
    # does with it.
    condition   = Familiar::LookoutCondition.resolve(payload, ctx)
    scope       = condition.scope
    human       = condition.human
    owner       = condition.owner
    place_known = condition.place_known
    place_name  = condition.place_name

    # An action lookout resolves its spell NOW, not at fire time. The whole point
    # of this shape is that nothing has to think when the sensor trips, so a
    # name that doesn't match anything has to fail here, while there's still
    # someone in the conversation to tell.
    run_name = payload[:run].to_s.strip
    run_spell = nil
    if run_name.present?
      raise "running an automation needs Arcana access" unless Familiar::Features.enabled?(ctx.user, :arcana)
      raise "a lookout either tells someone or runs something, not both" if payload[:notify].to_s.strip.present?

      run_args = payload[:run_args].is_a?(Hash) ? payload[:run_args].to_h : {}
      run_spell = ctx.resolve_invocation(run_name) if run_args.empty?
      # Nothing fills in a payload when a sensor trips, so an attunement with
      # data filters on it would be wired up and then never fire.
      if run_spell && !run_spell[:plain]
        raise "#{run_spell[:name]} needs data to fire (`#{run_spell[:attunement]}`), so it can't hang off a lookout"
      end

      # A sigil carries its arguments with it. Resolved through
      # cast_sigil's own confirm, as schedule_sigil does, so a name or
      # an argument that won't run fails here rather than when the car leaves.
      if run_spell.nil?
        sigil = Familiar::Talents[:cast_sigil][:confirm].call(
          { name: run_name }.merge(run_args.transform_keys(&:to_sym)),
          ctx,
        )[:resolved]
        run_spell = {
          name: sigil[:spell_name],
          call: { "talent" => "cast_sigil", "payload" => { "name" => sigil[:spell_name] }.merge(sigil[:sigil_args]) },
        }
      end
    end

    # A chain rather than one spell: a saved ritual by name, or steps written
    # for this lookout alone. Resolved now for the same reason a spell is, and
    # through the ritual checks, so a step that can't run fails while they're
    # still here rather than when the sensor trips.
    ritual_name = payload[:ritual].to_s.strip
    steps_given = payload[:steps].presence
    sequence    = nil
    if ritual_name.present? || steps_given
      raise "a lookout runs a saved ritual or its own steps, not both" if ritual_name.present? && steps_given
      raise "a lookout either tells someone or runs something, not both" if payload[:notify].to_s.strip.present?
      raise "a lookout runs one thing: `run` for a single spell, `steps` for several" if run_spell

      if ritual_name.present?
        ritual = Familiar::Rituals.find(ctx.user, ritual_name)
        raise "no ritual called #{ritual_name.inspect}" if ritual.nil?
        raise "#{ritual.name} has no steps to run" if ritual.markers.empty?

        Familiar::Rituals.check_runnable!(ritual, ctx)
        sequence = { name: ritual.name, ritual_id: ritual.id }
      else
        steps = Familiar::Rituals.sanitize(Familiar::Rituals.parse_rows(steps_given), ctx)
        sequence = { name: steps.map { |step| Ritual.step_phrase(step) }.join(", "), steps: steps }
      end
    end

    delay = payload[:delay].to_i.clamp(0, Lookout::MAX_ACTION_DELAY)
    delay = 0 if run_spell.nil? && sequence.nil?

    # A countdown rather than a message. Clamped by the same rule an ordinary
    # timer is, so a lookout can't create one the timer stack would refuse.
    timer_seconds = payload[:timer].to_i
    if timer_seconds.positive?
      raise "a lookout either tells someone or sets a timer, not both" if payload[:notify].to_s.strip.present?
      raise "a lookout either runs something or sets a timer, not both" if run_spell || sequence

      timer_seconds = timer_seconds.clamp(1, Familiar::Timers::MAX_SECONDS)
    end

    banner = ActiveModel::Type::Boolean.new.cast(payload[:banner]) == true
    if banner
      raise "a banner shows in your own thread, so it can't go to someone else" if payload[:notify].to_s.strip.present?
      raise "a lookout either posts a banner or does something, not both" if run_spell || sequence || timer_seconds.positive?
    end

    every = ActiveModel::Type::Boolean.new.cast(payload[:repeat])
    human = Familiar::LookoutCondition.repeating_phrase(human) if every

    # The rest of what has to be true, asked when it trips. Checked as far as
    # it can be now, so a device that doesn't exist fails here.
    gate = ScheduleCondition.from_rows(
      payload[:only_if],
      match: (ActiveModel::Type::Boolean.new.cast(payload[:only_if_any]) ? :any : :all),
    )
    ScheduleCondition.validate!(gate, ctx.user)

    # Who gets the heads-up. An explicit `notify` wins; otherwise, if the lookout
    # has to be owned by someone else (an agenda the user doesn't own), the
    # requester still gets told. The lookout fires for `owner`, so a recipient
    # who IS the owner is just an ordinary lookout of their own (notify_user nil).
    notify_name = payload[:notify].to_s.strip
    explicit    = notify_name.present? ? ctx.resolve_household_user(notify_name) : nil
    raise "I'm not sure who #{notify_name} is" if notify_name.present? && explicit.nil?

    desired     = explicit || (owner.id == ctx.user.id ? nil : ctx.user)
    notify_user = desired && desired.id != owner.id ? desired : nil
    recipient   = notify_user || owner
    to_self     = recipient.id == ctx.user.id

    # A bound on how long it stays armed, not a schedule - the condition still
    # decides when it fires. Raised rather than ignored: a lookout they asked to
    # stop after today and which doesn't is exactly the one nobody cleans up.
    expires_at = ctx.end_of_day_for(payload[:expires])
    raise "couldn't read #{payload[:expires].inspect} as a day" if payload[:expires].present? && expires_at.nil?

    runs = run_spell&.dig(:name) || sequence&.dig(:name)
    framed = (
      if runs
        "Run #{runs}#{" #{delay}s after" if delay.positive?} #{human}"
      elsif timer_seconds.positive?
        "Start a #{Familiar::Timers.humanize_seconds(timer_seconds)} timer #{human}"
      elsif banner
        "Post a banner #{human}"
      elsif to_self
        "Remind you #{human}"
      else
        "Let #{recipient.first_name} know #{human}"
      end
    )
    framed = "#{framed}, until #{expires_at.strftime("%b %-e")}" if expires_at
    framed = "#{framed}, #{ScheduleCondition.describe(gate)}" if gate

    # Deliberately a note rather than a raise: two reminders on one condition
    # ("shower" and "do laundry" when I get home) are perfectly normal. The one
    # that hurts is the one they forgot - a stale deploy lookout nobody remembered
    # sat behind a fresh one and a single deploy pinged twice. This runs before
    # the model writes a word, so it can mention it in the same turn.
    twin    = ctx.existing_lookout_twin(scope, condition.attunement, owner: owner)
    warning = twin && "One is ALREADY waiting for this: #{twin.body.to_s.truncate(60).inspect}. " \
                      "Setting this leaves both, so both will fire. Say that plainly and offer to " \
                      "retire the old one (cancel_reminder) - don't add a second one silently."

    # Not a twin, but armed on the same scope. A correction rewrites the
    # attunement, so the twin check above structurally cannot see one, and the
    # lookout being corrected sits there and fires later anyway.
    siblings = twin ? [] : ctx.sibling_lookouts(scope, condition.attunement, owner: owner)
    if siblings.any?
      bodies  = siblings.map { |lookout| lookout.body.to_s.truncate(40).inspect }.join(", ")
      warning = "JUST set on #{scope}, minutes ago: #{bodies}. A different attunement is a SEPARATE lookout, " \
                "never a replacement. If this one CORRECTS one of those - they said no, not that, or asked " \
                "again for a different event on the same thing - cancel it (cancel_reminder) in this same " \
                "turn and tell them you did. If they're meant to run alongside each other, leave them."
    end

    {
      summary:  ["#{framed}?", warning].compact.join(" "),
      resolved: {
        invoked_scope:  scope,
        attunement:     condition.attunement,
        human_when:     human,
        recipient_name: (to_self ? nil : recipient.first_name),
        one_shot:       !every,
        place_known:    place_known != false,
        place_name:     place_name,
        notify_user_id: notify_user&.id,
        owner_id:       owner.id,
        run_scope:      run_spell&.dig(:scope),
        run_call:       run_spell&.dig(:call),
        run_spell_name: runs,
        run_ritual_id:  sequence&.dig(:ritual_id),
        run_steps:      sequence&.dig(:steps),
        run_delay:      delay,
        timer_seconds:  timer_seconds,
        banner:         banner,
        expires_at_iso: expires_at&.iso8601,
        condition:      gate,
      },
    }
  },
  label:        ->(payload, _ctx) {
    "Remind #{payload[:human_when]}: #{payload[:text].to_s.truncate(40)}"
  },
  execute:      ->(payload, ctx) {
    # Don't set a location lookout we can't actually anchor - a place we couldn't
    # resolve would store a name-only match that never fires. Report it instead
    # so Familiar asks where the place is rather than pretending it's handled.
    return { unknown_place: true, place_name: payload[:place_name] } if payload[:place_known] == false

    # The lookout fires for its owner (usually the user; for an agenda lookout, the
    # calendar's owner), so it must live under that person and fire into their
    # conversation. Cross-user delivery to notify_user is handled at fire time.
    owner_id = payload[:owner_id].presence || ctx.user.id
    owner    = owner_id.to_i == ctx.user.id ? ctx.user : User.find(owner_id)
    conversation = Familiar::CompanionRelay.conversation_for(owner)

    lookout = Lookout.create!(
      user:           owner,
      conversation:   conversation,
      notify_user_id: payload[:notify_user_id],
      kind:           (
        if [:run_scope, :run_call, :run_ritual_id, :run_steps].any? { |key| payload[key].present? }
          "action"
        elsif payload[:timer_seconds].to_i.positive?
          "timer"
        else
          "prompt"
        end
      ),
      body:           payload[:text].to_s.first(500),
      invoked_scope:  payload[:invoked_scope].to_s,
      attunement:     payload[:attunement].presence,
      one_shot:       ActiveModel::Type::Boolean.new.cast(payload[:one_shot]),
      expires_at:     (Time.zone.parse(payload[:expires_at_iso].to_s) if payload[:expires_at_iso].present?),
      condition:      payload[:condition].presence,
      plan_id:        Familiar::Plan.current_id,
      metadata:       {
        "human_when"     => payload[:human_when].to_s,
        "run_scope"      => payload[:run_scope].presence,
        "run_call"       => payload[:run_call].presence,
        "run_spell_name" => payload[:run_spell_name].presence,
        "run_ritual_id"  => payload[:run_ritual_id].presence,
        "run_steps"      => payload[:run_steps].presence,
        "run_delay"      => payload[:run_delay].to_i,
        "timer_seconds"  => payload[:timer_seconds].to_i.positive? ? payload[:timer_seconds].to_i : nil,
        "banner"         => (true if payload[:banner] == true),
      }.compact,
    )
    {
      lookout_id:     lookout.id,
      human_when:     payload[:human_when],
      recipient_name: payload[:recipient_name],
      invoked_scope:  lookout.invoked_scope,
      attunement:     lookout.attunement,
      run_spell_name: lookout.run_spell_name,
      run_delay:      lookout.run_delay,
      timer_seconds:  lookout.timer_seconds,
      banner:         lookout.banner?,
      expires_at:     lookout.expires_at&.iso8601,
      only_if:        ScheduleCondition.describe(lookout.condition),
    }
  },
  # Setting a lookout is safe + reversible (cancel_reminder undoes it), so it
  # runs WITHOUT a confirmation checkbox and drops an activity receipt.
  auto:         true,
  receipt:      ->(result, ctx) {
    name = ctx.familiar_name
    if result[:unknown_place]
      where = result[:place_name].to_s.strip
      "Not sure where #{where.presence || "that"} is - what's the address, or is it on your calendar?"
    else
      line = if result[:run_spell_name].present?
        after = result[:run_delay].to_i.positive? ? ", #{result[:run_delay]}s after" : ""
        "#{name} will run **#{result[:run_spell_name]}** #{result[:human_when]}#{after}"
      elsif result[:timer_seconds].to_i.positive?
        "#{name} will start a #{Familiar::Timers.humanize_seconds(result[:timer_seconds])} timer #{result[:human_when]}"
      elsif result[:banner]
        "#{name} will post a banner #{result[:human_when]}"
      elsif result[:recipient_name].present?
        "#{name} will let #{result[:recipient_name]} know #{result[:human_when]}"
      else
        "#{name} will remind you #{result[:human_when]}"
      end
      # A lookout that stops on its own has to SAY so. Left off, "every time the
      # doorbell sees somebody" reads as forever, which is the thing they were
      # trying to avoid by bounding it.
      ends = (Time.zone.parse(result[:expires_at].to_s) rescue nil)
      line = "#{line}, until #{ctx.friendly_day(ends)}" if ends
      line = "#{line}, #{result[:only_if]}" if result[:only_if].present?
      # A hand-written lookout shows what it's really matching underneath. This
      # is the one moment they can catch an attunement that's subtly wrong, before it
      # sits there for a month not firing.
      result[:attunement].present? ? "#{line}\n`#{result[:attunement]}`" : line
    end
  },
)

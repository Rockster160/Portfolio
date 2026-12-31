Familiar::Talents.register(
  name:        :set_timer,
  summary:     "Start a countdown (\"5 minute timer\"), or a wait the other calls in this reply " \
               "queue behind (then_continue). A wait does nothing itself.",
  always:      true,
  description: <<~TXT,
    Start a countdown timer that shows in your window and alarms when it's up.
    Use for "set a timer for 5 minutes", "10 minute timer for the pasta", "ping
    me in 90 seconds". Convert the duration to whole SECONDS. Give a short
    `label` when the person names what it's for ("pasta", "tea"); omit it
    otherwise. This is for short countdowns the person actively watches - for a
    recurring nudge, use schedule_reminder.

    A timer UNTIL a clock time - "timer until 5:25", "actually make it 5:20" -
    is `ends_at`, the time itself. Never work out the minutes yourself. When
    it corrects a timer you just set, cancel that one in the same reply.

    A timer that STARTS at a clock time - "at 12:30, start a 2 hour timer",
    "from 12:30 until 2:15" - is `starts_at` with its length (or `ends_at`).
    Nothing counts down until then; a quiet chip shows when it starts.

    When they say ALARM, use `alarm`. It reaches a clock time as well as a
    duration, and what goes off says what it was set for rather than that a
    timer is up. Follow the
    word they used; "timer" is this one.

    It's also how you WAIT, and it is the ONLY way to make something happen
    later than right now without pinning it to a clock time. Set the timer with
    `then_continue: true` and call the delayed steps after it in the SAME reply.
    They don't fire now; they're held and run on their own the moment the timer
    is up.

    Two shapes need it, not one:

    - A chain - "start the printer, wait a minute, then preheat it". The first
      step, then the timer, then the rest.
    - A single thing put off - **"add the milk to my list in 2 minutes", "take
      that off the hearth in a bit"**. There's no step before the wait, and that
      does NOT make it an ordinary countdown: the timer comes first, then the
      one action. Calling the action on its own does it immediately, which is
      the opposite of what they asked for.

    A wait holds a step that hasn't happened yet. The talents that act the
    instant they're called also take their own `run_in_minutes` / `run_at`,
    which is the simpler way to put just one of them off.

    The test is whether they named something to happen AFTER a delay. If they
    did, the timer carries `then_continue: true`. A bare "set a timer for 10" -
    nothing named to follow it - is the ordinary countdown, and that one leaves
    the flag off.

    A wait shows as a chip and counts down like any other, but it does NOT go
    off: when it's up the held steps simply run. So don't tell them it will
    alarm, ring or need dismissing - there's nothing for them to do.

    ONTO A TIMER ALREADY RUNNING: "when the pasta timer's done, add parmesan
    to groceries", "after my timer goes off, turn the stove off". The wait is
    a countdown that already exists, so pass `after_timer` - its label, its id
    from `running_timers`, or "mine" when only one is running - with
    `then_continue: true` and no length, then the steps in the SAME reply. No
    second countdown starts; that timer still rings as it always would, and
    the held steps run the moment it does.

    ROUND AND ROUND: `repeat: true` is for a rhythm rather than one countdown -
    "half an hour at a time", "30 on, 10 off until 6:30", "check the printer
    every 30 minutes until the print finishes", "keep nudging me back to it".
    Add `break_minutes` when they named a break. When a block ends they get a
    button, the break starts counting on its own, and the NEXT block starts when
    they tap - never before. That is deliberate: a cycle that restarts on a
    schedule drifts away from the person inside two rounds. One call sets the
    whole thing up, so don't call this once per block, and don't promise a
    rhythm without `repeat`.

    **A REPEAT THEY HAVE TO ACT ON EACH TIME IS THIS TALENT, not
    `schedule_reminder`.** The test is whether each round asks them to DO
    something before the next one makes sense - go and look at the printer,
    get back to the cupboards, drink a glass of water. Then the next round
    starts when they've done it, which is what the button is for. A reminder
    fires on a clock whether or not they acted, which for that shape means
    fourteen nudges stacking up while they're away from it. Save
    `schedule_reminder` for a nudge that's true whether or not they're there.

    HOW IT ENDS, and it's one of three:
      - they stop tapping - the default, and fine
      - `until_time`, when they named an HOUR ("until 6:30")
      - `stop_when`, when they named a THING HAPPENING ("until the print
        finishes"). Same conditions `remind_when` takes. **Never turn one of
        those into a clock time** - it runs for fifteen minutes or fifteen
        years, whichever the thing takes.

    **The ending is never a reason not to start the rhythm.** If you can't work
    out how to wire the stop, `read_attunement_guide` is one call away and will
    show you what the thing actually reports - and if it still won't go, set
    the repeat and say the stop isn't wired. Asked to "check my printer every
    30 minutes until the print finishes", a companion wrote the stop condition
    down as a feature request and set no timer at all, which leaves someone who
    asked for a rhythm with nothing running.

    Never offer to do the delayed part later; it's the part they already asked
    for, and the wait already holds it for you.

    ON THE KITCHEN TABLET: "start a 10 minute pasta timer on the kitchen",
    "put a timer up in the kitchen for the oven" is `kitchen: true`. It counts
    down and rings on the kitchen screen as well as here. A temperature they
    gave goes in the label ("Pizza 425°").
  TXT
  args:        {
    seconds:         { type: :integer, required: false, description: "Countdown length in whole seconds. Give this OR minutes, not both" },
    minutes:         { type: :integer, required: false, description: "Countdown length in whole minutes, when that's how they said it (\"30 minutes\"). Give this OR seconds, not both" },
    label:           { type: :string,  required: false, description: "Short name for what the timer is for" },
    ends_at:         { type: :iso_time, required: false, description: "The clock time it runs UNTIL (\"timer until 5:25\"), instead of seconds/minutes" },
    starts_at:       { type: :iso_time, required: false, description: "The clock time it STARTS (\"at 12:30, start a 2 hour timer\"), when that isn't now" },
    repeat:          {
      type:        :boolean,
      required:    false,
      description: "True when they want to go round again and again rather than once - \"every 30 " \
                   "minutes\", \"another one after that\", a work/break rhythm. When it's up they " \
                   "get a button to start the next block, and nothing restarts until they tap it",
    },
    break_minutes:   {
      type:        :integer,
      required:    false,
      description: "Minutes of BREAK between blocks, when they named one (\"30 on, 10 off\"). Needs " \
                   "repeat. The break starts counting the moment the block ends",
    },
    until_time:      {
      type:        :string,
      required:    false,
      description: "ISO8601 local time to stop offering another block (\"until 6:30\"). Needs repeat",
    },
    stop_when:       {
      type:        :enum,
      required:    false,
      values:      Familiar::LookoutCondition::CONDITIONS,
      description: "Stop the whole rhythm when this HAPPENS - \"until the print finishes\", \"until " \
                   "I get home\". Needs repeat. Not a time: it runs for fifteen minutes or fifteen " \
                   "years, whichever the thing takes",
    },
    stop_target:     { type: :string, required: false, description: "Place / chore / event / calendar name the stop condition is about. With stop_when." },
    stop_attunement: { type: :string, required: false, description: "Arcana attunement string, for stop_when=custom. Read read_attunement_guide first." },
    stop_phrase:     { type: :string, required: false, description: "Plain-language meaning of the stop attunement. Required for stop_when=custom." },
    hearth:          {
      type:        :string,
      required:    false,
      description: "The hearth screen to show it on, only when they named one, by the hearth's " \
                   "name or its pet's (\"on the Kitchen hearth\", \"on Moss\"). " \
                   "A hearth only shows its own timers; leave it out and it shows in the chat alone",
    },
    groups:          {
      type:        :string,
      required:    false,
      description: "Hearth groups to show it on, comma-separated, only when they named some (\"on the Home " \
                   "hearths\"). Every hearth watching one of them shows it",
    },
    kitchen:         {
      type:        :boolean,
      required:    false,
      description: "True when they want it on the kitchen tablet (\"on the kitchen\", \"in the kitchen\")",
    },
    then_continue:   {
      type:        :boolean,
      required:    false,
      description: "True whenever they named something to happen AFTER this delay, whether " \
                   "or not a step came before it - a chain, or a single action put off " \
                   "(\"play the nap sound in 2 minutes\"). Everything you call after this one " \
                   "is held back and runs when the timer's up. Leave it null only for a bare " \
                   "countdown with nothing named to follow",
    },
    after_timer:     {
      type:        :string,
      required:    false,
      description: "A timer ALREADY running to wait on instead of starting one - its label, its " \
                   "id from running_timers, or \"mine\" when one is running. With then_continue " \
                   "and no length",
    },
  },
  # Level 1 (auto): setting a timer is safe + reversible (swipe it away), so it
  # fires immediately with an activity receipt rather than a confirm checkbox.
  auto:        true,
  # Seconds OR minutes, and a length is the one thing this can't be called
  # without. Raising here drops the proposal, which is better than a one-second
  # countdown standing in for a thirty-minute one.
  confirm:     ->(payload, ctx) {
    if payload[:after_timer].present?
      running = Familiar::Talents::SetTimer.running_timer!(ctx.user, payload[:after_timer])
      next { summary: "Wait for a timer", resolved: { existing_timer_id: running.id } }
    end

    zone = ctx.user.timezone
    ends_at = ctx.resolve_time(payload[:ends_at]) if payload[:ends_at].present?
    raise "couldn't read #{payload[:ends_at].inspect} as a time" if payload[:ends_at].present? && ends_at.nil?
    raise "#{Familiar::Clock.at(ends_at, zone: zone)} has already passed" if ends_at&.past?

    starts_at = ctx.resolve_time(payload[:starts_at]) if payload[:starts_at].present?
    raise "couldn't read #{payload[:starts_at].inspect} as a time" if payload[:starts_at].present? && starts_at.nil?
    raise "#{Familiar::Clock.at(starts_at, zone: zone)} has already passed - start it now instead" if starts_at&.past?
    raise "a timer can only start up to 24 hours ahead - that wants schedule_reminder" if starts_at && starts_at > Familiar::Timers::MAX_SECONDS.seconds.from_now
    raise "a timer that starts later can't repeat yet - start it at that time without repeat" if starts_at && ActiveModel::Type::Boolean.new.cast(payload[:repeat])
    raise "#{Familiar::Clock.at(ends_at, zone: zone)} is before it starts" if starts_at && ends_at && ends_at <= starts_at

    resolved = { ends_at_iso: ends_at&.iso8601, starts_at_iso: starts_at&.iso8601 }.compact
    raise "a timer needs a length - give seconds, minutes or ends_at" if Familiar::Talents::SetTimer.seconds(payload.merge(resolved)).zero?

    hearth = (Familiar::Timers.find_hearth!(ctx.user, payload[:hearth]) if payload[:hearth].present?)
    { summary: "Set a timer", resolved: resolved.merge(hearth_id: hearth&.id).compact }
  },
  label:       ->(payload, ctx) {
    existing = Familiar::Talents::SetTimer.existing(ctx.user, payload)
    next "After #{Familiar::Talents::SetTimer.called(existing)}" if existing

    "Timer · #{Familiar::Timers.humanize_seconds(Familiar::Talents::SetTimer.seconds(payload))}"
  },
  execute:     ->(payload, ctx) {
    # Riding a countdown that already exists: nothing to start, only the id
    # for the wait to hold the rest of the reply on.
    if payload[:existing_timer_id].present?
      existing = Familiar::Talents::SetTimer.existing(ctx.user, payload)
      raise "that timer isn't running any more" if existing.nil?

      next {
        timer_id: existing.id,
        attached: true,
        label:    Familiar::Talents::SetTimer.called(existing),
        waiting:  payload[Familiar::Talents::WAIT_ARG].present?,
      }
    end

    seconds = Familiar::Talents::SetTimer.seconds(payload)
    cycle   = ActiveModel::Type::Boolean.new.cast(payload[:repeat]).present?
    rest    = payload[:break_minutes].to_i * 60
    ends    = Familiar::Talents::SetTimer.until_at(payload, ctx)

    # The condition that ends it, resolved before anything is built but never
    # allowed to take the timer down with it — the countdown they asked for is
    # good whether or not its ending could be wired.
    stop, stop_error = Familiar::Talents::SetTimer.stop_condition(payload, ctx) if cycle

    starts_at = Familiar::Talents::SetTimer.starts_at(payload)
    if starts_at
      held = Familiar::Timers.schedule!(
        user:         ctx.user,
        starts_at:    starts_at,
        seconds:      seconds,
        label:        payload[:label],
        conversation: ctx.conversation,
        place:        Familiar::Talents::SetTimer.place(payload, ctx),
      )
      next {
        timer_id:  held.id,
        seconds:   seconds,
        label:     payload[:label].to_s,
        starts_at: Familiar::Clock.at(starts_at, zone: ctx.user.timezone),
      }
    end

    unless cycle
      kitchen = payload[:kitchen] == true
      plain = Familiar::Timers.create!(
        user:         ctx.user,
        seconds:      seconds,
        label:        payload[:label],
        conversation: ctx.conversation,
        anchor:       :message,
        place:        Familiar::Talents::SetTimer.place(payload, ctx),
        metadata:     (kitchen ? { kitchen: true } : {}),
      )
      KitchenBoard.changed!(ctx.user.chore_household_user_ids) if kitchen
      next { timer_id: plain.id, seconds: seconds, label: payload[:label].to_s, waiting: payload[Familiar::Talents::WAIT_ARG].present? }
    end

    timer = Familiar::TimerCycle.start!(
      user:          ctx.user,
      conversation:  ctx.conversation,
      place:         Familiar::Talents::SetTimer.place(payload, ctx),
      seconds:       seconds,
      label:         payload[:label],
      anchor:        :message,
      break_seconds: rest.positive? ? rest : nil,
      # An EVENT ending is not a clock ending, and the two must never be mixed:
      # a cycle that stops when the print finishes has no hour attached to it
      # at all, or the hour arrives first and stops it early.
      until_at:      (ends unless stop),
    )
    lookout = (Familiar::TimerCycle.stop_on!(timer, ctx.conversation, stop) if stop)
    # A way out of the FIRST block. Every one after it gets the same button on
    # its own chip; without this the opening block is the only one you can't
    # cut short, which is the one people most often want to.
    Familiar::TimerCycle.offer_skip!(timer, ctx.conversation)

    {
      timer_id:    timer.id,
      seconds:     seconds,
      label:       payload[:label].to_s,
      waiting:     payload[Familiar::Talents::WAIT_ARG].present?,
      cycle:       true,
      breaking:    rest.positive? ? rest : nil,
      until_at:    (ends&.strftime("%-l:%M %p")&.strip unless stop),
      stop_human:  (stop&.human if lookout),
      stop_failed: (
        if stop_error.present?
          "THE TIMER IS RUNNING. The stopping rule is NOT: #{stop_error}. Say both - what you " \
            "started, and that it won't stop on its own yet - and offer `request_feature` for the " \
            "ending. Never describe a stopping rule you haven't set."
        end
      ),
    }.compact
  },
  receipt:     ->(result, ctx) {
    next "#{ctx.familiar_name} will do the next step when #{result[:label]} is up ⏲" if result[:attached]

    dur   = Familiar::Timers.humanize_seconds(result[:seconds])
    label = result[:label].to_s.strip
    # A wait isn't a countdown they're watching, it's Familiar holding the rest of
    # the sequence, so the chip says that rather than announcing a timer.
    next "#{ctx.familiar_name} is waiting #{dur} before the next step ⏲" if result[:waiting]
    next "#{ctx.familiar_name} will start a #{dur} timer#{" for #{label}" if label.present?} at #{result[:starts_at]} ⏲" if result[:starts_at]

    if result[:cycle]
      on   = label.present? ? " on #{label}" : ""
      rest = (" then #{Familiar::Timers.humanize_seconds(result[:breaking])} off" if result[:breaking])
      # The ending, in whichever of the three shapes it has. An event ending is
      # said as the event — turning it into a clock time is the thing this is
      # here to stop.
      till = (
        if result[:stop_human].present? then ", #{Familiar::LookoutCondition.until_phrase(result[:stop_human])}"
        elsif result[:until_at].present? then " until #{result[:until_at]}"
        elsif result[:stop_failed].present? then " (won't stop on its own)"
        end
      )
      next "#{ctx.familiar_name} started #{dur}#{on}#{rest}#{till} ⏲"
    end

    "#{ctx.familiar_name} set a #{dur} timer#{" for #{label}" if label.present?} ⏲"
  },
)

module Familiar
  module Talents
    # Shared by three of the procs above, which each see only the raw payload.
    module SetTimer
      module_function

      # One length, whichever way they said it. A clock time (resolved by
      # confirm) is counted down to from when it starts - now, or `starts_at`;
      # otherwise seconds wins if both arrive, because it's the more specific of
      # the two.
      def seconds(payload)
        if payload[:ends_at_iso].present?
          ends_at = ::Time.zone.parse(payload[:ends_at_iso].to_s)
          return [(ends_at - (starts_at(payload) || ::Time.current)).round, 0].max if ends_at
        end
        return payload[:seconds].to_i if payload[:seconds].present?

        payload[:minutes].to_i * 60
      end

      # The countdown already running that a wait rides instead of starting
      # its own, chosen the way cancel_timer chooses: label, id, or the only
      # one there is. A cycle or a rotation ends on a tap rather than a finish,
      # so there is no moment for anything to ride.
      def running_timer!(user, needle)
        wanted = needle.to_s.strip
        # A timer already ringing has had its moment; nothing could ride it.
        live   = Familiar::Timers.live_for(user).to_a.reject(&:fired?)
        raise "no timer is running right now" if live.empty?

        matched = (
          if wanted.match?(/\A\d+\z/)
            live.select { |t| t.id == wanted.to_i }
          else
            live.select { |t| t.name.to_s.downcase.include?(wanted.downcase) }
          end
        )
        matched = live if matched.empty? && live.one?
        raise "no running timer matching #{wanted.inspect}" if matched.empty?

        raise "#{matched.map { |t| called(t) }.to_sentence} are all running - which one?" if matched.length > 1

        timer = matched.first
        if Familiar::TimerCycle.cycle?(timer) || Familiar::RotationTimer.rotation?(timer)
          raise "#{called(timer)} goes round until it's tapped, so it has no end to wait for"
        end

        timer
      end

      def existing(user, payload)
        id = payload[:existing_timer_id].presence
        Familiar::Timers.live_for(user).find_by(id: id) if id
      end

      # How a receipt names a countdown, labelled or not. One that hasn't
      # started yet is named for the timer it becomes, not its "starts" chip.
      def called(timer)
        start = Familiar::Timers.scheduled(timer)
        label = (start ? start["label"] : timer.name).to_s.strip
        label.present? ? "the #{label} timer" : "the timer"
      end

      # When it starts, resolved by confirm. Nil for one that starts now.
      def starts_at(payload)
        return nil if payload[:starts_at_iso].blank?

        at = ::Time.zone.parse(payload[:starts_at_iso].to_s)
        at if at&.future?
      end

      # The hearth it was named for (resolved by confirm) and any groups, else
      # the hearth it was started from.
      def place(payload, ctx)
        Familiar::Timers.placement(ctx.conversation, hearth_id: payload[:hearth_id], groups: payload[:groups])
      end

      # "until 6:30" as a real moment in their zone. Nil - rather than a
      # guessed hour - when it can't be read, so a cycle with an unparseable
      # end just runs until they stop tapping.
      def until_at(payload, ctx)
        raw = payload[:until_time].presence
        return nil if raw.nil?

        ctx.resolve_time(raw.to_s)
      rescue StandardError
        nil
      end

      # [condition, error]. Degrades rather than raising, for the same reason
      # the reminder's does: an ending that can't be wired is a reason to run
      # the rhythm without one and say so, not a reason to abandon the rhythm.
      def stop_condition(payload, ctx)
        return [nil, nil] if payload[:stop_when].to_s.strip.blank?

        gate = { gated_values: { stop_when: Familiar::LookoutCondition::GATED } }
        arg, feature = Familiar::Features.gated_arg(ctx.user, gate, payload)
        raise "watching for that needs #{Familiar::Features.label_for(feature)}" if arg

        [
          Familiar::LookoutCondition.resolve(
            {
              when:        payload[:stop_when],
              target:      payload[:stop_target],
              attunement:  payload[:stop_attunement],
              when_phrase: payload[:stop_phrase],
            },
            ctx,
          ),
          nil,
        ]
      rescue StandardError => e
        [nil, e.message]
      end
    end
  end
end

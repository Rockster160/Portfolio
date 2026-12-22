Familiar::Talents.register(
  name:             :cast_sigil,
  summary:          "Run one of the automations in `sigils` with arguments, right now - " \
                    "lights with a color, the car, the printer, cameras. For later, the same call " \
                    "with run_in_minutes or run_at.",
  # Reached through cast_spell; still runs the steps and calls that name it.
  internal:         true,
  description:      <<~TXT,
    Cast one of their sigils with typed args. Use when the person
    asks for something covered by a sigil in the `sigils`
    section of the live context file - anything from turning on
    lights with a color, starting the car with a destination and
    temp, adjusting a printer setting, etc.

    **The sigil runs before you write your reply, and whatever
    it returns comes straight back to you.** So don't announce what
    you're about to do and don't predict how it went - wait for the
    answer and say what actually came back. Many of these report
    real outcomes, including "that was already the case, so I did
    nothing", and saying otherwise describes something that never
    happened.

    **When their words fit more than one sigil, say which one you ran.**
    Picking between them is a choice you made on their behalf, so the reply
    names the room or device it acted on. A reply that doesn't is
    indistinguishable from the one that goes out when nothing ran at all; the
    name is the difference between a receipt they can check and one they can't.

    These also ANSWER QUESTIONS, not just perform commands. A
    sigil that reads a sensor or device ("is the doggy door
    shut?", "did we leave the laundry gate open?", "what's the
    kennel sensor say?") is the right talent for that question. Set
    `expect_result: true` on those - it marks the call as a lookup,
    so no "✓ Called X" receipt is filed for it. Never guess a
    state, and never tell them you can't check something that has a
    sigil for it.

    **This happens the moment you call it, so it is the wrong talent the second
    they say WHEN.** "Play the nap sound at 11" is one thing to do at 11, not a
    thing to do now that mentions 11. A time in the request is an instruction
    about when to act; it is never part of what to do.

    For later, make this same call with `run_in_minutes` (a delay) or `run_at`
    (a clock time) and it happens on its own then. Something that REPEATS is
    `schedule_sigil` with `repeat`.

    Two hard limits:

    - **Only ever cast a sigil that CHECKS or REPORTS to answer
      a question.** One that opens, closes, sets, turns, or starts
      something CHANGES the world, and reaching for it to satisfy
      your curiosity can physically move a blind or unlock a door.
      If the closest match is a command, it is not an answer - say
      you can't check that one.
    - **Never invent a name.** Call something that is literally on
      the `sigils` list. If nothing there reads the thing
      they asked about, say you don't have that wired - guessing a
      plausible-sounding name just fails silently.

    Read the file first: each sigil entry has `{ id, name,
    signature, description }`. The signature is raw Arcana (e.g.
    `sigil("Temp" TAB Numeric BR "Dest" TAB String)::Boolean`)
    and shows the arg names + types. The description says what the
    sigil actually does - use it to decide WHICH sigil fits
    the request, since names alone are terse and mechanical.
    Match on purpose, not on name similarity.

    The list already contains only sigils the person allowed you
    to cast, and may include ones shared with them by someone else
    (those run under the owner's account, with the owner's devices
    and credentials).

    Pass args in the `args` object, one key per signature arg, using
    LOWERCASE_SNAKE_CASE of the arg name. Order them IN SIGNATURE
    ORDER - some sigils read their args by position, so key order
    matters. Example:

      Signature: sigil("Temp" TAB Numeric BR "Dest" TAB String)
      Call: name=<the sigil's name>, args={"temp": <the number they said>, "dest": <the place they said>}

    If required args are missing or ambiguous ("start the car" with
    no temp), ask the person a short follow-up. Don't guess numeric
    values. If nothing on the sigil list plausibly matches, tell
    them you don't have that wired.
  TXT
  feature:          :arcana,
  args:             {
    name:          { type: :string, required: true, description: "Fuzzy sigil name to cast" },
    # Declared purely so validate_payload keeps it OUT of the passthrough args -
    # it's an instruction to us, never a parameter for the sigil.
    expect_result: {
      type:        :boolean,
      required:    false,
      description: "True when this call is a LOOKUP - the person asked a question and the " \
                   "sigil only reads. False/null for commands",
    },
    # All other k=v marker args pass through as sigil params. Only the two
    # above are declared; passthrough_args keeps the rest through validate_payload.
  },
  passthrough_args: true,
  # Level 1: car starts / navigation / house + light commands are highest-
  # confidence and fire immediately (the person asked for it to happen, not to
  # be asked again).
  level:            1,
  # Acts AND reports, in that order, inside the turn.
  #
  # Every other level-1 talent runs AFTER the reply is written, which is fine when
  # the outcome is a foregone conclusion. These aren't: a sigil can come back
  # "already closed, nothing sent", or refuse, or report a state nobody could
  # predict. The cost of guessing: "Garage's closing" written while the call is
  # still in flight, then a SECOND sigil cast to find out what happened, and
  # that read - taken before the toggle it is reporting on - given as the
  # outcome.
  #
  # Running here means one call answers the request: the return value is in
  # front of the model before it writes a word, and the relay turn is gone.
  answers:          true,
  acts:             true,
  confirm:          ->(payload, ctx) {
    q = payload[:name].to_s.downcase.strip
    scope = ctx.user.accessible_spells.familiar_visible.sigils

    match = scope.detect { |spell| spell.name.downcase == q } ||
            scope.detect { |spell| spell.name.downcase.start_with?(q) } ||
            scope.detect { |spell| spell.name.downcase.include?(q) }

    raise "no sigil matches #{payload[:name].inspect}" if match.nil?

    # HARD CHECK on reading with a writer. Told that sigils answer status
    # questions, the model will reach for the nearest plausible one - it picked
    # `HASS Blinds` with action="position" for "are the blinds open?", which
    # doesn't report anything, it MOVES them. Prompt wording didn't hold, and the
    # failure is physical (a blind opens, a door unlocks), so it's enforced here:
    # a sigil may only answer a question if it describes itself as reporting.
    # Raising drops the proposal, which surfaces as the honest fallback reply
    # rather than a silent side effect.
    if ActiveModel::Type::Boolean.new.cast(payload[:expect_result])
      unless Familiar::Talents::SPELL_READS_RX.match?("#{match.name} #{match.description}")
        raise "#{match.name} changes something rather than reporting - can't answer a question with it. " \
              "If they asked for it to happen, call it again without expect_result"
      end
    end

    # Everything handed to us EXCEPT the two declared args is treated as a
    # sigil argument. String-key + string values - Arcana coerces per the
    # signature. `expect_result` is ours, not the sigil's; leaving it in would
    # pass a stray param to every sigil Familiar casts.
    sigil_args = payload.except(:name, :expect_result).transform_keys(&:to_s)

    summary = (
      if sigil_args.empty?
        "Call **#{match.name}**? (no args)"
      else
        pretty = sigil_args.map { |k, v| "#{k}=#{v.inspect}" }.join(" ")
        "Call **#{match.name}** with `#{pretty}`?"
      end
    )
    { summary: summary, resolved: { spell_id: match.id, spell_name: match.name, sigil_args: sigil_args } }
  },
  label:            ->(payload, _ctx) {
    title = (payload[:spell_name] || payload[:name]).to_s
    args = payload[:sigil_args] || {}
    sub = args.map { |k, v| "#{k}: #{v}" }.join("\n").presence
    { title: title, sub: sub }
  },
  execute:          ->(payload, ctx) {
    spell = Spell.find(payload[:spell_id])
    sigil_args = (payload[:sigil_args] || {}).transform_keys(&:to_s)

    # Named args PLUS an ordered `params` array, mirroring what the Run-args
    # modal posts (arg_binding.js `collectValues`). A sigil reads its
    # args either way - `Keyword.NamedArg("x")` off the top-level key, bare
    # `Keyword.Item()` off `params` by position - and the attunement alone doesn't
    # say which, so both go out.
    #
    # The order comes from the SPELL's signature, not from the keys we were
    # handed. A ritual's steps and a vow's payload both round-trip
    # through jsonb, which sorts object keys by length then bytes, so `lockdown`
    # saved {action, which, position} arrived {which, action, position} and
    # HASS Blinds ran with action="all" — matched no case, moved no blind, and
    # reported the house shut. Arcana::SigilSignature has the rest.
    #
    # A call with no arguments still gets the signature's defaults, the same as
    # pressing Run without filling anything in: left empty, a sigil reading
    # `Keyword.Item()` gets nothing at all rather than the value it declares.
    params = spell.sigil_params(sigil_args)
    input  = params.empty? ? sigil_args : sigil_args.merge("params" => params)

    # auth_id is the ACTING user, which differs from the cast log's user
    # whenever the spell was shared: it runs as its owner, but somebody else may
    # be the one who asked. CastLog#auth_type/:familiar + auth_type_id is the
    # audit trail for that.
    casting = spell.execute(
      input,
      auth:          :familiar,
      auth_id:       ctx.user.id,
      invoked_scope: "familiar",
    )

    # The timestamp is rewritten to local BEFORE the model sees it. Asking it to
    # convert one gets 18:58Z read back as "6:58 PM" - the same digits with the
    # offset discarded, six hours out.
    #
    # Handed over RAW rather than pre-stringified. Whether a return value is
    # something to say is RawOutput's question, and `to_s` had already answered
    # it wrongly for a sigil that reports with a flag.
    raw    = (casting.result if casting.respond_to?(:result))
    answer = Familiar::RawOutput.localize(raw, ctx.user)&.strip.presence
    lookup = ActiveModel::Type::Boolean.new.cast(payload[:expect_result])
    # A command answering `false` is reporting that it didn't do the thing: a
    # car it couldn't read, a refusal, a call that failed. A lookup's `false` is
    # its reading, which RawOutput already leaves to the model.
    #
    # A cast that raised returns nil, the same as a command with nothing to
    # report, so the error Casting caught is the only sign it crashed. That is a
    # failure for a lookup too: there is no reading to give.
    crashed = (casting.ctx[:error] if casting.respond_to?(:ctx)).presence
    failed  = crashed.present? || (raw == false && !lookup)

    # An answering talent never reaches ProposalBuilder, so it files its own trace
    # (see Familiar::ActivityChip). A declared lookup skips it: Familiar is about to
    # speak the state itself, and a "Called X ✓" pill above that is noise. A crash
    # still gets one, since there is no state to speak.
    if ctx.conversation && (!lookup || crashed)
      Familiar::ActivityChip.post!(
        conversation: ctx.conversation,
        user:         ctx.user,
        talent_name:  :cast_sigil,
        body:         failed ? "**#{spell.name}** didn't go through" : "Called **#{spell.name}**",
        ok:           !failed,
        # What went out AND what came back. The prose above the chip is the
        # model's reading of the answer; this is the answer.
        detail:       [
          sigil_args.map { |k, v| "#{k}: #{v}" }.join("\n").presence,
          answer.presence,
          crashed,
        ].compact.join("\n"),
        payload:      sigil_args.merge("spell_name" => spell.name),
      )
    end

    {
      fired:      !failed,
      spell_id:   spell.id,
      spell_name: spell.name,
      answer:     answer,
      how:        (
        if crashed
          "It crashed partway through, so it may have done nothing or only part of it. Tell " \
            "them plainly it failed, never that it's done, and don't ask them to try it to check."
        elsif failed
          "It ran and reported that it did NOT work, so nothing happened. Tell them plainly it " \
            "didn't go through, never that it's done or on its way, and don't guess at why."
        elsif answer.blank?
          "It ran and returned nothing to report, which is normal for a command. Say it's " \
            "done, briefly, and don't invent a result for it."
        else
          "`answer` is what the sigil itself reported and it is the outcome - say THAT, " \
            "not what you expected. Some of these come back saying nothing was done because " \
            "the thing was already that way; when one does, tell them that plainly instead of " \
            "describing an action. It is RAW output, so internal keys like `laundry_gate` " \
            "become \"the laundry gate\" and debug fields get dropped. Any time in it is " \
            "ALREADY their local time - read it as written and never shift it. If it reads " \
            "like an error or says something is unknown, say you couldn't get a reading rather " \
            "than inventing one. Don't mention the sigil or that you ran anything."
        end
      ),
    }.compact
  },
  # Deliberate opt-out, not a missing receipt. `execute` above files its own
  # ActivityChip with the sigil's actual answer on it, which is strictly
  # better than anything this could say — and when a ritual runs this through
  # ProposalBuilder#run_auto, a receipt here would put a second, vaguer chip
  # directly under the first one.
  receipt:          ->(_result, _ctx) {},
)

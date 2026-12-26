# One way to run any spell Familiar may reach, by name.
#
# A SIGIL is cast: its arguments go in, and its return value comes back.
# An attuned spell is INVOKED: its scope is announced with data, and every
# spell attuned to it whose filter the data satisfies runs. That difference is
# the engine's, and the spell's own attunement already says which it is - so
# the model names the spell and this works out the rest, rather than the model
# choosing between two talents and a right name sent to the wrong one matching
# nothing.
#
# The work is still done by `cast_sigil` and `invoke_spell`, which stay
# registered (internal) because rituals, vows and lookouts store their names.
Familiar::Talents.register(
  name:             :cast_spell,
  summary:          "Run one of their automations by name - lights, the car, scenes, fans, their own " \
                    "check-ins - now, or later with run_in_minutes / run_at. A name below that says " \
                    "what they asked is the call, even if it sounds like cancelling a reminder.",
  roster:           ->(user) { Familiar::Talents.sigil_names(user) + Familiar::Talents.attuned_spell_names(user) },
  description:      <<~TXT,
    Cast one of their spells - the automations they've built - by name.
    Everything in the `sigils` and
    `attuned_spells` sections of the live context is reached through this one
    talent - name it and this works out which kind it is.

    Each entry has a `description`. READ IT - names are terse and mechanical
    ("Great Fan", "ESP Button") while the description says what it actually
    does. Match on what the person wants, not on name similarity. `name` must
    be the entry's `name` verbatim, and never invent one: if nothing on either
    list plausibly matches, say you don't have that wired.

    **It runs before you write your reply, and whatever it says comes straight
    back to you.** Don't announce what you're about to do and don't predict how
    it went - wait for the answer and say what actually came back. Many report
    real outcomes, including "that was already the case, so I did nothing".

    **One call is one run.** A call earlier in the thread did what it did then,
    and its receipt is about that run. Asked again - "that one too", "the next
    one as well", "now the 1 am one" - is a new call, even straight after the
    last one ran.

    The spell does its own checking, so don't look first. Finding no timer,
    reminder or schedule for the thing they named is not an answer: a spell
    keeps its own state, and running it is how you find out whether there was
    anything to do.

    ## What to pass

    A `sigils` entry has a `signature` (raw Arcana, e.g.
    `sigil("Temp" TAB Numeric BR "Dest" TAB String)::Boolean`). Its
    arguments go in `args`, one key per signature arg, LOWERCASE_SNAKE_CASE of
    the arg name, IN SIGNATURE ORDER:

      signature: sigil("Temp" TAB Numeric BR "Dest" TAB String)
      call:      name=<the sigil's name>, args={"temp": <the number they said>, "dest": <the place they said>}

    A text arg gets their words exactly as they wrote them, emoji included.

    A `sigil()` takes nothing - leave `args` empty. If a required value is
    missing or ambiguous ("start the car" with no temp), ask a short follow-up.
    Don't guess numbers.

    An `attuned_spells` entry has an `attunement`. When it is a bare word send no
    `data`. When it has colons, everything after the scope
    is a FILTER and `data` has to satisfy it, or nothing runs:

      * `scope:word`       - a bare word is a VALUE the data must contain. Pair
                             it with its natural key, almost always `action`:
                             `event:add` -> data="action:add".
      * `scope:key::Value` - that key must equal Value: data="key:Value".

      attunement: `<scope>:device_name::"<Device Name>"`
      call:       name=<the spell's name>, data="device_name:<Device Name>"

    `data` is space-separated `key:value` pairs, every piece with a colon, or a
    JSON object when a value has spaces or colons in it:
    data='{"<key>":"<value with: a colon>","action":"add"}'. If the attunement
    filters on something you can't work out from what they said, ask.

    A wrong shape is refused before anything runs, and the refusal says what
    the spell takes - fix the call and make it again.

    ## Questions as well as commands

    A spell that reads a sensor or a device ("is the doggy door shut?", "what's
    the kennel sensor say?") is the right talent for that question. Set
    `expect_result: true` on those - it marks the call as a lookup, so no
    receipt is filed for it. Never guess a state, and never say you can't
    check something that has a spell for it.

    **Only a spell that CHECKS or REPORTS may answer a question.** One that
    opens, closes, sets, turns or starts something CHANGES the world, and
    reaching for it to satisfy curiosity can move a blind or unlock a door. If
    the closest match is a command, it isn't an answer - say you can't check
    that one. `expect_result: true` on one is refused.

    **When their words fit more than one spell, say which one you ran.** Picking
    between them is a choice you made for them, so the reply names the room or
    device it acted on.

    ## Not now

    This happens the moment you call it unless you say when. "Play the nap
    sound at 11" is this call with `run_at`, and "turn the TV off in 30" is
    this call with `run_in_minutes: 30` - one call, and it happens on its own
    then. Something that REPEATS is `schedule_sigil` with `repeat`. On a
    condition rather than a clock ("once I leave") it is `remind_when` with
    `run`, and so is every leg of a route after the first: "the DMV, then
    Trader Joe's" is the DMV now and Trader Joe's on leaving the DMV. A raw SCOPE they hand you
    (`some:arcana:attunement`) rather than a spell's name is `vow`.

    The lists only contain spells the person allowed you to run, and may include
    ones shared with them by someone else (those run under the owner's account).
  TXT
  feature:          :arcana,
  args:             {
    name:          { type: :string, required: true, description: "Spell name, verbatim from `sigils` or `attuned_spells`" },
    data:          {
      type:        :string,
      required:    false,
      description: "An attuned spell's data, built from its attunement: key:value pairs or a JSON object. " \
                   "A sigil's arguments go in `args`",
    },
    expect_result: {
      type:        :boolean,
      required:    false,
      description: "True when this call is a LOOKUP - the person asked a question and the spell only reads. " \
                   "False/null for commands",
    },
    # A sigil's own arguments arrive as `args` and pass through.
  },
  passthrough_args: true,
  level:            1,
  # Acts and reports inside the turn, for both kinds: an invoked spell can say
  # something back too, and the reply should be written from what they said.
  answers:          true,
  acts:             true,
  confirm:          ->(payload, ctx) {
    data = payload[:data].to_s.strip.presence
    sigil_args = payload.except(:name, :data, :expect_result)
    prefer = (:sigil if sigil_args.any?) || (:invocation if data)
    spell = ctx.resolve_spell(payload[:name], prefer: prefer)
    raise "no spell matches #{payload[:name].inspect}" if spell.nil?

    row = ctx.user.accessible_spells.familiar_visible.find_by(name: spell[:name])

    # `args` and `data` are both key:value pairs, so one sent in the other's
    # place is read as what it meant. Whether the KEYS fit is checked below.
    if spell[:kind] == :sigil
      if data && sigil_args.empty?
        sigil_args = ::Tokenizing::InvokeData.parse(data, as: ctx.user).to_h.symbolize_keys
      end

      slots = ::Arcana::SigilSignature.slots(row.sigil_args_str)
      named = slots.filter_map { |slot| slot[:key] }
      # The signature's own spelling of a name is the same argument: "Action"
      # off an attunement that reads `"Action" TAB ...` is `action`.
      sigil_args = sigil_args.transform_keys { |key|
        (named.find { |n| n.casecmp?(key.to_s.parameterize(separator: "_")) } || key).to_sym
      }
      stray = sigil_args.keys.map(&:to_s) - named
      if stray.any? && named.length == slots.length
        takes = named.any? ? "takes #{named.map { |key| "`#{key}`" }.join(", ")}" : "takes no arguments"
        raise "Nothing ran: #{spell[:name]} #{takes} (#{row.attunement}), so " \
              "#{stray.map { |key| "`#{key}`" }.join(", ")} would go nowhere."
      end

      called = Familiar::Talents[:cast_sigil][:confirm].call(
        { name: spell[:name], expect_result: payload[:expect_result] }.merge(sigil_args),
        ctx,
      )
      next { summary: called[:summary], resolved: called[:resolved].merge(kind: :sigil) }
    end

    data ||= sigil_args.to_json if sigil_args.any?
    if ActiveModel::Type::Boolean.new.cast(payload[:expect_result]) &&
       !Familiar::Talents::SPELL_READS_RX.match?("#{row.name} #{row.description}")
      raise "#{row.name} changes something rather than reporting - can't answer a question with it"
    end

    fired = Familiar::Talents[:invoke_spell][:confirm].call({ name: spell[:name], data: data }, ctx)
    resolved = fired[:resolved]
    parsed = data ? ::Tokenizing::InvokeData.parse(data, as: ctx.user) : {}
    unless ::Arcana::AttunementMatch.call(row.attunement, resolved[:scope], parsed)
      raise "Nothing ran: #{spell[:name]} is attuned to `#{row.attunement}`, and " \
            "#{data ? "data `#{data}` doesn't" : "no data doesn't"} satisfy it. Build `data` from that attunement."
    end

    lookup = ActiveModel::Type::Boolean.new.cast(payload[:expect_result])
    { summary: fired[:summary], resolved: resolved.merge(kind: :invocation, expect_result: lookup) }
  },
  guard:            ->(_payload, ctx) { Familiar::Commands.check_not_programming!(ctx.said) },
  label:            ->(payload, ctx) {
    talent = payload[:kind].to_s == "invocation" ? :invoke_spell : :cast_sigil
    Familiar::Talents[talent][:label].call(payload, ctx)
  },
  execute:          ->(payload, ctx) {
    since = Time.current
    unless payload[:kind].to_s == "invocation"
      cast = Familiar::Talents[:cast_sigil][:execute].call(payload, ctx)
      cast = Familiar::OpenedSummonses.add(cast, ctx, since: since)
      next Familiar::PostedImages.add(cast, ctx, since: since)
    end

    result = Familiar::Talents[:invoke_spell][:execute].call(payload, ctx)
    answer = result[:answer].to_s.strip.presence
    crashed = result[:error].presence

    # Answering in-turn means nothing files a receipt for it, so this does -
    # the same chip a sigil posts. A lookup skips it: Familiar is about
    # to say the state itself. A crash still gets one, since there is no state to say.
    if ctx.conversation && (!ActiveModel::Type::Boolean.new.cast(payload[:expect_result]) || crashed)
      Familiar::ActivityChip.post!(
        conversation: ctx.conversation,
        user:         ctx.user,
        talent_name:  :cast_spell,
        body:         crashed ? "**#{payload[:spell_name]}** didn't go through" : "Fired **#{payload[:spell_name]}**",
        ok:           crashed.nil?,
        detail:       [payload[:data].presence, answer, crashed].compact.join("\n"),
        payload:      { "spell_name" => payload[:spell_name], "data" => payload[:data] }.compact,
      )
    end

    result = result.merge(
      spell_name: payload[:spell_name],
      how:        (
        if crashed
          "It crashed partway through, so it may have done nothing or only part of it. Tell " \
            "them plainly it failed, never that it's done, and don't ask them to try it to check."
        elsif answer
          "`answer` is what the automation itself said and it is the outcome - say THAT, not what " \
            "you expected. Any time in it is already their local time."
        else
          "It was invoked. An invoked spell usually says nothing back, so say it's done, briefly, " \
            "and don't invent a result for it."
        end
      ),
    )
    result = Familiar::OpenedSummonses.add(result, ctx, since: since)
    Familiar::PostedImages.add(result, ctx, since: since)
  },
  # Both kinds post their own chip from `execute`.
  receipt:          ->(_result, _ctx) {},
)

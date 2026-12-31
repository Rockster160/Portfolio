module Familiar
  module Oracle
    # One Familiar turn, start to finish, entirely inside Rails.
    #
    # Replaces the old Rails -> Mac -> `claude -p` -> Rails round trip. The Mac
    # is still the host for the chat shell's claude and terminal modes; Familiar no longer
    # touches it, which is why Familiar now works while the Mac is asleep.
    #
    # Responsibilities, in order:
    #   1. Mint the streaming reply bubble.
    #   2. Stream from the model, pushing throttled body updates.
    #   3. Fire side-effect tool calls the instant they arrive.
    #   4. Round-trip read talents (get_context) and continue the same reply.
    #   5. Hand proposal tool calls to Familiar::ProposalBuilder.
    #   6. Finalize the bubble and settle the pet's expression.
    #
    # The `client:` seam is what keeps this testable: specs inject a fake client
    # that yields recorded events, so none of the above needs the network.
    class Turn
      # The deepest legitimate chain is a summons: list what's pending, open the
      # one they meant, submit it, then speak. That's four rounds - and the model
      # reliably spends one more on something incidental (a stray note, a repeat
      # of the call it just made). Hitting the cap mid-chain means it never speaks
      # at all and the person gets a filler line above their checklist, so the
      # spare round is only ever spent on turns that would have ended silent. The
      # wall-clock deadline still bounds a model that's genuinely spinning.
      MAX_ROUNDS = 6

      # How many rounds that each put something new on the card go uncounted
      # against MAX_ROUNDS: a list read out in one message, filed one item per
      # round. Past it, the turn stops and says what it didn't get to.
      MAX_STEADY_ROUNDS = 30

      # Wall-clock budget for the WHOLE turn, shared across rounds so a
      # round-trip can't multiply it. A normal turn is 1-3s; this only bites on
      # a pathological stream. It has to stay under TurnDispatcher's lock wait,
      # or a slow turn would still block the next message on the same
      # conversation for longer than it took to give up.
      TURN_BUDGET_SECONDS = 90

      # What we hand back as a talent's output. The model has to know whether the
      # thing it called has HAPPENED or is merely waiting on a tap, because the
      # tense it writes in depends on it (see the three-kinds-of-action section of
      # the prompt). Levels come straight from the registry, so this can't drift
      # from how ProposalBuilder actually treats them.
      #
      # Level 1 and 2 do run for real, moments later in build_proposals — the same
      # ordering marker-era Familiar had, where prose was written before Rails
      # executed anything.
      # Every ack ends the same way on purpose. Once a call is answered the
      # model's only remaining job is to speak: re-issuing it produced TWO
      # complete_chore rows for one set of shelves, and level-2 rows execute on
      # arrival, so a repeat is silent double credit rather than a visible
      # duplicate.
      AGAIN = "This is recorded for this turn - do NOT call it again. Write your reply now.".freeze

      # What a standing reminder's turn is never offered. It rings again on its
      # own and does only what it says, so saving what was said earlier in the
      # thread, or setting anything up, is never its job. The seed already says
      # so, and the history can still pull a turn into it; a talent that isn't
      # offered can only be mentioned. A one-off reminder may be "start a timer
      # at 5", so it keeps them.
      REMINDER_HOLDS_BACK = %i[
        stash_idea
        remember
        schedule_reminder
        remind_when
        set_timer
        add_agenda_item
      ].freeze

      QUEUED_ACK = {
        status: "queued",
        note:   "Lined up BEHIND the checkbox above, because you asked for it after something that " \
                "hasn't happened yet. It has NOT run and will not until they tap. Say it's set to " \
                "follow once they confirm - never that it's done or that anyone's been told. #{AGAIN}",
      }.freeze

      # `gate:` — the turn already produced something the person has to deal with
      # (`:rows`, a checkbox; `:forms`, an editable form) and this call came AFTER
      # it, so ProposalBuilder holds it back until that one resolves (see
      # build_steps). Without it a reply announces a change that is still sitting
      # unresolved behind a checkbox, and any message it sends goes out
      # describing something that has not happened yet.
      FORM_ACK = {
        status: "form_posted",
        note:   "A filled-in FORM is now in the thread. They can edit any value and send it. " \
                "Nothing has been submitted yet - do not say it's answered, logged, or done. " \
                "Tell them it's ready, and flag any value you were unsure of so they know what to " \
                "check. #{AGAIN}",
      }.freeze

      # The call names something the checkbox above will make, so it can only
      # be looked up once that has been tapped. `resolve_after_tap` is read off
      # by talent_output and never reaches the model.
      RESOLVE_AFTER_TAP_ACK = {
        status:            "queued",
        resolve_after_tap: true,
        note:              "Lined up BEHIND the checkbox above: what it names isn't there " \
                           "until they tap, so it runs on whatever that makes, once they do. It " \
                           "has NOT run. Say it follows once they confirm - never that it's done. " \
                           "#{AGAIN}",
      }.freeze

      CHAINED_ACK = {
        status: "queued",
        note:   "Lined up BEHIND the step you asked for first. It is NOT in front of them yet - it " \
                "appears once they finish that one. Say it's next in line, never that it's ready, " \
                "waiting, or done. #{AGAIN}",
      }.freeze

      # A wait gates on the clock rather than on the person, so nothing behind it
      # needs a tap - it simply happens later. Gating one on the person instead
      # turns the steps behind the wait into an offer, so the part they actually
      # asked for is left needing a tap it should never have needed.
      WAITING_ACK = {
        status: "queued",
        note:   "Lined up BEHIND the wait you just set. It has NOT run, and nothing here needs " \
                "them - it happens on its own the moment that timer is up. Say what you'll do, " \
                "naming it, and when. Never say it's done, never say it's in progress, " \
                "and never offer it back to them as something you COULD do - it's already set to " \
                "happen. #{AGAIN}",
      }.freeze

      # A ritual run is a whole sequence behind one name, so its own level says
      # nothing useful about what happened. What matters is where the sequence
      # STOPPED: everything up to the first gate has already run, and the gate
      # decides whether the rest is coming on its own or waiting on a tap.
      RITUAL_WAITING_ACK = {
        status: "waiting",
        note:   "The ritual is running. Everything up to its wait has happened; the rest goes on " \
                "its own the moment that timer is up, and needs nothing from them. Say what ran, " \
                "naming it, and what the wait will release and when. " \
                "Never offer the remaining steps back as something you COULD do. #{AGAIN}",
      }.freeze

      RITUAL_PENDING_ACK = {
        status: "proposed",
        note:   "The ritual is running, and it reached a step that needs them - a row is waiting " \
                "for a tap. Say what ran and that the rest is sitting there for them. #{AGAIN}",
      }.freeze

      RITUAL_DONE_ACK = {
        status: "done",
        note:   "The whole ritual ran, every step. Speak about it as done. #{AGAIN}",
      }.freeze

      # A rough mirror of ProposalBuilder#build_steps — accurate for the shapes
      # that actually occur (a form after a checklist, a checklist after a form,
      # a level-1 after either), and deliberately not a full re-implementation.
      # Where it's imprecise it under-claims: a second checklist reports as
      # "waiting for a tap", which is true, just of a later message.
      def self.ack_for(talent, gate: nil, opens: nil)
        return WAITING_ACK if gate == :timer
        return ritual_ack(opens) if Familiar::Rituals.runner?(talent)
        return QUEUED_ACK if gate && talent[:level] == 1
        return gate == :rows ? CHAINED_ACK : FORM_ACK if Familiar::Talents.form?(talent)
        return CHAINED_ACK if gate == :forms && talent[:level] == 3

        case talent[:level]
        when 1
          { status: "done", note: "Went through when you called it. Speak about it as done. #{AGAIN}" }
        when 2
          {
            status: "done_dispellable",
            note:   "Went through when you called it and shows as a pre-checked row the person " \
                    "can uncheck to dispel. Speak about it as done. #{AGAIN}",
          }
        else
          {
            status: "proposed",
            note:   "A checkbox row is now waiting for the person to tap. It has NOT happened yet - " \
                    "do not say it's done, logged, or added. #{AGAIN}",
          }
        end
      end

      def self.ritual_ack(opens)
        case opens
        when :timer         then RITUAL_WAITING_ACK
        when :rows, :forms  then RITUAL_PENDING_ACK
        else                     RITUAL_DONE_ACK
        end
      end

      # Run the talent far enough to know whether it CAN happen, and hand that back
      # as the tool output.
      #
      # A talent's `confirm` is its resolver: it turns "shelves" into a real chore
      # or raises. ProposalBuilder used to be the first thing to call it, long
      # after the model had written its reply, so a name that matched nothing got
      # dropped in silence underneath prose already claiming credit. Resolving
      # here means the model is TOLD before it speaks.
      #
      # Nothing is executed and nothing is persisted. Every confirm in the
      # registry is a pure lookup, so ProposalBuilder re-running it later costs
      # a repeated query and nothing else.
      # The kind of unbacked assertion a body makes, or nil. Shared by the
      # corrective round, the retraction, and the eval harness, so none of them
      # can disagree about what counts as a claim. Defined here rather than
      # inline because the regexes live below `private` and the predicate is a
      # pure function of the text.
      # The em dash rule is written down four times - in the persona, twice in
      # byte.md, and once per other tone profile - and em dashes still come
      # out. Four statements of a rule is the point at which a fifth stops
      # being the fix: this is a shape, not a judgement, so it's normalized on
      # the way out instead of asked for.
      #
      # An em dash between words becomes " - " (what every profile asks for);
      # one already sitting in spaces just loses the character, so " — " can't
      # turn into "  -  ".
      #
      # Public because the eval harness applies it too — it doesn't go through
      # display_body, and a harness that flags what production quietly fixes
      # reports a problem nobody has.
      def self.normalize_dashes(body)
        body.to_s.gsub(/\s*[—–]\s*/, " - ")
      end

      # An offer to write something down, with nothing written down.
      #
      # `request_feature` exists so that "I can't do that one" is never the
      # whole answer, and its own description says calling it IS the offer. It
      # still came back as prose across three eval runs - "I can't place the
      # order from here, but I can jot down what kind you're craving" - with no
      # call under it, which leaves the person to ask a second time for a thing
      # they already asked for.
      #
      # Only the OFFER shape, never a plain refusal: "I can't find a car wash
      # logged yesterday" promises nothing and needs no round.
      OFFER_TO_NOTE_RX = /
        \b(?: i\s+can | i\s+could | want\s+me\s+to | shall\s+i | happy\s+to |
              if\s+you\s+(?:want|like),?\s+i\s+(?:can|could) )\b
        [^.!?\n]{0,70}
        (?:
          \b(?:put|pop|add|stick|get)\b [^.!?\n]{0,40} \b(?:list|wish\s*list|queue)\b
          |
          \b(?:jot|write|note|scribble)\b [^.!?\n]{0,20} \bdown\b
          |
          \b(?:note|write)\s+(?:it|that|this)\b
        )
      /xi

      def self.unfiled_offer?(body)
        body.to_s.match?(OFFER_TO_NOTE_RX)
      end

      # THE backstop, and the reason the list above stopped growing.
      #
      # Every alternative in COMPLETION_CLAIM_RX is a PHRASING, and there is
      # always one more phrasing. "I marked `Make Meal` off" walked past it
      # because the record was named instead of pronouned. "Posted a live
      # doorbell frame" walked past it because the verb was a delivery verb.
      # "I added those three to **Before Bed**" walked past
      # `added (it|that|them) to` because THREE ITEMS ARE NOT "IT". Each one got
      # its own alternative afterwards, and the next phrasing was always already
      # on its way.
      #
      # What makes the list necessary at all is that it runs on every reply,
      # including turns where plenty ran and only the claimed part didn't - and
      # there, a broad rule would retract honest replies constantly.
      #
      # This one is not for those turns. It is only ever consulted once the
      # machinery has already established that **NOTHING EXECUTED, NOTHING IS
      # PENDING, AND NOTHING WAS PROPOSED** - a turn on which Familiar did not
      # touch the world at all. On that turn there is no true sentence in the
      # first person past tense about having done something, so this doesn't
      # have to guess which words the model chose. It only has to notice that
      # the reply is written in the voice of having acted.
      #
      # Which is why it's a verb list rather than a shape list: the shapes are
      # unbounded, the verbs are not.
      SILENT_TURN_CLAIM_RX = /
        (?:
          \bi(?:(?:'|\u2019)ve)?\s+
            (?:just\s+|already\s+|now\s+|gone\s+ahead\s+and\s+)?
            (?:added|set|made|created|put|logged|saved|scheduled|started|sent|
               moved|removed|deleted|cancell?ed|canceled|updated|changed|fixed|
               marked|filed|stashed|booked|queued|renamed|swapped|turned|
               switched|dropped|popped|slotted|stuck|noted|skipped)
          # The same claim with the "I" left off, opening the sentence:
          # "Skipped that one too", "Logged it". Only verbs whose past tense
          # can't be read as an instruction - "Set it for 5?" is a suggestion,
          # so set, put and made stay out of this half. And only with what it
          # acted on straight after, so "Skipped naps make for a cranky
          # evening" stays a sentence about the world.
          | \A(?:\*[^*\n]+\*\s*)?(?:just\s+|already\s+)?
            (?:added|created|logged|saved|scheduled|started|moved|removed|
               deleted|cancell?ed|canceled|updated|changed|fixed|marked|filed|
               stashed|booked|queued|renamed|swapped|switched|dropped|noted|
               skipped)
            (?=\s+(?:it|that|this|them|those|these|the|your|her|his|their|both|all|
                     \w+(?:'|\u2019)s)\b)
        )
          # Not a verb of INTENDING, of LOOKING, or of having a thought. "I
          # started to look", "I made sure", "I set out to" and "I've changed my
          # mind" are all silent-turn-legal sentences, and the last of those is
          # in the turn spec precisely because a bare verb match eats it.
          \b(?!\s+(?:to|sure|out|my\s+mind)\b)
      /xi

      # The passive half, which is the same claim with Familiar taken out of it.
      # "They're added", "that's on the list", "those are set" - all of them
      # report a record that does not exist, in a voice that never says "I".
      #
      # Kept apart from the first-person half because it is ALSO the shape of a
      # true answer to a question about how things stand, and on that turn
      # nothing running is correct. Retracting the answer to "is that on the
      # pile?" as though it were a claim forces the question to be asked twice.
      # "I added it" is never an answer on a turn that added nothing; "it's on
      # your pile" frequently is.
      SILENT_TURN_STATE_RX = /
        \b(?:they|those|these|it|that|both|all\s+\w+)
          (?:(?:'|\u2019)re|(?:'|\u2019)s|\s+are|\s+is)\s+
          (?:(?:now|all)\s+)?
          (?:added|set|logged|saved|scheduled|done|in\s+there|
             on\s+(?:the|your)\s+\w+)\b
        # The same claim with the record NAMED instead of pronouned. Familiar is
        # told everywhere else to name the thing rather than gesture at it, so
        # the reply that follows the house style is the one shape the subjects
        # above cannot see.
        #
        # Matched on the DELIMITERS rather than a word budget, the way
        # COMPLETION_CLAIM_RX does it for the same reason: a bare gap of a few
        # words also swallows "dinner is done" and "the laundry is done", which
        # are honest sentences about the world rather than about a record.
        # Backticks and bold are how a record name is written here, and they
        # cannot appear by accident.
        | (?:\*\*|`)[^*`\n]{1,60}(?:\*\*|`)
            (?:(?:'|\u2019)s|\s+(?:is|are))\s+
            (?:(?:now|all)\s+)?
            (?:added|set|logged|saved|scheduled|done|in\s+there)\b
        # A MODE reported with a DURATION on it. "Whisper quiet is on for 2
        # hours" came back off a turn that called nothing, and he caught it
        # himself eight minutes later - the window he asked for at 11:45 began
        # when he complained. Here the subject is named rather than delimited,
        # so the predicate carries the whole weight: "on for <number>" is a
        # window somebody had to open, and on a turn that touched nothing and
        # answered no question about state it has no true reading.
        #
        # Deliberately NOT added to COMPLETION_CLAIM_RX's `is on low|high|now`
        # arm, which is where it first looks like it belongs. That arm is asked
        # with no `@acted` gate, so the same sentence after a SUCCESSFUL call
        # would spend a corrective round rewriting a reply that was right.
        #
        # A window can end at a clock time as well as last a duration: "quiet
        # mode can stay on until 2:15 PM" off a turn that called nothing is the
        # same claim, hedged with "can stay".
        | \b\w+(?:\s+\w+){0,2}
            (?:(?:'|\u2019)s|\s+(?:is|are)|\s+(?:can|will)\s+stay|\s+stays)\s+
            (?:on|off)\s+(?:for|until|till|til)\s+\d
        # A lookout or a message reported as having GONE. Lookouts fire on their
        # own signal, never inside a turn, so on a turn that touched nothing
        # and was asked nothing, "the depart watch fired" or "Chelsea got the
        # message" is the person's word being repeated back as the system's.
        | \b(?:watch|lookout|reminder|check|trigger|message|text|note|heads[\s-]up)\s+
            (?:\w+\s+){0,2}
            (?:fired|went\s+off|tripped|went\s+out|went\s+through|(?:was|got)\s+sent)\b
        | \bgot\s+(?:the|your|my)\s+(?:message|text|note|heads[\s-]up)\b
      /xi

      # A reply on a turn that touched nothing, written as though it had.
      #
      # Deliberately NOT part of `unbacked_claim`: that one is asked on every
      # turn and has to survive the ones where something really did run. This is
      # only asked behind the "nothing executed" gate, and its whole value is
      # being broad enough that a new phrasing doesn't need a new release.
      #
      # `asked:` is whether the person asked how things stand - see
      # SILENT_TURN_STATE_RX for why that stands the passive half down.
      def self.silent_turn_claim?(body, asked: false)
        return false if body.blank?
        # An honest refusal survives, but only in the sentence it is made in.
        # "I can't add the chore from here. I've filed that gap." is a refusal
        # followed by a filing nobody made, and excusing the whole body for the
        # first half let the second one out on a turn that wrote nothing.
        return true if body.split(/(?<=[.!?])\s+|\n+/).any? { |sentence|
          sentence.match?(SILENT_TURN_CLAIM_RX) && !sentence.match?(DENIAL_RX)
        }
        # The passive half keeps the whole body's refusal: "I can't move it,
        # it's set for Friday" is an honest answer in either order.
        return false if body.match?(DENIAL_RX)

        !asked && body.match?(SILENT_TURN_STATE_RX)
      end

      # A question about how things stand, as opposed to an order phrased as
      # one. "Can you add milk?" is a command with a question mark on it and
      # gets no carve-out; "is that on the Stash pile?" is asking.
      def self.state_question?(said)
        said = said.to_s
        said.match?(QUESTION_RX) && !said.match?(COMMAND_REQUEST_RX)
      end

      def self.unbacked_claim(body)
        return nil if body.blank?
        return :call if body.match?(TRIED_CLAIM_RX)
        return :claim if body.match?(COMPLETION_CLAIM_RX)
        return :promise if body.match?(ACTION_PROMISE_RX) && !body.match?(SOLICITS_INFO_RX)

        nil
      end

      def self.resolve_talent(talent, call, user:, conversation:, gate: nil)
        resolve_call(talent, call, user: user, conversation: conversation, gate: gate).first
      end

      # Which kind of gate this call opens, or nil when it isn't one. A wait
      # depends on the ARGUMENTS rather than the talent: the same set_timer is an
      # ordinary countdown without `then_continue`.
      #
      # A ritual run stands in for the steps it names, so its gate is the first
      # gate among THOSE — a ritual with a wait in it holds the rest of the
      # turn back exactly as the same calls made by hand would.
      def self.gate_kind_for(talent, payload={}, user: nil)
        steps = (Familiar::Rituals.expand(user, talent, payload) if user)
        return steps.filter_map { |m| gate_kind_for(Familiar::Talents[m[:talent_name]], m[:payload]) }.first if steps

        return :timer if Familiar::Talents.waits?(talent, payload)
        return :forms if Familiar::Talents.form?(talent)

        :rows if talent[:level] == 3
      end

      # Returns [output_for_the_model, identity_signature, gate_kind]. The
      # signature is what the call RESOLVED to with the volatile bits dropped, so
      # the same chore asked for twice in one turn is recognisable as a repeat
      # even when the model varies the wording or the timestamp between attempts.
      #
      # `behind_tap` is set when an earlier call in the turn is still waiting on
      # a tap. A thing that tap would make doesn't exist yet, so a call that
      # names one can't be looked up now: it is lined up behind the tap and
      # looked up when it is released (see ProposalBuilder#rehydrate_calls).
      #
      # The fourth element is the payload the call resolved to, for a call
      # Turn runs on the spot (see #run_now!).
      def self.resolve_call(
        talent,
        call,
        user:,
        conversation:,
        gate: nil,
        said: nil,
        behind_tap: false,
        turn_began: nil,
        called: Set.new)
        # The schema was never offered, so getting here means the model invented
        # the name. Reads as "doesn't exist" rather than "you're not allowed",
        # because for this person it doesn't.
        unless Familiar::Features.allows_talent?(user, talent)
          return [resolve_failure("#{talent[:name]} isn't something this person has set up"), nil, nil]
        end
        if Familiar::Talents.hearth?(talent) && !conversation&.hearth?
          return [resolve_failure("#{talent[:name]} only works from a hearth's own chat"), nil, nil]
        end

        args = Familiar::Talents.normalize_function_arguments(talent, call[:arguments])
        payload, errors = Familiar::Talents.validate_payload(talent, args, zone: Familiar::Day.zone(user))
        return [resolve_failure(errors.join("; ")), nil, nil] if errors.any?

        # A core talent reaching into a feature this person doesn't have, via an
        # option that was trimmed out of the schema (remind_when's chore
        # condition). Same treatment as a talent that doesn't exist for them.
        if (gated = Familiar::Features.gated_arg(user, talent, payload))
          return [resolve_failure("#{talent[:name]} can't watch for `#{gated.first}: #{payload[gated.first]}` - that isn't part of this person's setup"), nil, nil]
        end

        ctx = Familiar::TalentContext.new(
          user,
          conversation: conversation,
          said:         said,
          turn_began:   turn_began,
          called:       called,
        )
        opens = gate_kind_for(talent, payload, user: user)
        # A form talent's confirm is its PRE-SUBMIT gate and runs when they send,
        # so running it here would reject a form for being incomplete — which is
        # the entire point of showing them one. Its `fields` proc is the resolver
        # instead: it raises the same way when the thing being edited is gone.
        if Familiar::Talents.form?(talent)
          fields = Familiar::FormFields.normalize(talent[:form][:fields].call(payload, ctx))
          raise "nothing to fill in for that one" if fields.empty?

          signature = [talent[:name], payload.except(*VOLATILE_ARGS).sort_by { |k, _| k.to_s }]
          return [ack_for(talent, gate: gate, opens: opens), signature, opens]
        end

        confirm = confirm_or_wait(talent, payload, ctx, behind_tap: behind_tap)
        return [RESOLVE_AFTER_TAP_ACK, nil, opens] if confirm == :after_tap

        resolved = payload.merge(confirm[:resolved] || {})
        # The one place a talent gets to refuse a call for a reason that isn't
        # "that doesn't exist" - and the only place it should, because this is
        # the model ASKING. The rescue below turns the raise into something it
        # reads and answers from.
        talent[:guard]&.call(resolved, ctx)
        signature = [talent[:name], resolved.except(*VOLATILE_ARGS).sort_by { |k, _| k.to_s }]

        # An answering talent runs HERE, and what comes back IS the output. It
        # opens no gate: nothing is waiting on the person, and nothing follows
        # it in the checklist because it never becomes one (see Turn#proposal?).
        return [answer_output(talent, resolved, ctx), signature, nil] if Familiar::Talents.answers?(talent)

        ack = ack_for(talent, gate: gate, opens: opens)
        [
          ack.merge(resolved: resolved_line(confirm[:summary], ack)).compact,
          signature,
          opens,
          resolved,
        ]
      # A resolve that found several records and no way to choose. The
      # candidates go up as buttons and a tap runs the original call, so the
      # question is answered without the person typing a name back and without
      # a second model turn to read it. Falls through to the plain sentence
      # when there is nowhere to put buttons - a ritual, an eval sweep.
      rescue Familiar::Ambiguous => e
        asked = Familiar::Disambiguation.ask!(
          user: user, conversation: conversation, talent: talent, payload: payload, error: e,
        )
        failure = resolve_failure(asked ? Familiar::Disambiguation::ASKED_NOTE : e.message)
        # Read and removed by talent_output before the hash goes to the model:
        # it's for `start_over?`, which must not re-run a turn whose question is
        # already sitting in front of them.
        failure[:asked_choice] = true if asked
        [failure, nil, nil]
      rescue StandardError => e
        [resolve_failure(e.message), nil, nil]
      end

      # A confirm summary is written as the question its checkbox row asks. Once
      # the call has gone through, the same words still asking read as something
      # waiting on the person.
      def self.resolved_line(summary, ack)
        line = summary.to_s.strip.presence
        return line unless line && ack[:status].to_s.start_with?("done")

        line.delete_suffix("?")
      end

      # The talent's own lookup, or `:after_tap` when it found nothing but the
      # thing it names may be what an earlier checkbox makes.
      def self.confirm_or_wait(talent, payload, ctx, behind_tap:)
        talent[:confirm].call(payload, ctx)
      rescue StandardError
        raise unless behind_tap && !Familiar::Talents.answers?(talent)

        :after_tap
      end

      # The `note` is the whole safeguard: an ordinary level-1 ack tells the
      # model its call is "done", and a model told a LOOKUP is done with nothing
      # to show for it writes the answer it expected to get.
      #
      # It deliberately does NOT forbid calling again. A print handed a name the
      # printer rejects has to be retried with the corrected one, and that is a
      # different call. What's pointless is repeating it UNCHANGED, which the
      # signature guard already catches on its own (see DUPLICATE_ACK).
      ANSWER_NOTE = "This ran, and what's above is what came back. Speak from what is " \
                    "actually there - if it came back empty, or refused, that IS the " \
                    "outcome, so say so rather than describing what you expected. Asking " \
                    "again with the same arguments will only return the same thing.".freeze

      # `status` and `note` are applied AFTER the talent's own data, not before.
      # They're the frame around the answer rather than part of it, and a talent
      # returning a key of its own by either name would otherwise silently
      # overwrite the flag the model reads to know the lookup even succeeded.
      # read_idea did exactly that on its first outing: it reported the idea's
      # own status, so a perfectly good lookup came back as `status: "active"`,
      # which reads as a plausible value rather than as a broken one.
      def self.answer_output(talent, payload, ctx)
        outcome = Familiar::Talents.dispatch(talent, payload, ctx)
        return resolve_failure(outcome[:error]) unless outcome[:ok]
        return resolve_failure("#{talent[:name]} returned nothing readable") unless outcome[:data].is_a?(Hash)

        Familiar::Disambiguation.settle!(
          conversation: ctx.conversation,
          talent:       talent[:name],
          payload:      payload,
          since:        ctx.turn_began,
        )
        # A revert descriptor is for Dispel, which dispatch has already handed it
        # to, and holds a whole row the model has no use for.
        outcome[:data].except(:revert, :reverts).merge(status: :answered, note: ANSWER_NOTE)
      end

      # Args that describe HOW MUCH or WHEN rather than WHAT. Two calls differing
      # only in these are the model restating itself, not two real actions:
      # "just got back from a walk" produced complete_chore with `at: "now"` and
      # then again with `at: null`, and because complete_chore is level 2 both
      # would have executed - silent double credit for one walk.
      #
      # `note` is deliberately NOT here: it's part of WHAT was recorded, not how
      # much or when. "Log 2 water as Hint Raspberry, then 3 without a note" is
      # two genuinely different completions, and dropping note from the signature
      # collapsed the second into a duplicate of the first - three waters that
      # never happened while the reply claimed they did. Re-noting the
      # SAME completion goes through edit_chore_completion, so a differing note
      # here always means a distinct action.
      VOLATILE_ARGS = %i[count at completed_at reply].freeze

      DUPLICATE_ACK = {
        status: "duplicate",
        note:   "You ALREADY called this in this turn and it is recorded once. This repeat was " \
                "ignored. Do not call it again - write your reply now.",
      }.freeze

      # The model has to be able to tell this apart from success, and has to know
      # that saying it happened anyway is the one unacceptable move.
      #
      # The second half is about RECOVERY, and it exists because the recovery
      # reached for was destructive: a repeat shape schedule_reminder could not
      # parse came back apologising over a cancel_reminder row for the very
      # reminder it had been trying to change, and tapping through would have
      # deleted a standing one. A failed call changed nothing, so the record is
      # still exactly right and there is nothing to clean up.
      def self.resolve_failure(reason)
        {
          status: "failed",
          error:  reason.to_s.truncate(200),
          note:   "This did NOT happen and there is no checkbox for it. Do not say you did it, " \
                  "logged it, or counted it. Tell them plainly what didn't line up, and ask for " \
                  "what you need if a name was the problem. Nothing changed, so do NOT offer to " \
                  "delete, cancel or remove anything as a way out of it - the record you were " \
                  "editing is untouched and still wanted. Fix the arguments and call again, or ask.",
        }
      end

      # The bubble minted at turn start, which the client renders as a live pulsing
      # placeholder — that IS the typing indicator. Its body is replaced once, with
      # the finished reply. Familiar answers in 1-3 sentences in about a second, so
      # there's nothing worth animating in between.
      PLACEHOLDER = "…".freeze

      FALLBACK_BODY = "Hmm, I don't quite follow - can you give me a little more to go on?".freeze

      # The round cap stopped a turn mid-request and the closing round wrote
      # nothing. "Here you go:" over a partial card reads as the whole job, and
      # the person has to count the rows to find out it isn't.
      RAN_OUT_BODY = "I got through these before running out of steps - " \
                     "ask again for the rest.".freeze

      # Said over a "Which one?" the turn put up, in place of a draft that
      # can't stand. The question itself comes in the messages after it.
      ASKED_BODY = "There's more than one that matches - tap the one you meant below.".freeze

      # What to say instead when a COMMAND went unanswered. The generic fallback
      # is wrong here: it reads as not having understood, and the request was
      # perfectly clear - we just didn't do it. Owning that is the whole point,
      # since the alternative is them believing the TV is off.
      #
      # **It must not describe the reply it is replacing.** The draft is never
      # delivered - the bubble holds PLACEHOLDER until the finished body is
      # written once, and the retraction IS that one write - so "I said that
      # like it was done" apologises for a sentence nobody has read, which is
      # only confusing. Say what is true about the WORLD (it didn't happen),
      # never about the draft.
      #
      # And it no longer asks. "Want me to have another go at it?" is a request
      # for permission to do the thing already asked for, and the "Yes" under it
      # worked first time - which is what start_over? now does instead, before
      # any of this is reached.
      # What to say when nothing ran and a call was refused on the way: the
      # refusal's own reason, so the failure has a cause attached.
      REFUSED_BODY = "That didn't go through, so nothing happened. What stopped it: %s.".freeze

      UNDONE_BODY = "That didn't go through - nothing actually ran on my end. Give me another " \
                    "angle on it and I'll keep at it.".freeze

      # What to say when the row is REAL and only the tense was wrong.
      #
      # Distinct from UNDONE_BODY on purpose: nothing was fabricated here, the
      # thing is built and sitting on screen waiting to be tapped, so throwing
      # the reply away would be as wrong as leaving the claim standing.
      PENDING_BODY = "Almost - I've got that ready right below, it just needs your tap.".freeze
      # The same sentence with its subject in front, for a turn whose only
      # record is the notification. See `pending_retraction`.
      PENDING_ABOUT_BODY = "%<about>s. Ready below, it just needs your tap.".freeze

      # What to say when NOTHING ran and the reply spoke as though something had.
      #
      # Distinct from UNDONE_BODY, which infers the failure from the request
      # being an imperative and so can afford to be tentative about it. This one
      # is read off the turn's own machinery - no talent executed, nothing is
      # waiting on a tap - so the record is not in doubt and the sentence
      # shouldn't sound like it is. Say what the receipts hold, which is
      # nothing.
      #
      # Same rule as UNDONE_BODY about not describing the draft, and for the
      # same reason. "Let me actually do it" went with it: by the time this is
      # reached, start_over? has already been and gone, so it was a promise the
      # turn had no round left to keep.
      SILENT_BODY = "This one hasn't actually happened - nothing ran, so there's no receipt for " \
                    "it. I don't want you thinking it's done.".freeze

      # What to say when a `then_continue` wait came back holding nothing.
      #
      # Both halves, because both are true and neither on its own is: the
      # countdown is real and is going to ring, and the thing it was supposed to
      # release does not exist. SILENT_BODY says nothing ran, which would leave
      # them unprepared for a timer going off; a plain receipt would leave them
      # expecting the thing.
      EMPTY_WAIT_BODY = "The countdown's running, but nothing's queued behind it - so it'll ring " \
                        "and that's all. The thing itself won't happen on its own. Say the word " \
                        "and I'll put it on a real schedule instead.".freeze

      # What to say when the claim was about the CALL rather than a record.
      # "I did try now" and "the snapshot call came back clean" are not a wrong
      # tense over a real row - there is nothing under them at all - and the
      # person is mid-argument about whether it happened by the time one lands.
      # Saying which way it actually went is the only useful thing left.
      NO_CALL_BODY = "Actually, no - I didn't run anything just then, so I've got nothing to " \
                     "report back on it.".freeze

      # What to APPEND when a turn did the work and then said it hadn't.
      #
      # A disclaimer over work that all executed leaves the person believing a
      # correct record is broken, and the remedy offered underneath then acts on
      # rows that no longer exist. The mirror of a false claim and the more
      # expensive one, because nothing about it looks like a failure - it looks
      # like honesty.
      #
      # Appended rather than swapped in: the reply may be right about everything
      # else in it, and the correction is one fact it got wrong.
      DENIAL_CORRECTION = "(Correction from me: that did go through - %s.)".freeze

      # The model leads a reply with `[[mood:NAME]]` to set its face as the words
      # land (see the persona's "Your face"). Only a LEADING mood marker is the
      # supported protocol; it's parsed, applied, and stripped in finalize before
      # the body broadcasts, so the expression reaches the screen first.

      # Defensive. A leading mood marker is consumed before this ever runs, so a
      # marker reaching here is stray — a mood marker the model buried mid-text,
      # or residue of some other retired `[[x:y]]`. We strip it rather than show
      # brackets to the person, and log it.
      STRAY_MARKER_RX = /\[\[\s*[a-z_]+\s*:[^\]]*\]\]/i

      # The bracketed attribution Familiar::Oracle::History puts on a bridged message
      # so Familiar can tell whose words a line is. It is INPUT framing and the
      # prompt says so outright, so the model writing one means it is imitating
      # the SHAPE of a past relay instead of calling message_partner.
      #
      # A relay request answered with "Sent." followed by the attribution and
      # the message text has no tool call, no relay row and no receipt chip
      # behind it: nothing reaches the other person and nothing says so.
      RELAY_FRAMING_RX = /\[(?:you\s+passed\s+this\s+along\s+to|relayed\s+to\s+you\s+from)\s[^\]\n]{0,40}\]/i

      # The third of the same family, and the one that cost a typed instruction.
      #
      # Familiar::Oracle::History#form_standin represents a past form card to the model
      # as `[form you put up: ... - answered]`. Emitted back, that marker can be
      # the ENTIRE reply body - no tool call, and the typed instruction silently
      # dropped.
      FORM_FRAMING_RX = /\[form you put up:[^\]\n]*\]/i

      # The bracket History#seed_standin puts where a tapped action's seed was,
      # written back out - lifted off an unrelated turn further up the thread
      # and tacked onto the end of a reply.
      ACTION_STANDIN_RX = /\[tapped\s[^\]\n]*\]/i

      # The fourth of the family, and the plainest: the model wrote the tool
      # CALL out as text instead of making it.
      #
      # A ritual name printed as `{"name":"..."}` above a sentence saying the
      # ritual ran, with no tool call behind it and `last_run_at` still null.
      #
      # An argument object is never something a person reads, so this is
      # stripped like the other three. Stripping is only half of it, though -
      # as with the relay, taking the bracket off still leaves the thing undone.
      # See LEAKED_CALL_NUDGE for the half that calls it.
      #
      # Anchored per line and allowing one level of nesting, so a `data` object
      # inside the arguments still matches as one blob. Pretty-printed JSON
      # spans lines and is caught too.
      TOOL_CALL_LEAK_RX = /^[ \t]*\{\s*"[a-z_][a-z0-9_]*"\s*:(?:[^{}]|\{[^{}]*\})*\}[ \t]*$/i

      # What the provider said is not something to say back.
      #
      # A failed turn posted the exception verbatim, which is how "You have no
      # credits remaining. Add credits to continue using the API at
      # https://platform.openai.com/settings/organization/billing/" arrived in
      # the thread as Familiar's reply, billing link and all. The person can't act
      # on any of it, half of it isn't theirs to read, and it doesn't sound like
      # anyone.
      #
      # The raw text still goes to the log and onto the row's metadata, so it's
      # there for whoever looks into it - it just stops being the reply.
      FAILURE_BODY = "Something went wrong on my end and that one didn't make it out. Give me another go?".freeze

      # How long to wait before having another go at a seed nobody asked for.
      # Long enough that a provider having a bad half-minute has stopped having
      # it, short enough that the person is still looking at the thread.
      SEED_RETRY_DELAY = 60

      # Prefixed onto a seed sent round again for want of its CALL rather than
      # because the turn failed. The reply from the first attempt is already in
      # the thread and was fine, so this retry must not write it again.
      SEED_CALL_RETRY = <<~TXT.freeze
        You already answered this one a minute ago, in the thread, and they have
        read it. What did not happen is the CALL, so that is the whole of this
        turn: make it now.

        Do not describe the mail again. If you say anything at all, name what you
        just put on the board and nothing else.

        ---

      TXT

      def self.run!(message, client: nil)
        new(message, client: client).run!
      end

      def initialize(message, client: nil)
        @inbound      = message
        @conversation = message.conversation
        @user         = @conversation.user
        @client       = client || Fallback.client
      end

      def run!
        @turn_began = Time.current
        @reply = create_reply
        # A client that can start the mood reading itself, the moment the
        # model replies, gets what it needs to up front. See Familiar::Sentiment.
        if @client.respond_to?(:mood=)
          unprompted   = self_initiated?.present?
          @client.mood = Familiar::Sentiment.head_start(@conversation, unprompted: unprompted)
        end
        outcome = converse
        if outcome[:ok]
          # The reply and every checklist row land in here, so it is the last
          # moment the message can still be taken back.
          commit_inbound
          finalize_success(outcome)
        elsif said_nothing_on_purpose?(outcome) || withdrawn_now?
          finalize_silence
        else
          finalize_failure(outcome[:error], kind: outcome[:error_kind])
        end
        outcome[:ok]
      rescue Familiar::Withdrawal::Withdrawn
        Rails.logger.info("[Familiar::Oracle::Turn] message=#{@inbound.id} was taken back; standing down")
        finalize_silence if @reply
        false
      rescue StandardError => e
        Familiar::Errors.report(
          section:   "oracle.turn",
          exception: e,
          user:      @user,
          extra:     { conversation_id: @conversation.id, message_id: @inbound.id },
        )
        finalize_failure("#{e.class}: #{e.message}") if @reply
        false
      ensure
        @client.finish if @client.respond_to?(:finish)
      end

      private

      # ---- the model loop ----------------------------------------------------

      # Two attempts, and the second one starts CLEAN. See start_over?.
      #
      # One deadline across both: TURN_BUDGET_SECONDS is how long the person is
      # willing to watch a pulsing bubble, and that doesn't double because the
      # first attempt went nowhere.
      def converse
        @deadline = Time.current + TURN_BUDGET_SECONDS
        attempt   = 0
        outcome   = nil

        loop do
          previous = (outcome if attempt.positive?)
          attempt += 1
          outcome  = attempt_turn(previous: previous)
          break unless outcome[:ok]
          break unless start_over?(outcome, attempt)

          Rails.logger.warn(
            "[Familiar::Oracle::Turn] nothing landed on attempt #{attempt} for message=#{@inbound.id} " \
            "user=#{@user.id}: #{outcome[:text].to_s.truncate(160).inspect} - going again",
          )
        end

        outcome
      end

      # Go again from a clean slate rather than telling them it didn't happen
      # and asking whether to try.
      #
      # **The person's own "yes, try again" has always worked where the in-turn
      # corrective round didn't, and the words are not the difference.** A
      # nudge APPENDS to the input, so the model rereads its own failed call and
      # the error under it and reasons on from there; the retry they type starts
      # a new turn, where History.build rebuilds the thread from the message
      # rows and none of that wreckage is in front of it. A turn that ends
      # "nothing actually ran, want me to have another go?" gets the thing done
      # on the first try once the person says yes - so asking them to type that
      # is asking them to do something we can do.
      #
      # Only ever on a turn that is ALREADY lost - nothing ran, nothing is
      # waiting on a tap, and the reply is about to be retracted - so the worst
      # case is a second attempt at words that were going to be thrown away.
      #
      # `@read_actions` stands it down for the same reason the retraction does:
      # a turn that went and read the action log is answering about an EARLIER
      # one, and "logged it at 6:03" is then true.
      def start_over?(outcome, attempt)
        return false if attempt > 1
        return false if Time.current > @deadline
        return false if @acted || @asked_choice || @read_actions || answered_from_record?
        return false if outcome[:proposals].any?

        # A seed that ORDERED a call and got none back.
        #
        # A sentence reporting what the mail said is true, well said, and the
        # entire whole of what happened - the seed's second half ("Then CALL
        # add_job_note - do not offer to, do not ask first") simply not
        # done. Every other guard here reads the PROSE for a claim that
        # something happened, and this sentence claims nothing; it REPORTS. One
        # call, 23 output tokens, no card, and the beat never reached the board.
        #
        # So the fact that catches it isn't in the words at all. The seed said a
        # call was required, and the two lines above have already established
        # that nothing ran and nothing is waiting on a tap.
        return true if seed_skipped_its_call?

        # Behind the same guards as everything else: a second attempt after
        # something HAS run would run it twice, and that outranks a dropped
        # sentence.
        #
        # This used to read "a briefing trips none of them - it calls nothing and
        # proposes nothing", which had it backwards. Calling nothing is the
        # condition the arms below FIRE on; see the stand-down further down.
        body = outcome[:text].to_s
        return true if dropped_briefing_facts(body).any?
        # Survived its own corrective round. A second attempt is a fresh build
        # with the calls that went wrong out of sight, which is the right shape
        # for a model that has now written the same call as prose twice.
        return true if body.match?(TOOL_CALL_LEAK_RX)

        # The three arms below are `retract_false_claim!`'s, so they are asked
        # about the words that will SHIP rather than the draft. See
        # `delivered_text`.
        #
        # And they are not asked about a briefing. The premise that used to stand
        # above `dropped_briefing_facts` had it backwards twice running: calling
        # nothing is what OPENS the retraction gate, not what closes it, and
        # `asked_about_state?` stands down on a self-initiated turn, which arms
        # the passive half of SILENT_TURN_STATE_RX against ordinary briefing
        # prose. "It's on your list" is a sentence about THEIR day, and the arm
        # reads it as Familiar claiming to have put it there.
        #
        # Everything above this line still runs, because it is the briefing's own
        # correctness: `dropped_briefing_facts` is a briefing check, and so is the
        # leak. What stands down is only the three arms about Familiar having ACTED -
        # a briefing is offered no tools, so it has no such claim to make, and the
        # prose is policed by Familiar::DayClaim, StashClaim, UnpromptedLore and
        # BriefingClaim, each against the facts the seed actually carried.
        return false if today_briefing?

        said = delivered_text(outcome[:text])
        unbacked_claim(said).present? ||
          self.class.silent_turn_claim?(said, asked: asked_about_state?) ||
          commanded_action_unanswered?(said)
      end

      # Every scrubber that can only take words AWAY, in the order
      # finalize_success runs them. Extracted so one list serves both readers;
      # the repair LABELS stay with the caller, because only the delivered pass
      # is a repair.
      def trimmed_of_removals(body, report: true)
        body = without_briefing_claim(body, report: report)
        body = without_briefing_setup(body)
        body = without_briefing_form(body)
        body = without_empty_chore_note(body)
        without_leaked_reminder(body)
      end

      # What the reply is going to say, asked before it is written.
      #
      # `start_over?` judged the DRAFT and `retract_false_claim!` judges what was
      # DELIVERED, with the scrub chain in between. A draft that asked a question
      # or said it couldn't, in a clause a scrubber then removed, reads as honest
      # to the retry and as a bare claim to the retraction: the turn stands its
      # own second attempt down and then retracts itself. That is the one
      # outcome both of them exist to prevent, and it leaves the person typing
      # "Again" to get work a retry would have done - which it then does, first
      # time, because a fresh turn was all it needed.
      #
      # Cheap: these only remove, none records a repair and none touches @reply.
      # `report: false` because this pass is speculative - the delivered one is
      # what a briefing that turned out to be nothing gets reported for, once.
      def delivered_text(text)
        Familiar::Restatement.collapse(trimmed_of_removals(display_body(text), report: false))
      rescue StandardError => e
        Rails.logger.warn("[Familiar::Oracle::Turn] could not scrub the draft: #{e.class}: #{e.message}")
        text.to_s
      end

      # Facts the seed handed over and the draft didn't say.
      #
      # Weather that reads as INJECTED rather than talked about is a repair
      # showing through. Such a reply carries
      # `repairs: ["week_weather", "greeting"]` - Byte wrote two sentences and
      # `with_week_weather` stapled "Rain Sun & Mon this week." underneath, as
      # its own paragraph, in a fixed string, last. Nothing about that can be
      # made to read as talking.
      #
      # So a dropped fact goes BACK to the model with the draft and a note
      # naming what's missing, which is the same machinery a lost turn already
      # uses. The staples stay behind it: a second attempt that drops it again
      # still gets it appended, because a briefing missing the weather is worse
      # than one wearing it awkwardly. What changes is which of those is the
      # normal case.
      def dropped_briefing_facts(body)
        return [] unless today_briefing?
        return [] if body.blank?

        [
          *dropped_weather(body),
          *unnamed_agenda(body).map { |i| i[:title].to_s },
          *unnamed_week(body).map { |i| "#{i[:title]} on #{i[:day].presence || "later this week"}" },
          *unnamed_due(body).map { |r| [due_title(r), Familiar::BriefingFacts.due_time(r).presence].compact.join(" at ") },
          *unowned_items(body).map { |i| "whose #{i[:title]} is - it is #{i[:owner]}'s, not theirs" },
          *dropped_jobs(body),
          ("how long the stashed thought has been sitting" if stash_age_dropped?(body)),
          *unsaid_departures(body).map { |i| "when to leave for #{i[:title]}" },
        ].compact_blank
      rescue StandardError => e
        Rails.logger.warn("[Familiar::Oracle::Turn] dropped-fact check failed: #{e.class}: #{e.message}")
        []
      end

      # Nothing, when the forecast goes on as a table - the draft was told to
      # leave it alone.
      def dropped_weather(body)
        return [] if forecast_tabled?

        [
          ("the day's high and low" if weather_dropped?(body)),
          ("the week's weather" if week_dropped?(body)),
          ("today's rain hours in Alpine" if rain_hours_dropped?(body)),
          ("the rain odds on Alpine's week" if week_odds_dropped?(body)),
          ("the rain hours on Alpine's week" if week_hours_dropped?(body)),
        ]
      end

      def forecast_tabled?
        today_briefing? && Familiar::BriefingFacts.tabled?(briefing_facts)
      end

      # The week's forecast under the briefing, after every repair has run so
      # none of them reads it as something the model said. See
      # Familiar::ForecastTable.
      #
      # Also under a standing reminder's turn that read the weather at home: a
      # forecast asked for "each day" came back with two days folded into one
      # sentence however check_weather's wording put it, and the table gives
      # every day its own row.
      def with_forecast_table(body)
        rows = forecast_rows
        return body if rows.blank?
        return body if body.blank? || body.strip == PLACEHOLDER

        table = Familiar::ForecastTable.table(rows, today: Familiar::Day.today(@user))
        table ? "#{body.rstrip}\n\n#{table}" : body
      rescue StandardError => e
        Rails.logger.warn(
          "[Familiar::Oracle::Turn] forecast table failed: #{e.class}: #{e.message}",
        )
        body
      end

      def forecast_rows
        return briefing_facts[:forecast] if forecast_tabled?
        return nil unless self_initiated? && @home_weather

        Familiar::BriefingFacts.forecast(@user, Time.current)
      end

      # What their own briefing spells asked to have shown under the message - a
      # chart, a table - exactly as the spell wrote it and after the forecast,
      # so it is the last thing on the message. See Familiar::BriefingPrefs#render.
      def with_briefing_show(body)
        return body unless today_briefing?
        return body if body.blank? || body.strip == PLACEHOLDER

        shown = Array(briefing_facts[:show]).map { |md| md.to_s.strip }.compact_blank
        shown.empty? ? body : [body.rstrip, *shown].join("\n\n")
      end

      def weather_dropped?(body)
        return false unless Familiar::TodayBriefing.weather_ordered?(@inbound.body.to_s)

        figures = seed_figures
        figures.present? && weather_missing?(body, figures)
      end

      def week_dropped?(body)
        outlook = seed_week_outlook
        return false if Familiar::TodayBriefing.week_line(outlook).blank?

        days = Familiar::TodayBriefing.flagged_days(outlook)
        !Familiar::TodayBriefing.week_said?(body, days, today: Familiar::Day.now(@user).to_date)
      end

      def rain_hours_dropped?(body)
        Familiar::TodayBriefing.rain_hours_missing(body, briefing_rain_windows).any?
      end

      def week_odds_dropped?(body)
        Familiar::TodayBriefing.week_odds_missing(body, briefing_alpine_week).any?
      end

      def week_hours_dropped?(body)
        Familiar::TodayBriefing.week_hours_missing(body, briefing_alpine_week).any?
      end

      # Alpine's hours, but only if the SEED carried Alpine.
      #
      # A repair may only ever restore something the briefing was handed. Both
      # halves of this one asked PlungeAdvisor directly instead, which is gated
      # on nothing and answers for the canyon whoever is asking - so on the
      # first morning with real rain windows in it, every household member was
      # told about a canyon half an hour away that none of their seeds
      # mentioned. Worse than a stapled line: `rain_hours_dropped?`
      # also feeds the retry nudge, so attempt one is told it dropped
      # "today's rain hours in Alpine" and attempt two rewrites the whole
      # briefing around them. The nudge invented the subject rather than
      # restoring one.
      #
      # `Familiar::BriefingFacts.alpine?` is `user.me?` and the facts are empty on
      # a dry day, so reading the decision off the seed covers both the person
      # and the weather, and cannot reach past what was given.
      def briefing_rain_windows
        return [] if @user.nil?
        return [] if briefing_facts[:alpine].blank?

        Familiar::PlungeAdvisor.today_rain_windows(@user)
      end

      # Alpine's week, read straight off the seed rather than asked for again.
      #
      # The same rule the comment above works out, and this one can obey it
      # literally: the figures are IN the facts, so there is nothing to
      # re-forecast and no way to hand back a number the briefing never had.
      def briefing_alpine_week
        return [] if @user.nil?

        Array(briefing_facts.dig(:alpine, :week))
      end

      # Named, so the second attempt knows which one it is answering.
      def retry_nudge_for(previous)
        missing = dropped_briefing_facts(previous[:text].to_s)
        return SECOND_ATTEMPT_NUDGE if missing.empty?

        format(MISSING_FACTS_NUDGE, missing: missing.map { |m| "- #{m}" }.join("\n"))
      end

      # Deliberately not a rewrite instruction. The draft is already in front of
      # it (see DRAFT_PREFACE) and most of it was probably right; what's wanted
      # is the same message with the missing part written INTO it, in its own
      # sentence, rather than a line bolted on the end - which is precisely what
      # happens if this doesn't work.
      MISSING_FACTS_NUDGE = <<~TXT.freeze
        That draft left something out that they were given. Missing:

        %<missing>s

        Write the message again with each of those in it, in a sentence that
        belongs to the rest of what you wrote. Everything else about the draft
        was fine, so keep it.
      TXT

      # What the second attempt is told. The draft rides along through
      # `draft_item`, which already says it was never sent and that whatever
      # comes next replaces it.
      SECOND_ATTEMPT_NUDGE = <<~TXT.freeze
        That attempt is finished and NOTHING ran: no talent call landed, so there
        is no record of it and nothing for them to tap. This is a fresh start on
        the same message, and the calls that went wrong are deliberately not in
        front of you any more.

        Do the thing they asked for. Call the talent. If you need a record's real
        name or the date it's actually on, look it up first rather than guessing
        at arguments - a guessed argument is the usual reason the first attempt
        found nothing.

        If it genuinely can't be done, say what stopped you and what you'd need.
        Say it as a plain answer: they have not seen a word of the last attempt,
        so an apology for it reads as an apology for nothing.
      TXT

      # Runs the model until it stops calling tools, accumulating its prose.
      #
      # Call, resolve, speak. Emitting a function call ENDS the model's turn - it
      # writes no text alongside one - so every call is answered and the model
      # says its piece on the round after, with the outcome in hand. A turn that
      # needs no talent never pays for a second round.
      #
      # Prose used to ride on the call itself in a `reply` field to save that
      # round. It worked, but it meant the words were written BEFORE the call was
      # resolved, so a chore name that matched nothing got dropped in silence
      # under a sentence already claiming credit.
      #
      # Marker-era Familiar didn't have this problem because the marker was embedded
      # in the text, so words and action arrived together. Structured calls split
      # them across turns, and this loop is what stitches them back into one reply.
      def attempt_turn(previous: nil)
        input     = History.build(@conversation, upto: @inbound, briefing: today_briefing?)
        input    += [{ role: :developer, content: ritual_directive }] if ritual_directive
        teaching  = self.class.teaching_directive(@inbound.body)
        input    += [{ role: :developer, content: teaching }] if teaching
        dated     = self.class.next_day_directive(@inbound.body, user: @user)
        input    += [{ role: :developer, content: dated }] if dated
        own_spell = self.class.own_spell_directive(@inbound.body, user: @user)
        input    += [{ role: :developer, content: own_spell }] if own_spell
        screen    = self.class.screen_directive(@inbound.body)
        input    += [{ role: :developer, content: screen }] if screen
        going     = self.class.go_directive(@inbound.body)
        input    += [{ role: :developer, content: going }] if going
        repeating = self.class.repeat_directive(@inbound.body)
        input    += [{ role: :developer, content: repeating }] if repeating
        asked     = self.class.asked_done_directive(@inbound.body)
        input    += [{ role: :developer, content: asked }] if asked
        pictured  = self.class.picture_directive(@inbound, before: message_before_inbound)
        input    += [{ role: :developer, content: pictured }] if pictured
        if previous
          input += draft_item(previous[:text]) + [{ role: :developer, content: retry_nudge_for(previous) }]
        end
        # Seeded with the words the last attempt ended on, under the same rule
        # that governs rounds: the LAST thing said wins, and a round that says
        # nothing doesn't get to be it. Without this, a second attempt that came
        # back silent left the turn with no text at all - so a claim it was
        # started over to correct went out as a blank-reply fallback instead of
        # being retracted.
        spoken    = previous&.dig(:text).presence
        proposals = []
        rounds    = 0
        loads     = 0
        steadies  = 0
        # Whether the round cap stopped the turn while it was still doing
        # things. See RAN_OUT_BODY.
        @ran_out  = false
        @failed   = Set.new
        @seen     = Set.new
        @acted    = false
        @called   = false
        # What each call this turn could back, by call id. See claim_ran.
        @claim_calls = {}
        # Whether a resolve found several records and put the choice up as
        # buttons. Nothing ran and nothing is proposed on such a turn, which
        # looks exactly like a lost one - but the question IS on screen and
        # going again would post it twice. See start_over?.
        @asked_choice = false
        @asked_ids    = Set.new
        # Set to the kind of the turn's FIRST gate (:rows / :forms) once one
        # resolves; everything asked for after that point is queued behind it
        # rather than going out with this reply.
        @gate_kind = nil
        # Whether this turn READ `recent_actions` rather than answering about
        # its own doings from memory. See disputed_action?.
        @read_actions = false
        # Whether this turn went and LOOKED something up - a read talent, or an
        # answering talent that changes nothing. See answered_from_record?.
        @looked_up = false
        # Every talent this turn has called so far, for a guard whose answer
        # depends on what was already looked at. See Familiar::TalentContext.
        @called_names = Set.new
        # Whether a camera was cast this turn. See camera_look_unanswered?.
        @camera_cast = false
        # Whether any round reached for `run_ritual`. See forced_ritual.
        @asked_ritual = false
        # Whether anything got put on the clock this turn. See talent_output.
        @scheduled     = false
        # ...and separately, whether a wait was opened for the rest to queue
        # behind. Not the same thing, and see later_for for why.
        @queued        = false
        # A reminder or lookout holding the rest of this reply, and what it's
        # holding. See held?.
        @holder        = nil
        @hold_before   = Set.new
        @held          = []
        @held_ids      = Set.new
        # Calls held because they're for later, and where each one sits in the
        # order the model asked for things. See with_later_calls.
        @later         = []
        @later_ids     = Set.new
        @order         = {}
        @round_wait    = nil
        @earlier_wait  = nil
        nudged         = false

        loop do
          rounds += 1
          stand_down_if_withdrawn!
          result = run_round(input)
          stand_down_if_withdrawn!
          # Record usage BEFORE the ok check: a failed or truncated response still
          # consumed tokens and still bills.
          record_usage(result)
          return { ok: false, error: result[:error], error_kind: result[:error_kind] } unless result[:ok]

          calls      = result[:tool_calls]
          round_text = result[:text].to_s.strip
          # LAST round wins, rather than stitching every round together.
          #
          # The model is told to call first and speak after, but it often writes a
          # lead-in anyway - and then writes the real answer next round, so the
          # person got both: "Yesss, counting three more waters. Let me match that
          # up." followed by "Yessss, three waters counted." They
          # aren't near-duplicates, so no text comparison catches them; they're
          # two drafts of the same reply, and only the last one had the outcome.
          spoken = round_text if round_text.present?

          if calls.empty?
            # Nothing to call usually means the answer is already written, and a
            # second round would only cost money to re-say it. Pure conversation
            # is a ONE-call turn and always has been.
            #
            # The exception is a reply that CLAIMS an action nothing backs up.
            # A house command can come back as a finished-sounding line off a
            # single call, no tools, no reasoning. Retracting that is
            # honest but useless - the person asked for a thing and got a shrug.
            # It is far likelier the model skipped the call than that it meant
            # the claim, so it gets exactly one corrective round to make it.
            nudge = (EMPTY_WAIT_NUDGE if empty_wait?(proposals, nudged, rounds))
            nudge ||= claim_nudge(spoken, nudged, rounds)
            nudge ||= nudge_for(proposals, spoken, nudged, rounds)
            break if nudge.nil?

            nudged = true
            input += draft_item(round_text) + [{ role: :developer, content: nudge }]
            next
          end

          # A call naming a talent that hasn't been opened yet is the model PICKING
          # it (see Familiar::TalentIndex): it opens the talent and nothing runs, so it
          # is no evidence of anything the round asked for - not a ritual, not a
          # time on the clock, not a checklist row.
          @opening = calls.select { |c| Familiar::TalentIndex.opening?(c[:name], c[:arguments], loaded: open_talents) }.to_set { |c| c[:call_id] }
          acting   = calls.reject { |c| @opening.include?(c[:call_id]) }

          # Resolve every call ONCE, here: the output goes back to the model, and
          # resolving is also what tells us whether the call is still viable.
          #
          # Repeat detection is scoped to PREVIOUS rounds. Two identical calls in
          # the SAME round are deliberate - that's how "two coffees" becomes one
          # row with count 2 - while the same call arriving a round later is the
          # model restating itself after reading the acknowledgement.
          # Whether the model REACHED for a ritual at all, which is a different
          # question from whether one ended up in `proposals`: a call that
          # failed to resolve is dropped from those, and that failure is the
          # all-or-nothing guarantee doing its job rather than a gap to fill.
          @asked_ritual ||= acting.any? { |c| Familiar::Rituals.runner?(Familiar::Talents[c[:name]]) }

          # Whether anything in this round PUT SOMETHING ON THE CLOCK, asked
          # before any of it runs. "Remind me at 5 to call mom, and add milk to
          # the list" names a time and then asks for something now, and which of
          # the two calls the model emits first is arbitrary — read one at a
          # time, the reminder only covered the milk when it happened to come
          # first. Reading the whole round covers it either way.
          @scheduled ||= acting.any? { |c| self.class.puts_on_clock?(c[:name], c[:arguments]) }
          @queued    ||= acting.any? { |c| self.class.queues_rest?(c[:name], c[:arguments]) }
          note_holder(acting)
          note_round_wait(acting)
          acting.each { |c| @claim_calls[c[:call_id]] = claim_keys(c) }
          @home_weather ||= calls.any? { |c| home_weather?(c) }

          @prior = @seen.dup
          items  = calls.flat_map { |call| call_items(call) }

          # Proposals are collected and built ONCE after the loop, so a turn can
          # never end up with two checklists attached to one reply. A call that
          # failed to resolve is excluded: ProposalBuilder would only drop it
          # again, and the model has already been told it failed, so letting it
          # count as a proposal would trip the all-discarded fallback and replace
          # a perfectly good "I couldn't find that one, which did you mean?".
          fresh = acting.select { |c|
            proposal?(c[:name]) && @failed.exclude?(c[:call_id]) &&
              @held_ids.exclude?(c[:call_id]) && @later_ids.exclude?(c[:call_id])
          }
          proposals.concat(fresh)

          # A round that only opened talents gave the person nothing, so it
          # doesn't use up one of theirs.
          only_loaded = acting.empty?
          if only_loaded && loads < Familiar::TalentIndex::MAX_LOAD_ROUNDS
            loads  += 1
            rounds -= 1
          end

          # Nor does a round in which every call put something new on the card.
          # That is the model working down a list, and Claude asks for one thing
          # per round where GPT asks for them all at once, so "make all eight of
          # these boxes" took eight rounds and the cap stopped it at the sixth.
          # A "Which one?" it put up counts as new too. A repeat, a failure, a
          # read or a wait doesn't, so a chain or a model going in circles still
          # meets MAX_ROUNDS.
          steady = acting.any? && acting.all? { |c|
            fresh.include?(c) || @asked_ids.include?(c[:call_id])
          }
          if steady && steadies < MAX_STEADY_ROUNDS
            steadies += 1
            rounds   -= 1
          end

          if rounds >= MAX_ROUNDS
            if acting.any?
              @ran_out = true
              spoken   = closing_round(input + items) || spoken
            end
            break
          end
          # Out of budget: another round would just abort on arrival. Take what
          # we have rather than burning a call to be told the same thing.
          break if Time.current > @deadline

          # A discarded lead-in is deliberately NOT fed back. Telling the model it
          # already said "let me match that up" makes it write the next round as a
          # continuation, and the person only ever sees that second half.
          input += items
        end

        { ok: true, text: spoken.to_s, proposals: forced_ritual(with_later_calls(proposals)) }
      end

      # ---- a message that IS a ritual's name ---------------------------------

      # The saved sequence, when what they said was its name and nothing else.
      # Memoized because both the directive and the guarantee want it, and
      # `defined?` rather than `||=` so a nil answer is asked for once.
      def outright_ritual
        return @outright_ritual if defined?(@outright_ritual)

        ritual = Familiar::Rituals.named_outright(@user, @inbound.body)
        # A ritual that takes values, said without them ("sleep timer"), can't
        # run as it stands - that one is the model's to ask about.
        given = ritual && Familiar::Rituals.given_inputs(ritual, outright_inputs)
        ritual = nil if ritual && Familiar::Rituals.missing_inputs(ritual, given).any?
        @outright_ritual = ritual
      end

      # "30" off "sleep timer 30".
      def outright_inputs
        Familiar::Rituals.values_named(@inbound.body)
      end

      RITUAL_DIRECTIVE = <<~TXT.freeze
        What they just said IS the name of their saved ritual **%<name>s**, on its own. Call `run_ritual` with that exact name%<inputs>s and let the whole sequence run, then say your piece over it. Doing the steps by hand instead drops the ones you don't think of, and answering conversationally without running it drops all of them.
      TXT

      # "If I ever say sleep timer and a number, turn the TV off in that many
      # minutes" is a shortcut being set up: from now on, saying those words
      # should DO something. Kept as a fact about them, it was read back as a
      # plain kitchen timer the next time they said it. Read off the request,
      # the same way RITUAL_DIRECTIVE is, rather than left to the reading.
      TEACHING_RX = /
        \b(?:if|when|whenever|anytime|any\s+time)\s+i\s+(?:ever\s+)?say\b
        .{1,60}?
        # What follows has to be an instruction: a meaning, or a thing to do.
        # "When I say goodbye to her, I cry" is a sentence about them.
        (?:\bit\s+means\b|\bthat\s+means\b|\bmeans\b|\bi\s+(?:want|mean)\s+(?:you\b|to\b)|
           \b(?:please\s+)?(?:turn|run|start|play|set|dim|lock|open|close|add)\b)
      /xi

      TEACHING_DIRECTIVE = <<~TXT.freeze
        They're setting up a shortcut: from now on, saying those words should DO something. Save it with `save_ritual`, named after the words they'll say, with the steps it runs. When the phrase carries a value ("followed by a number", "and how many minutes"), name it in `inputs` and use it in the steps as `{{name}}`, so "sleep timer 30" hands the ritual 30. Then tell them what to say to use it.
      TXT

      # A question about the app itself: how, where or why, about a piece of
      # what's on their screen. Answered from memory it describes a screen
      # that isn't theirs.
      SCREEN_QUESTION_RX = /\b(?:how\s+(?:do|can|would)\s+i|where\s+(?:do|does|can|is|did|would)|what(?:'s|\s+is|s)\s+up\s+with|why\s+(?:does|is|do))\b/i
      SCREEN_THING_RX = /
        \b(?:notifications?|alerting|badge|little\s+number|number\s+next\s+to|shelf|bell|button|
          icon|on\s+(?:the|my|this)\s+screen|menu|show(?:s)?\s+up|does\s+(?:that|it)\s+show)\b
      /xi

      SCREEN_DIRECTIVE = <<~TXT.freeze
        They're asking about the app in front of them. Call `describe_screen` first and answer from what it says is actually on their screen - the controls they have, and what lives with you rather than on a page.
      TXT

      def self.screen_directive(body)
        text = body.to_s
        SCREEN_DIRECTIVE if text.match?(SCREEN_QUESTION_RX) && text.match?(SCREEN_THING_RX)
      end

      # "Take me" or "let's go" with nowhere named. The place it means is often
      # one a sigil works out for itself, and only that sigil's
      # description says so - which a question back never reads.
      BARE_GO_RX = /\A\s*(?:ok(?:ay)?,?\s+)?(?:take\s+me(?:\s+to)?|let'?s\s+go|let\s+us\s+go)\s*[.!]*\s*\z/i

      BARE_GO_DIRECTIVE = <<~TXT.freeze
        They named no place. Read `sigils` before answering: one whose description says what it does with the place left blank is the call, with that argument left out. Ask where only when none does.
      TXT

      # "Take me to Costco" names the place, and the trip is still the call.
      # Looking the place up answers where it is, which they didn't ask. Asked
      # politely, or "there" for a place just talked about, it is the same trip.
      GO_TO_RX = /
        \A\s*(?:ok(?:ay)?,?\s+)?(?:(?:can|could|would|will)\s+you\s+)?(?:please\s+)?
        (?:take\s+me|navigate(?:\s+me)?|(?:get\s+)?directions)
        \s+(?:to\s+\S|(?:back\s+)?there\b)
      /ix

      GO_TO_DIRECTIVE = <<~TXT.freeze
        They want to be taken there. Read `sigils`: one that sends them somewhere takes the place as they said it - or, for "there", the place or address just talked about - so call it with that. Looking the place up first is not the trip.
      TXT

      def self.go_directive(body)
        text = body.to_s
        return BARE_GO_DIRECTIVE if text.match?(BARE_GO_RX)

        GO_TO_DIRECTIVE if text.match?(GO_TO_RX)
      end

      # A thing that comes round on the calendar. The do-it-later arguments on
      # the always-loaded talents take one time, and a schedule said in the same
      # breath kept landing there as a single run tonight with "every day"
      # claimed in the reply. Minutes and hours are left out: those are
      # rotations and cycles, which have their own shape.
      REPEAT_RX = /
        \b(?:every|each)\s+(?:other\s+)?(?:\d+\s+)?
        (?:day|night|morning|afternoon|evening|week(?:day|end)?|month|
          monday|tuesday|wednesday|thursday|friday|saturday|sunday)s?\b
        |\b(?:daily|nightly|weekly|monthly)\b
      /ix

      REPEAT_DIRECTIVE = <<~TXT.freeze
        This comes round again on a schedule. Make it with a call that takes a `repeat` for it - `run_in_minutes` and `run_at` happen once.
      TXT

      # Never on a seed: nobody asked for anything, and a standing reminder's
      # own "each day" reads as a schedule to set up.
      def self.repeat_directive(body)
        return if Familiar::CompanionDelivery.seed?(body)

        REPEAT_DIRECTIVE if body.to_s.match?(REPEAT_RX)
      end

      # A question about whether something was already done. Answered by doing
      # it there and then, the "yes" is only true from that reply on - and for
      # a call that waits for a tap, not even then - while what they asked
      # about stays as it was. What happened is in `recent_actions` and in the
      # records, so that is where the answer comes from.
      ASKED_DONE_RX = /\A\s*(?:so\s+|and\s+|but\s+)?(?:did|have|had)\s+you\b/i

      ASKED_DONE_DIRECTIVE = <<~TXT.freeze
        They're asking whether you already did something. Answer from what actually happened - `recent_actions` and the records themselves - and if it wasn't done, say so plainly first. Doing it now is a separate thing you can offer.
      TXT

      def self.asked_done_directive(body)
        return if Familiar::CompanionDelivery.seed?(body)

        ASKED_DONE_DIRECTIVE if body.to_s.match?(ASKED_DONE_RX)
      end

      # A bare "this" said with a picture. The prompt's own rule about it lost
      # half the time to whatever the thread said last, so a flyer sent with
      # "put this on our calendar" went on as the message above it.
      PICTURE_POINTER_RX = /\b(?:this|that|it|these|those)\b/i

      PICTURE_DIRECTIVE = <<~TXT.freeze
        They sent a picture with this, so "this", "that" and "it" mean the picture: whatever they asked for is about what the picture shows, never about something said before it.
      TXT

      # `before` is the message straight ahead of this one: a picture sent on
      # its own and then talked about is the same as one sent with the words.
      def self.picture_directive(message, before: nil)
        return unless message.body.to_s.match?(PICTURE_POINTER_RX)

        pictured = message.model_image_refs.any? || (
          before&.outbound? && before.body.blank? && before.model_image_refs.any?
        )
        PICTURE_DIRECTIVE if pictured
      end

      NEXT_DAY_RX = /\bnext\s+(monday|tuesday|wednesday|thursday|friday|saturday|sunday)\b/i

      # "Next Saturday", said while this week's Saturday is still ahead, skips
      # it. Worked out here rather than left to the model, which keeps landing
      # on the nearer one.
      def self.next_day_directive(body, user:)
        days = body.to_s.scan(NEXT_DAY_RX).flatten.map(&:downcase).uniq
        return nil if days.empty?

        today = Time.current.in_time_zone(user&.timezone.presence || Time.zone.name).to_date
        lines = days.map { |day|
          coming = today + ((Date::DAYNAMES.index(day.capitalize) - today.wday) % 7)
          coming += 7 if coming == today
          meant  = coming.cweek == today.cweek ? coming + 7 : coming
          "\"next #{day.capitalize}\" is #{meant.strftime("%A %b %-d")} (#{meant.iso8601})."
        }
        "Dates they named: #{lines.join(" ")} Use that date, and say it in the reply."
      end

      NAME_FILLER = %w[a an the my her his their our to for of in on at and or me it].freeze

      # The words of a request or a name, compared without case or punctuation.
      # Each hyphenated word also counts joined, and so does each pair of
      # neighbours, so "check in", "check-in" and "checkin" are the same word.
      def self.name_words(text)
        raw = text.to_s.downcase.split(/[\s:,.!?()]+/).compact_blank
        plain = raw.flat_map { |word| word.split("-") }.map { |w| w.gsub(/[^a-z0-9]/, "") }
        joined = raw.map { |w| w.gsub(/[^a-z0-9]/, "") } + plain.each_cons(2).map(&:join)
        (plain + joined).compact_blank.uniq - NAME_FILLER
      end

      # A request that says two words of one of their own spells' names.
      # Their spells are listed under cast_spell by name only, and a talent
      # whose description claims the same verb won the turn over a name that
      # said exactly what they asked for.
      def self.own_spell_directive(body, user:)
        return nil if user.nil? || body.to_s.length > 200
        return nil unless Familiar::Features.allows_talent?(user, Familiar::Talents[:cast_spell])

        said = name_words(body)
        names = Familiar::Talents.sigil_names(user) + Familiar::Talents.attuned_spell_names(user)
        named = names.uniq.select { |name| (name_words(name) & said).length >= 2 }
        return nil if named.empty? || named.length > 3

        list = named.map { |name| "\"#{name}\"" }.join(", ")
        "What they asked shares its words with a spell of their own: #{list}. Read its " \
          "description, and when it does what they asked, run it with `cast_spell` - it's the " \
          "one they set up for this."
      end

      def self.teaching_directive(body)
        TEACHING_DIRECTIVE if body.to_s.match?(TEACHING_RX)
      end

      def ritual_directive
        return nil if outright_ritual.nil?

        inputs = outright_ritual.inputs.any? ? " and `inputs: #{outright_inputs.to_json}`" : ""
        format(RITUAL_DIRECTIVE, name: outright_ritual.name, inputs: inputs)
      end

      # A ritual named outright RUNS, whatever the turn decided to do instead.
      #
      # The directive above asks, and asking is where this failed before: the
      # name was sitting in the prompt under "Rituals they've saved" and
      # matching it was left to the model reading it, so one night "Good night"
      # came back as a warm goodnight with nothing run. The follow-up
      # request got the monitors dark by hand and the scene never ran at all,
      # which is the shape of the whole problem - half a ritual looks like a
      # working one.
      #
      # So the improvised proposals are REPLACED rather than added to. The
      # message was the name and nothing else, so there was nothing else in it
      # to act on, and the saved sequence is what the person asked for by
      # definition.
      #
      # Two things call it off. A turn that already REACHED for `run_ritual` is
      # left exactly as it is, whether the call worked or not: a ritual that
      # can't run any more fails there deliberately, and forcing it afterwards
      # would step over that and run the half of it that still resolves. And a
      # ritual that can't run isn't forced in the first place - `check_runnable!`
      # is the all-or-nothing guarantee, and skipping it here would give a
      # rotten ritual one path that runs it in pieces.
      def forced_ritual(proposals)
        return proposals if outright_ritual.nil? || @asked_ritual
        return proposals if proposals.any? { |c| Familiar::Rituals.runner?(Familiar::Talents[c[:name]]) }

        Familiar::Rituals.check_runnable!(outright_ritual, Familiar::TalentContext.new(@user, conversation: @conversation))
        # `run_ritual`'s confirm is what normally counts a run, and forcing the
        # call skips straight past it to the expansion in build_proposals.
        outright_ritual.touch_run!
        [{
          name:      Familiar::Rituals::RUNNER,
          arguments: { name: outright_ritual.name, inputs: outright_inputs }.compact,
          call_id:   "forced-ritual-#{outright_ritual.id}",
        }]
      rescue StandardError => e
        Rails.logger.warn("[Familiar::Oracle::Turn] #{outright_ritual.name} named outright but can't run: #{e.message}")
        proposals
      end

      OUT_OF_ROUNDS_NOTE = <<~TXT.freeze
        You've run out of steps for this reply, and nothing you call now will run. Write your reply without calling anything: say what got done, and name plainly anything they asked for that you didn't get to, so they know to ask for it again.
      TXT

      # A turn the round cap stopped while it was still doing things has work
      # left that nobody hears about: the round in which the model would have
      # said so never came, and the reply falls back to filler. One more round
      # gets that said. It offers no tools and passes no block, so a call the
      # model makes anyway is neither run nor counted.
      def closing_round(input)
        return nil if Time.current > @deadline

        stand_down_if_withdrawn!
        result = @client.stream(
          instructions: instructions,
          input:        input + [{ role: :developer, content: OUT_OF_ROUNDS_NOTE }],
          tools:        [],
          deadline:     @deadline,
        )
        stand_down_if_withdrawn!
        record_usage(result)
        result[:text].to_s.strip.presence if result[:ok]
      end

      # No incremental rendering: Familiar replies are 1-3 sentences and land in
      # about a second, so the placeholder bubble acts as the typing indicator and
      # the finished message is written once. Deltas are still consumed (the
      # client's contract is a complete body), and side effects still fire the
      # moment they arrive so the face moves before the words appear.
      def run_round(input)
        @client.stream(instructions: instructions, input: input, tools: tools, deadline: @deadline) { |event|
          next unless event[:type] == :tool_call
          next unless Familiar::SideEffects.handles?(event[:name])
          # Raised out of here, the client would read it as the request failing.
          # Noted instead, and the round's end raises it.
          next unless commit_inbound(raising: false)

          # A side effect that really moved something counts as having acted,
          # exactly like an acting answering talent. Without this, `sort_stash`
          # refiling a stashed idea was invisible to the retraction guard, and
          # a truthful "moved it to home" was one regex away from being wiped
          # as an unbacked claim.
          @acted = true if Familiar::SideEffects.call(@conversation, event[:name], event[:arguments])
          @kept = true if Familiar::SideEffects::LORE_MARKERS.include?(event[:name].to_sym)
        }
      end

      # A function_call_output is only accepted alongside the function_call it
      # answers, so both items go back on the input together.
      #
      # `staged_input` is for what an output CAN'T carry: it's a string, and
      # view_image's whole job is to put pixels back in front of the model. The
      # talent stages a user item and we splice it in behind the output it belongs
      # to. Empty for every other call.
      def call_items(call)
        # What the model sent, timing and all - talent_output takes the timing off
        # the call itself, and the model has to read back the call it made.
        sent   = call[:arguments]
        output = talent_output(call)
        [
          {
            type:      :function_call,
            call_id:   call[:call_id],
            name:      call[:name].to_s,
            arguments: JSON.generate(sent),
          },
          {
            type:    :function_call_output,
            call_id: call[:call_id],
            output:  output,
          },
          *staged_input,
        ]
      end

      def staged_input
        read_talents.values.flat_map { |reader|
          reader.respond_to?(:drain_input) ? reader.drain_input : []
        }
      end

      # Talents that ANSWER the model instead of acting for the person. Their
      # output goes back as function_call_output and the loop runs another
      # round, which is also why they must stay out of Familiar::Talents: proposal?
      # counts every registry talent as a checklist row, and reading state should
      # never put a checkbox in front of anyone.
      def read_talents
        @read_talents ||= {
          ContextTalent::NAME    => ContextTalent.new(
            @user,
            @conversation,
            briefing:  today_briefing?,
            seeded:    self_initiated?.present?,
            leave_out: leave_out,
          ),
          SummonsTalent::NAME    => SummonsTalent.new(@user, @conversation),
          ImageTalent::NAME      => ImageTalent.new(@user, @conversation),
          AttunementTalent::NAME => AttunementTalent.new(@user, @conversation),
        }
      end

      def talent_output(call)
        name = call[:name].to_sym
        timing = take_timing!(call)
        # Before the progress line: opening a talent does nothing they'd see.
        return JSON.generate(Familiar::TalentIndex.open(name, loaded: loaded_talents)) if @opening&.include?(call[:call_id])
        # Before the progress line and before anything runs: a held call is a
        # step of something later, and nothing about it happens now.
        return hold_call(call) if held?(call)

        # Announced BEFORE the work, not after: an answering talent runs inside
        # this method, so a line posted afterwards would describe something
        # already finished and the slowest part of the turn would still look
        # like nothing was happening.
        note_progress(name, call[:arguments])
        @called = true
        @read_context ||= name == ContextTalent::NAME
        @read_actions ||= name == ContextTalent::NAME && ContextTalent.serves?(call[:arguments], :recent_actions)
        @looked_up ||= lookup?(name)
        @called_names << name
        @camera_cast ||= camera_cast?(name, call[:arguments])
        reader = read_talents[name]
        return reader.call(call[:arguments]) if reader
        # Silent talents already ran as their call arrived (see run_round).
        return JSON.generate({ ok: true }) if Familiar::SideEffects.handles?(name)
        talent = Familiar::Talents[name]
        return JSON.generate({ ok: false, error: "no talent named #{name}" }) if talent.nil?

        # THE gate, and it has to be HERE: an acting answering talent runs inside
        # `resolve_call` (see its `answers?` branch), so anywhere downstream is
        # after the sound has already played. Every call passes through this
        # method - the proposal path too - so one check covers both.
        #
        # A call that is for later never runs here. It is held, and the end of
        # the turn puts it where it belongs (see with_later_calls), so the order
        # the model sent its calls in stops mattering.
        if Familiar::Talents::IMMEDIATE_ACTION_TALENTS.include?(name)
          later = later_for(call, timing)
          return covered_output(later) if later&.dig(:covered)
          return hold_for_later(call, talent, later) if later
        end

        # An acting answering talent does its work inside resolve_call.
        commit_inbound if Familiar::Talents.acts?(talent)
        result, signature, opens, resolved = self.class.resolve_call(
          talent,
          call,
          user:         @user,
          conversation: @conversation,
          gate:         @gate_kind,
          said:         @inbound.body,
          behind_tap:   @gate_kind == :rows,
          turn_began:   @turn_began,
          called:       @called_names,
        )

        if signature && @prior.include?(signature)
          @failed << call[:call_id] # excluded from proposals, same as a resolve failure
          return JSON.generate(self.class::DUPLICATE_ACK)
        end

        @seen << signature if signature
        # Read off, then stripped so it never reaches the model - and `except`
        # rather than `delete` because half the acks in here are frozen
        # constants and mutating one takes the whole turn down.
        if result[:asked_choice]
          @asked_choice = true
          @asked_ids << call[:call_id]
          result = result.except(:asked_choice)
        end
        if result[:resolve_after_tap]
          after_tap << call[:call_id]
          result = result.except(:resolve_after_tap)
        end
        result = run_now!(talent, call, resolved, result) if runs_now?(talent, result, resolved)
        if result[:status].to_s == "failed"
          @failed << call[:call_id]
          # Kept across a second attempt, for a reply that ends up having to
          # say nothing ran (see refused_body).
          @refused = result[:error].presence || @refused
        end
        # "Do this now and that at 11" is a real sentence. Once the model has
        # actually put something on the clock this turn, it has understood the
        # time, and an immediate call after that is a second request rather than
        # the mistake this guards against. The round-level read above catches
        # the same thing a call earlier; this one adds the half that can only be
        # known afterwards, that the scheduling call really resolved.
        if result[:status].to_s != "failed"
          @scheduled ||= self.class.puts_on_clock?(name, call[:arguments])
          @queued    ||= self.class.queues_rest?(name, call[:arguments])
        end
        # An acting answering talent already did the thing, right here, and will
        # never be seen by ProposalBuilder. Recording it is what stops the
        # retraction from treating a true "Fan's on low now." as unbacked.
        @acted = true if result[:status].to_s != "failed" && Familiar::Talents.acts?(talent)
        # Set AFTER this call's ack, so the gating call itself isn't described as
        # queued behind itself, and only ONCE — the first gate is the one the
        # person meets, and everything the model asks for after it waits on that,
        # matching how ProposalBuilder actually splits them.
        @gate_kind ||= opens if result[:status].to_s != "failed"
        @holds_back ||= holds_back?(talent, resolved) if result[:status].to_s != "failed"
        JSON.generate(result)
      end

      # Calls that ran the moment they were made, by call id: the payload they
      # ran with and what came back. ProposalBuilder puts their rows up from
      # these rather than running them a second time.
      def ran_now
        @ran_now ||= {}
      end

      # Calls lined up behind a tap, to be looked up once it is released.
      def after_tap
        @after_tap ||= Set.new
      end

      # A level-2 call is one ProposalBuilder runs straight away, ahead of any
      # checkbox (see its split_hoistable), and its ack already says it ran.
      # Running it HERE instead makes that true while the turn is still going,
      # so the next call can find what it made: "add a box to storage, then
      # print its label" had the label looking for a box that only appeared once
      # the reply was written. The same rules hold it back as hold back a
      # hoist: anything earlier that makes the rest wait, and a `{{name}}`
      # still to be collected.
      def runs_now?(talent, result, resolved)
        return false if resolved.nil? || result[:status].to_s == "failed"
        return false unless talent[:level] == 2 && [nil, :rows].include?(@gate_kind) && !@holds_back
        return false if Familiar::Rituals.runner?(talent) || Familiar::Talents.form?(talent)
        return false if holds_back?(talent, resolved)

        Familiar::StepVars.references(resolved, talent).empty?
      end

      # A wait, a question to someone else, or a form whose answer decides
      # what follows: whatever comes after one of these has to wait for it.
      # The same line ProposalBuilder#blocks_hoist? draws.
      def holds_back?(talent, payload)
        return false if payload.nil?
        return true if Familiar::Talents.waits?(talent, payload) || Familiar::Talents.awaits_reply?(talent, payload)

        Familiar::Talents.form?(talent) && payload[:continue_if].present?
      end

      def run_now!(talent, call, resolved, ack)
        commit_inbound
        payload = resolved.to_h { |key, value| [key.to_sym, value.is_a?(Time) ? value.iso8601 : value] }
        shape   = { "id" => nil, "payload" => payload.stringify_keys, "talent_name" => talent[:name].to_s }
        ctx     = Familiar::TalentContext.new(@user, proposal: shape, conversation: @conversation)
        count   = (resolved[Familiar::Talents::COUNT_ARG] || 1).to_i
        outcomes = Array.new(count) { Familiar::Talents.dispatch(talent, payload, ctx) }
        return self.class.resolve_failure(outcomes.first[:error]) if outcomes.none? { |o| o[:ok] }

        ran_now[call[:call_id]] = { payload: resolved, outcomes: outcomes }
        @acted = true
        ack
      end

      # Whatever ran during a turn that then failed, or said nothing, goes back:
      # nothing would ever show it ran, and the turn is about to say it didn't.
      def take_back_ran_now!
        ids = ran_now.values.flat_map { |ran| ran[:outcomes].filter_map { |o| o[:activity_id] } }
        return if ids.empty?

        made = FamiliarActivity.where(id: ids).where.not(interaction_id: nil).select(:interaction_id)
        Interaction.not_dispelled.where(id: made).order(id: :desc).each { |interaction|
          Dispel.revert!(interaction)
        }
        ran_now.clear
      rescue StandardError => e
        Familiar::Errors.report(section: "oracle.turn.take_back", exception: e, user: @user)
      end

      # An answering talent already ran in talent_output and reported there, so it
      # must not also be collected as a proposal — ProposalBuilder would run it
      # a second time, which for a lookup is a wasted query and for a print is
      # a second print.
      def proposal?(name)
        Familiar::Talents.known?(name) && !Familiar::Talents.answers?(Familiar::Talents[name])
      end

      # Every nudge opens on "the reply you just wrote" — and until this existed,
      # there was no reply there to read.
      #
      # `input` IS the model's whole context: the client sends `store: false`
      # and never passes `previous_response_id`, so a round sees exactly what
      # this loop put in the array. The round's own text was never appended, so
      # the corrective round was handed a critique of a message it could not
      # see, on a turn that otherwise looked identical to the first one.
      #
      # That is the difference between the automatic retry and the person
      # asking for one. Their retry starts a NEW turn, where History.build
      # rebuilds the thread from Message rows and the reply is right there
      # in it. Same model, same request, coherent context — which is why the
      # one they ask for lands when the one it does for itself doesn't.
      #
      # It goes back as a DEVELOPER item saying outright that it was not sent,
      # never as an assistant turn. An assistant turn reads as delivered, and
      # the next round then writes a continuation of it - "counting three more
      # waters, let me match that up" followed by "three waters counted", where
      # only the second half reached anyone. The
      # tool-call branch feeds nothing back for that same reason.
      #
      # "Carry over the parts that were right" is the other half. The last
      # round wins outright, so a first draft that answered three things and
      # fumbled one used to lose the three as well.
      DRAFT_PREFACE = <<~TXT.freeze
        Here is the draft you just produced. It has NOT been sent and they have
        not seen it. Whatever you write next REPLACES it in full, so carry over
        the parts of it that were right.

        --- draft, not sent ---
        %<draft>s
        --- end draft ---
      TXT

      def draft_item(text)
        return [] if text.blank?

        [{ role: :developer, content: format(DRAFT_PREFACE, draft: text) }]
      end

      RETRY_NUDGE = <<~TXT.freeze
        STOP. The reply you just wrote says you did something, but you called no
        talent, so nothing happened and there is nothing for the person to tap.

        Do ONE of these now:
        - If the thing is doable, call the talent. Check `sigils` and
          `attuned_spells` before deciding you can't - a device or scene command
          usually lives in one of them.
        - If it genuinely isn't doable, say so plainly and say what you'd need.

        Do not repeat the claim.
      TXT

      # RETRY_NUDGE with the claim named. It holds on a turn where something
      # else DID run, which is why it can't say "you called no talent".
      CLAIM_NUDGE = <<~TXT.freeze
        STOP. Your reply says something happened that no call this turn did:

        %<claims>s

        Make that call now if it's doable - it is what they asked for, and an
        earlier call in the thread doesn't count for this one. If it genuinely
        isn't doable, say plainly that it didn't happen.

        Do not repeat the claim without the call. Once the call comes back done,
        the claim is true: say it as done, and never offer to do it again.
      TXT

      # Added under a reply that is otherwise true, because something else in
      # it really did run. Wiping the whole reply would take that with it.
      CLAIM_CORRECTION = "One correction: I didn't actually %<did>s - that part didn't happen.".freeze

      # One corrective round naming the claim, ahead of the arms in nudge_for:
      # those only fire when nothing was proposed, and they can't say which
      # call is missing.
      def claim_nudge(spoken, nudged, rounds)
        return nil if nudged || rounds >= MAX_ROUNDS || Time.current > @deadline

        hits = unbacked_claims(spoken)
        return nil if hits.empty?

        @claim_nudged = hits.map { |hit| hit.claim.target.to_s }
        format(CLAIM_NUDGE, claims: hits.map { |hit| "- \"#{hit.sentence}\" - #{claim_call(hit.claim)}" }.join("\n"))
      end

      def claim_call(claim)
        return "nothing that would #{claim.did} ran (that's `#{claim.target}`)" if claim.target.is_a?(Symbol)

        "the `#{claim.target}` spell never ran (run it with `cast_spell`)"
      end

      # Stood down where the claim can be true without a call this turn: a
      # briefing makes none, an answer about how things stand is describing
      # them, and a disputed action answered from the action log is about an
      # earlier turn. Reading the log on its own is no excuse - the second nap
      # skip read it, found the first, and reported that as the new one.
      def unbacked_claims(body)
        return [] if body.blank? || today_briefing? || asked_about_state?
        return [] if @read_actions && (disputed_action? || dispel_regret?)

        Familiar::Claims.unbacked(body, ran: claim_ran)
      end

      # What this turn's calls back: every talent it called without failing, and
      # every spell one of them named. A held or later call counts - it is
      # on its way.
      def claim_ran
        calls = (@claim_calls || {}).reject { |id, _| @failed&.include?(id) }
        calls.values.reduce(Set.new, :merge)
      end

      def home_weather?(call)
        call[:name].to_s == "check_weather" && call[:arguments].to_h.stringify_keys["location"].blank?
      end

      def claim_keys(call)
        spell = call.dig(:arguments, "name").presence || call.dig(:arguments, :name).presence
        keys = [call[:name].to_sym, spell&.to_s&.downcase].compact.to_set
        return keys unless call[:name].to_sym == Familiar::Rituals::RUNNER

        keys.merge(ritual_claim_keys(Familiar::Rituals.find(@user, spell)))
      end

      # A ritual's own call names only the ritual, but what it does is its
      # steps: the talents they call and the spells they name back a claim the
      # same as if the model had made each call itself.
      def ritual_claim_keys(ritual)
        Array(ritual&.steps).flat_map { |step|
          [step["talent_name"].presence&.to_sym, step.dig("payload", "name").presence&.downcase]
        }.compact
      end

      # A wait that holds nothing. "Turn the TV off in 30" came back as one
      # `set_timer` labelled "TV off" with `then_continue`, and no TV call at all:
      # the countdown ran out over an empty queue and the TV stayed on. Asked
      # before anything has started, so the call it was missing can still be
      # made and ride the wait.
      EMPTY_WAIT_NUDGE = <<~TXT.freeze
        STOP. Your set_timer has then_continue: true, but nothing in this reply is
        queued behind it. On its own a wait only counts down - the thing they
        asked for never happens, whatever the label says.

        Make the call for the thing itself now, in this reply - the device, the
        Spell, the sound, the list add they asked for. It queues behind the
        wait you already set and happens when the wait is up. Nothing else needs
        calling.
      TXT

      # The strongest evidence there is that a call was meant: the model wrote
      # one. Nothing has to be inferred from how the reply is worded, so this
      # arm asks for the call rather than arguing about the sentence.
      LEAKED_CALL_NUDGE = <<~TXT.freeze
        STOP. You wrote a talent call out as text instead of making it. The
        arguments are sitting in your reply where the person can read them, and
        no talent ran, so nothing happened.

        You already worked out which talent this is and what to pass it. Make that
        exact call now, as a call, and let it run.

        Then say your piece over the result, in your own voice. Arguments are
        machinery; they never appear in the words.
      TXT

      POINTER_NUDGE = <<~TXT.freeze
        STOP. Your whole reply is a lead-in pointing at something, and you called
        no talent, so there is nothing underneath it. The person is looking at a
        sentence that promises a list or an answer and then just ends.

        Do ONE of these now:
        - If a talent produces the thing you were pointing at, call it. Listing
          their reminders, their lists, their summons - each of those is a talent
          call, not a sentence.
        - If you meant to say the thing yourself, say it. In full, in this reply.

        A lead-in is never the whole message.
      TXT

      # An affirmation written without looking at anything.
      #
      # The seed asks for "something real and specific to ME, not a greeting-card
      # line" and names the stock shape to avoid. Four running came back anyway -
      # "You've got this. 💙", "Aww, lovely!! 💛", "Absolutely!! You've got
      # this!", "You've got this, lovely!!" - each one a single sentence under
      # thirty characters that could have gone to anybody. Against one that
      # looked: "Six deploys in one night, pets cared for, and you still showed
      # up to Serenity this morning."
      #
      # Every one of the four was a one-call turn: it never looked. So the
      # mechanical half of "specific to ME" isn't the wording, it's whether
      # anything was READ, and that is checkable.
      AFFIRMATION_NUDGE = <<~TXT.freeze
        STOP. They tapped Affirmation, and you wrote one without looking at
        anything, so it could have gone to anyone.

        Call `get_context` now - `recent_events`, `chores_done_today`,
        `today_agenda`, `stashed_ideas` - and find one true thing from their
        actual day or their week. Then say it.

        Name what they DID: a specific effort, a stretch they've been keeping up,
        a thing that went right this week. If the sentence would fit anybody,
        it isn't the one - go back to what you read and take something only they
        could have done. Two sentences is fine and usually better than one.
      TXT

      # A reply that worked the whole thing out and then asked permission to do
      # it.
      #
      # Sixteen replies in a row can end this way inside one twenty-minute
      # session, fourteen of them literally "If you want, I can also...". The
      # answer is usually yes and the thing arrives next turn, so the offer buys
      # nothing except a round trip. Sometimes it costs more: an offer of a
      # "tiny little testing checklist" was
      # answered "Oh yes please go ahead!!" and came back "What would you like
      # me to go ahead with?", and an offer to "tidy up the next bit" had
      # nothing behind it and ended with the companion being asked what it meant.
      #
      # The rule is in Familiar::Personality and has lost five times:
      #
      #   **"If you want" on the end of a correct plan is the tell.** By the
      #   time you can write the plan out, you have already decided what to do;
      #   the trailing offer adds nothing except a turn.
      #
      # POSITION is what makes it checkable rather than remembered. A question
      # in the middle of a reply is part of the reply; the same words as the
      # last thing said are the reply handing the work back.
      # The conditional halves need a FIRST PERSON on the other side of them, or
      # the phrase is not an offer at all: "if you want a stable tank, that's
      # the one that moves everything else" is advice with the same four words
      # in front of it.
      TRAILING_OFFER_RX = /
        (?:
          if \s+ you(?:['\u2019]?d)? \s+ (?:want|like|prefer|fancy) \b [^.!?]{0,40}
            \b i \s* (?:can|could|['\u2019]ll|will|would) \b |
          \b i \s* (?:can|could|['\u2019]ll|will|would) \b [^.!?]{0,40}
            \b if \s+ you(?:['\u2019]?d)? \s+ (?:want|like|prefer|fancy) \b |
          (?:do \s+)? (?:you \s+)? want \s+ me \s+ to \b |
          would \s+ you \s+ like \s+ me \s+ to \b |
          (?:shall|should) \s+ i \s |
          let \s+ me \s+ know \s+ if \s+ you(?:['\u2019]?d)? \s+ (?:want|like) \b
        )
      /xi

      # The reply has to have SAID something before the offer. A turn that is
      # only a question is a turn that asked one, which is a different thing and
      # sometimes the right one.
      def self.trailing_offer?(body)
        sentences = body.to_s.strip.split(/(?<=[.!?])\s+/).reject(&:blank?)
        return false if sentences.length < 2

        sentences.last.match?(TRAILING_OFFER_RX)
      end

      # Deliberately does NOT try to decide whether this particular offer had to
      # be asked - that judgement is in the rule and the model has it. What the
      # arm is for is making the question get asked at all, once, on the turn
      # where it is still cheap. A false positive costs one round; the shape it
      # catches cost sixteen.
      TRAILING_OFFER_NUDGE = <<~TXT.freeze
        STOP. Your reply ends by offering to do something. Look at what you
        offered and answer one question: could you do it right now, without
        guessing at anything they haven't told you?

        If you could, DO IT in this turn and say what you did. By the time you
        could write the offer out you had already decided what the thing was,
        so the offer only costs them a message to say yes to something you were
        going to do anyway - and the next message after that is you doing it.

        Keep the question ONLY if one of these is true, and then ask it plainly
        rather than as an aside on the end:

        - It puts words in front of somebody who isn't in this conversation.
        - It needs an amount or a value you would be inventing.
        - There are genuinely two sensible readings and no favourite.

        If it is none of those, the offer is the tell that you already knew.

        Whatever you build, do not end this reply with another offer.
      TXT

      UNFILED_OFFER_NUDGE = <<~TXT.freeze
        STOP. You offered to write something down and then wrote nothing down,
        so the person has to ask a second time for the thing they already
        asked for.

        Do ONE of these now:
        - If it genuinely isn't something you can do, call `request_feature`.
          Calling it IS the offer: it files the row and leaves the receipt in
          one move, and there is nothing to get permission for.
        - If it IS doable after all, do that instead. Check `sigils`,
          `attuned_spells`, and `read_attunement_guide` before deciding you can't -
          most "I can't" is an argument you'd forgotten.

        Either way, the next reply says what you did, not what you could do.
      TXT

      NOTIFY_NUDGE = <<~TXT.freeze
        STOP. Nobody spoke to you. Something fired, and your reply is the whole
        notification - the only thing that reaches them. What you just wrote
        tells them there is nothing to hear, so the thing that fired never gets
        mentioned at all.

        Something firing exactly like an earlier one is a SECOND occurrence,
        not a repeat. Deploys finish again; recurring reminders come back around.

        Write the notification now: what just happened, in your voice.
      TXT

      # A self-initiated reply that decides the news is old. Two deploys
      # tripping one lookout produce identical seeds, so the model finds its own
      # announcement of the first in history and answers "already handled that
      # one just now" - which then goes out as the push.
      #
      # Only ever consulted on a self-initiated turn - answering a person with
      # "already did that" is often the honest reply.
      DISMISSAL_RX = /
        \b(?:
          already \s+ (?:handled|covered|sent|told|did|done|mentioned|passed|flagged|pinged|got) \b |
          nothing \s+ (?:new|else|more) \b |
          nothing \s+ (?:to|left \s+ to) \s+ (?:report|add|pass|tell|say) \b |
          no \s+ (?:new \s+)? (?:updates?|news) \b
        )
      /xi

      # A reply that is NOTHING BUT a pointer at output that was never rendered.
      # "Which reminders do I have set up?" answered with "Here's what you've
      # got." and no call - `list_reminders`' own description hands the model
      # that exact sentence as a lead-in, and the lead-in gets written instead
      # of the call being made.
      #
      # Anchored at both ends and allowing no clause break, so it only fires on a
      # reply that IS the pointer. "Here's the thing, I can't do that from here"
      # and "Here's what I'd do: skip it" both carry a real second clause and are
      # left alone.
      DANGLING_POINTER_RX = /
        \A
        (?:here(?:'|\u2019)?s | here\s+(?:is|are) | these\s+are | below\s+(?:is|are))
        \s+ [^,.:;!?]{0,60} [.:!]? \s*
        \z
      /xi

      # Does the reply actually open with a hello?
      #
      # Deliberately generous — a false "missing" costs one extra round, while
      # being strict about the wording would fight the instruction to vary it.
      # Leading emoji and punctuation are skipped; the stretched spellings the
      # tone profiles ask for (`Mooooorning!`, `Hellooooooo`, `Hiii`) all have to
      # pass, which is why every vowel here is repeatable.
      GREETING_OPENER_RX = /
        # Skip anything that isn't a letter rather than naming the categories:
        # a leading "☀️" is a symbol AND a variation selector, and listing the
        # parts of an emoji is a losing game.
        \A\P{L}*
        # "Well hello" is on Byte's own list of openers, so a short lead-in word
        # in front of the hello can't disqualify it.
        (?:(?:well|ah+|oh+|ok(?:ay)?)[\s,]+)?
        (?:
          # The dropped `g` matters more than it looks: a hello this misses is
          # one the fallback puts a SECOND hello in front of.
          #
          # The trailing lookahead is what stops the NOUN reading as the
          # greeting. A briefing opening "Morning's pretty light on your side"
          # satisfies it otherwise: `m+o+r+n+i+n+` takes "Mornin", `g+` takes the
          # "g", and nothing required the word to end there — so a briefing
          # with no hello in it kept the fallback from adding one. `\b` won't
          # do, since an apostrophe is already a word boundary. Only the
          # time-of-day arms need it: they're the ones that are ordinary
          # nouns, and "Happy Friday's here" should still count as a hello.
            (?:good\s+)? m+o+r+n+i+n+ (?:g+|['\u2019]) (?!['\u2019]?\w)
          | (?:good\s+)? (?:afternoon|evening|evenin['\u2019]|night) (?!['\u2019]?\w)
          | h+e+y+
          | h+i+\b
          | h+e+l+l+o+
          | howdy | howzit | greetings | welcome\s+back | ah+oy | yo\b
          | happy\s+\w+
        )
      /xi

      # Put the hello on, when the model didn't.
      #
      # This is the fifth attempt and the first one that isn't a request. Four
      # paragraphs of prompt, then a shorter directive, then the whether-to
      # judgement moved into Rails, then a corrective round that said STOP in
      # capitals — and briefings still opened "Light day on your side so far."
      # The corrective round can't be relied on either: it's one shot shared
      # with five other arms (nudge_for), so a briefing that trips any of them
      # first never gets asked, and a model that ignores it isn't asked twice.
      #
      # So the words come from the pet's own table (Familiar::VoiceLines) and are
      # simply put in front. The model still writes its own whenever it does —
      # this only fills a silence, and `unlike:` keeps it off the hello the last
      # briefing used.
      #
      # The line's mood is deliberately NOT applied. The model already chose a
      # face for this reply, and overwriting a deliberate expression to deliver
      # a hello is the wrong trade.
      # Run one repair and note it if it changed anything. See the stamp in
      # finalize_success for why this is worth recording.
      def repaired(name, body)
        after = yield(body)
        @repairs << name unless after == body
        after
      end

      def with_greeting(body)
        return body unless greeting_missing?(body)

        line = Familiar::VoiceLines.pick(
          @conversation.familiar_theme,
          Familiar::TodayBriefing.greeting_kind(@user),
          unlike: previous_briefing_body
        )
        return body if line[:text].blank?

        "#{line[:text]} #{body}"
      rescue StandardError => e
        # A missing hello is a worse briefing; a raised exception here is no
        # briefing at all.
        Rails.logger.warn("[Familiar::Oracle::Turn] greeting fallback failed: #{e.class}: #{e.message}")
        body
      end

      # A temperature already in the body, in any of the shapes one gets written
      # in. The figures themselves are in the check because the two most natural
      # ways to say this - "high of 93" and "93 out today" - carry neither a
      # degree sign nor the word.
      #
      # Deliberately generous: a stray number that happens to match a figure
      # suppresses the repair, and that is the safe direction. Putting a second
      # high on a briefing that already had one is worse than leaving a rare
      # miss for the prompt.
      TEMPERATURE_RX = /°|\bdegrees?\b/i

      def weather_missing?(body, figures)
        return true if body.blank?
        return false if body.match?(TEMPERATURE_RX)

        [figures[:high], figures[:low]].compact.none? { |t| body.match?(/(?<!\d)#{t}(?!\d)/) }
      end

      # Put the high and the low on, when the model didn't. See the note over
      # Familiar::TodayBriefing.weather_line for why this stopped being a request.
      def with_weather(body)
        return body unless today_briefing?
        return body if forecast_tabled?
        return body unless Familiar::TodayBriefing.weather_ordered?(@inbound.body.to_s)

        figures = seed_figures
        return body if figures.blank? || !weather_missing?(body, figures)

        line = Familiar::TodayBriefing.weather_line(figures)
        return body if line.blank?

        "#{body.rstrip}\n\n#{line}"
      rescue StandardError => e
        # Missing weather is a worse briefing; a raise here is no briefing.
        Rails.logger.warn(
          "[Familiar::Oracle::Turn] weather fallback failed: #{e.class}: #{e.message}",
        )
        body
      end

      # A high or a low that's in the briefing and is the WRONG NUMBER.
      #
      # `with_weather` above only fires when there is no temperature in the
      # body at all, so a line with the right shape and a wrong figure walks
      # straight through it. Given a seed reading "currently 70°F ... high 93°F
      # / low 69°F", a briefing can write "High of 93°F today, low of 70°F" -
      # printing the CURRENT temperature as the low, which is
      # the one confusion the three figures sitting together invite. The
      # readback at the end of the seed names this exact line ("The high and
      # the low are in it") and it still went out wrong.
      #
      # The number is corrected in place rather than a second weather sentence
      # appended, which is what `with_weather` would have done: two lines of
      # figures disagreeing with each other is worse than the one that was
      # wrong, because now neither can be trusted.
      #
      # Deliberately narrow. It only touches digits immediately governed by the
      # word `high` or `low`, so a temperature quoted anywhere else in the
      # message is left alone, and it does nothing at all when the figure is
      # already right.
      #
      # The trailing `(?!s)` is what keeps "in the low 70s" out of it. That is
      # a BAND, not the day's low, and rewriting it to "low 69s" would turn a
      # true sentence into a broken one - the one way a repair like this can
      # cost more than the miss it fixes.
      HIGH_FIGURE_RX = /\b(high)(\s+(?:of|at|around|near|about)\s+|\s+)(\d{1,3})(?!\d|s)/i
      LOW_FIGURE_RX  = /\b(low)(\s+(?:of|at|around|near|about)\s+|\s+)(\d{1,3})(?!\d|s)/i

      def with_corrected_temperatures(body)
        return body unless today_briefing?
        return body unless Familiar::TodayBriefing.weather_ordered?(@inbound.body.to_s)
        return body if body.blank?

        figures = seed_figures
        return body if figures.blank?

        body = correct_figure(body, HIGH_FIGURE_RX, figures[:high])
        correct_figure(body, LOW_FIGURE_RX, figures[:low])
      rescue StandardError => e
        Rails.logger.warn("[Familiar::Oracle::Turn] temperature correction failed: #{e.class}: #{e.message}")
        body
      end

      # The figures the SEED carried, and a fresh forecast only when it carried
      # none.
      #
      # This used to call WeatherService.today_figures here, which is a second
      # forecast read minutes after the one Familiar::BriefingFacts built the seed
      # from. When the forecast ticks a degree in between, the seed says "low
      # 54°F", the briefing faithfully writes 54, and the repair "corrects" it
      # to 55 - the only day the seed and the briefing disagree is the one day
      # a second read would fire.
      #
      # The repair is still worth having (a briefing will print the CURRENT
      # temperature as the day's low), but its job is holding the draft to the
      # seed. A seed the turn was told is the whole of it, argued with by a
      # later read of the same service, is the repair manufacturing the
      # disagreement it exists to catch.
      #
      # Every reader of today's figures comes through here for that reason -
      # the correction, the fallback that puts a missing high on, and the
      # dropped-fact check that sends the draft back for one.
      def seed_figures
        seeded = briefing_facts[:weather]
        return seeded if seeded.is_a?(Hash) && (seeded[:high].present? || seeded[:low].present?)

        WeatherService.today_figures(user: @user)
      end

      # The week's outlook the SEED carried, and nothing when it carried none.
      #
      # No live fallback, which is the difference from `seed_figures` above. A
      # forecast that has ticked since the seed was built is not a fact this
      # turn was given: the briefing said "rain Tuesday and Wednesday" because
      # that is what it was handed, and a repair reading a fresher outlook
      # appends "Rain Tue, Wed & Thu, windy Sun" underneath it - one message
      # saying the week two ways and disagreeing with itself.
      #
      # The two reads straddle the hourly cache write by construction: the
      # briefing fires on the hour and Weather Refresh runs on the hour, so the
      # seed and a repair nine seconds later are on opposite sides of it most
      # mornings that the forecast moves at all.
      #
      # Blank means the week was calm when the day was gathered, and a repair
      # may only ever restore something the briefing was handed - see
      # briefing_alpine_week, which is the same rule reached by the same road.
      def seed_week_outlook
        briefing_facts.dig(:weather, :week)
      end

      def correct_figure(body, regexp, actual)
        return body if actual.blank?

        body.gsub(regexp) { |match|
          said = Regexp.last_match(3)
          said.to_i == actual.to_i ? match : "#{Regexp.last_match(1)}#{Regexp.last_match(2)}#{actual}"
        }
      end

      # The week's flagged days the briefing was handed and didn't say.
      #
      # See Familiar::TodayBriefing.week_line. The half of the weather rule that
      # had no fallback, and it went out missing from all three briefings on a
      # day carrying three 99-100% days.
      def with_week_weather(body)
        return body unless today_briefing?
        return body if forecast_tabled?

        outlook = seed_week_outlook
        days    = Familiar::TodayBriefing.flagged_days(outlook)
        return body if Familiar::TodayBriefing.week_said?(body, days, today: Familiar::Day.now(@user).to_date)

        line = Familiar::TodayBriefing.week_line(outlook)
        return body if line.blank?

        # Anything the draft claimed about the week is known wrong by here, and
        # it goes before the true line lands under it. See without_calm_week.
        body = Familiar::TodayBriefing.without_calm_week(body, days)
        "#{body.rstrip}\n\n#{line}"
      rescue StandardError => e
        Rails.logger.warn("[Familiar::Oracle::Turn] week weather fallback failed: #{e.class}: #{e.message}")
        body
      end

      # Today's Alpine rain hours the briefing was handed and didn't give.
      #
      # See Familiar::TodayBriefing.rain_hours_line. The third piece of the same
      # weather rule to need a fallback, and the one whose instruction in the
      # seed is the most literal of the three.
      #
      # Sourced from the seed - see briefing_rain_windows. It was gated
      # `@user&.me?` once, then ungated in Aug when the old seed builder put
      # `plunge_block` into every companion's prompt, which was correct at the
      # time. `BriefingFacts` replaced that builder with a per-user gate and the
      # repair never got one back.
      def with_rain_hours(body)
        return body unless today_briefing?
        return body if forecast_tabled?

        # Only what went missing, so a briefing that gave three of four windows
        # gets the fourth back rather than all four read at it again.
        missing = Familiar::TodayBriefing.rain_hours_missing(body, briefing_rain_windows)
        return body if missing.empty?

        line = Familiar::TodayBriefing.rain_hours_line(missing)
        return body if line.blank?

        "#{body.rstrip}\n\n#{line}"
      rescue StandardError => e
        Rails.logger.warn("[Familiar::Oracle::Turn] rain hours fallback failed: #{e.class}: #{e.message}")
        body
      end

      # The odds on Alpine's week, which the briefing named the days of and
      # gave the figures for.
      #
      # See Familiar::TodayBriefing.week_odds_line. The fourth piece of the same
      # weather rule to need a fallback, and the only one where the silence
      # doesn't read as a silence: a day list with the numbers taken out is a
      # complete-looking sentence, so nothing downstream - not the reader, not
      # the flourish trim - has a reason to doubt it.
      #
      # Sourced from the seed, for the reason briefing_alpine_week gives.
      def with_alpine_week_odds(body)
        return body unless today_briefing?
        return body if forecast_tabled?

        missing = Familiar::TodayBriefing.week_odds_missing(body, briefing_alpine_week)
        hours   = Familiar::TodayBriefing.week_hours_missing(body, briefing_alpine_week)

        # Written in where the day is already on the page, appended only for a
        # day the briefing never raised. The home week's days are held back from
        # the in-place half - see with_week_odds_written_in.
        body, missing = Familiar::TodayBriefing.with_week_odds_written_in(
          body,
          missing,
          avoid: Familiar::TodayBriefing.flagged_days(seed_week_outlook),
        )

        line = Familiar::TodayBriefing.week_odds_line(missing, hours)
        return body if line.blank?

        "#{body.rstrip}\n\n#{line}"
      rescue StandardError => e
        Rails.logger.warn("[Familiar::Oracle::Turn] alpine week odds fallback failed: #{e.class}: #{e.message}")
        body
      end

      # Chores, mentioned in order to say there aren't any.
      #
      # `today_briefing.rb` is explicit: "Naming none of them is a perfectly
      # good briefing. If the list is empty, default to leaving the subject out
      # entirely: no count, no note that nothing is sitting there, no
      # reassurance that it's quiet." Briefings end on a sentence doing exactly
      # that anyway, morning after morning.
      #
      # Only when the list really was empty, so this can never delete a true
      # count, and only the one sentence. What's left is the briefing the rule
      # asked for, which is the same briefing with the subject not raised.
      # A whole sentence, not a phrase inside one - the opposite call from
      # BRIEFING_CLAIM_RX above, and for the opposite reason. There, cutting the
      # sentence would have eaten a real briefing wrapped around the claim.
      # Here the sentence IS the thing: there is no other content in "nothing on
      # chores", and lifting the phrase out would leave a stump behind.
      #
      # Three conditions, all of them narrowing. It names chores, it says there
      # are none, and it carries no conjunction - because a sentence that joins
      # the absence to something else has that something else in it, and the
      # safe direction here is leaving a sentence in.
      CHORE_SUBJECT_RX = /\b(?:chores?|to-?dos?)\b/i
      NOTHING_DUE_RX   = /\b(?:nothing|none|nothing\u2019s|nothings|no|nada|empty|clear|zero|not\s+a\s+(?:thing|one))\b/i
      CONJUNCTION_RX   = /\b(?:and|but|though|although|however|except|plus|while)\b/i
      MAX_NOTE_CHARS   = 90

      def empty_chore_note?(sentence)
        sentence.length <= MAX_NOTE_CHARS &&
          sentence.match?(CHORE_SUBJECT_RX) &&
          sentence.match?(NOTHING_DUE_RX) &&
          !sentence.match?(CONJUNCTION_RX)
      end

      def without_empty_chore_note(body)
        return body unless today_briefing?
        return body unless Array(briefing_facts[:jobs]).empty?

        kept = []
        # The capture group keeps the separators in the list, so the paragraph
        # breaks around a dropped sentence survive - the whitespace that led
        # INTO it leaves with it, and the one after it stays where it was.
        body.split(/((?<=[.!?])\s+)/).each { |part|
          empty_chore_note?(part) ? kept.pop : kept << part
        }
        kept.join.strip.presence || body
      rescue StandardError => e
        Rails.logger.warn("[Familiar::Oracle::Turn] empty-chore-note strip failed: #{e.class}: #{e.message}")
        body
      end

      # The wire format of a FIRED reminder, written out inside a reply.
      #
      # A warm reply can come back with "Reminder: <text>" written underneath
      # it off a single call with no tools, hours before the real reminder is
      # due to fire. The wording is not even the record's, so it was
      # written rather than echoed.
      #
      # A real one is `deliver_plain`'s, from ReminderFirer and LookoutMatcher,
      # and it is always its OWN message carrying `source: reminder` metadata.
      # It is never part of a reply, so this prefix inside one is never right.
      # Nothing lands off it directly - `answering_reminder` keys on the
      # metadata, not the text - but reminder text sitting loose in the
      # transcript is what moves the wrong row. See the comment above
      # `answering_reminder`.
      LEAKED_REMINDER_RX = /^[ \t]*Reminder:[ \t].*$\n?/

      def without_leaked_reminder(body)
        text = body.to_s
        return text unless text.match?(LEAKED_REMINDER_RX)

        Rails.logger.info("[Familiar::Oracle::Turn] dropped a written-out reminder line")
        # Blank is allowed to stand: a reply that was ONLY a reminder it never
        # fired has nothing left worth sending, and the empty-body path below
        # puts something honest in its place.
        text.gsub(LEAKED_REMINDER_RX, "").strip
      rescue StandardError => e
        Rails.logger.warn("[Familiar::Oracle::Turn] leaked-reminder strip failed: #{e.class}: #{e.message}")
        body
      end

      # Departure times the briefing was handed and didn't say.
      #
      # See Familiar::TodayBriefing.leave_line for the miss and the reasoning. This
      # is the with_weather shape: read what the model was SHOWN, check the
      # figure against what it wrote, and put the figure on when it isn't there.
      #
      # Only items it NAMED. An item the briefing chose to leave out is a
      # judgement it's allowed to make, and appending a departure time for
      # something never mentioned would raise it in the worst possible way -
      # a clock time with no idea what it belongs to.
      def with_leave_times(body)
        return body unless today_briefing?

        missed = unsaid_departures(body)
        return body if missed.empty?

        line = Familiar::TodayBriefing.leave_line(missed)
        return body if line.blank?

        "#{body.rstrip}\n\n#{line}"
      rescue StandardError => e
        Rails.logger.warn("[Familiar::Oracle::Turn] leave-time fallback failed: #{e.class}: #{e.message}")
        body
      end

      # What the seed handed over, off the seed message itself. This used to be
      # `served_context` - whatever the model happened to fetch - and a briefing
      # turn is offered no lookup at all now, so there is nothing to have
      # fetched. Familiar::TodayBriefing.deliver! stamps it.
      # Every piece of lore the prompt actually carried, which on a briefing is NOT the
      # `carried` set: Familiar::Personality#for drops `situation_block` for a
      # briefing and ships `lore_block` regardless, so the block being
      # subtracted has to be the block being sent. Feeding this the `carried`
      # rows alone left the guard blind to the one kind of lore that reaches a
      # briefing at all, and a preference-kind note about somebody's cycle came
      # back out of one unprompted.
      #
      # Read once per turn and only on a briefing, where it is used.
      def prompt_lore
        @prompt_lore ||= (
          scope = Lore.where(user: @user)
          (scope.carried.to_a + scope.always_loaded.to_a + withheld_stash).uniq rescue []
        )
      end

      # The stash rows the prompt deliberately DIDN'T carry.
      #
      # `BriefingFacts::STASH_SPACING` holds a thought back for three days after
      # it was floated, and the seed is then silent about it - `stash: []`, no ON
      # THEIR MIND section, no rule asking for one. The model said it anyway, off
      # the previous briefing sitting in the scrollback as an assistant turn:
      # Eve's fridge thought reached her on four consecutive mornings (7168,
      # 7245/7329, 7410), the last three of them with the spacing working
      # perfectly, and 7410's "Hope the fridge mission is feeling a bit more
      # tamed now" is 7329's "Hope the fridge mission feels a bit lighter today"
      # with the adjectives moved around.
      #
      # So it is the WITHHELD rows, not the live ones. Eve has 37 live stash
      # rows, and pooling those at the one-word bar `heavy` uses cuts 38% of
      # every sentence she has been sent - "food", "need", "water", "check" and
      # "lunch" are all in there, and they are also just briefing vocabulary.
      # The warm set is one row, and it is the one row that has something to
      # hide. Measured over her last 20 briefings: 63 sentences, one cut, and
      # the cut is 7410.
      #
      # The window is the stash's own spacing (`BriefingFacts.stash_spacing`,
      # off their `[stashed]` line), so changing it changes both together.
      def withheld_stash
        return [] unless today_briefing?

        Lore.kind_stash.live.where(user: @user).where(
          surfaced_at: (Time.current - Familiar::BriefingFacts.stash_spacing(@user))..,
        ).to_a
      end

      def message_before_inbound
        @message_before_inbound ||= (
          @conversation.messages.where(id: ...@inbound.id).order(id: :desc).first
        )
      end

      def briefing_facts
        @briefing_facts ||= (
          meta = @inbound.metadata
          (meta["briefing"] if meta.is_a?(Hash)).to_h.deep_symbolize_keys
        )
      end

      # Items on today the draft never named.
      #
      # This is the hole the four dropped briefings went through. The check
      # above it had exactly four subjects - the high, the week, Alpine's hours,
      # and a leave-by for an item ALREADY NAMED - so a draft naming none of
      # nine jobs and none of four events satisfied every one of them, and the
      # only thing that could ever have forced a retry was a missing
      # temperature - so a draft retries three and four times on the weather
      # while a named meeting sits unmentioned in the seed.
      #
      # Per item rather than "named none of them", because the seed asks for
      # each by name - "the name is the part they couldn't have guessed" - and
      # an appointment is not a thing a briefing gets to summarize.
      def unnamed_agenda(body)
        Array(briefing_facts[:today]).select { |i| i.is_a?(::Hash) && !named_in?(body, i) }
      end

      # The same, for COMING UP, and it was the hole this check had.
      #
      # Nothing read `facts[:week]`, so a draft that named every item on today
      # and dropped the week section whole passed clean and went out first try.
      # Morning after morning the week collapsed into the weather paragraph and
      # the only item that survived was the one that was weather-adjacent, with
      # named events sitting in every seed and in none of the briefings - and
      # the draft going out on `calls: 1` with no second attempt.
      #
      # The seed prose was rewritten once to fix it ("every one of them reaches
      # them") and lost twice more. A rule that loses is a rule that needs a
      # check behind it.
      #
      # Per item, like today's, and safe to be: `facts[:week]` is already
      # `upcoming_notable`, so everything in it is meant to be said - see the
      # week's own no-second-cap rule.
      def unnamed_week(body)
        Array(briefing_facts[:week]).select { |i| i.is_a?(::Hash) && !week_named_in?(body, i) }
      end

      # Reminders due today that the draft never named, by their words or their
      # time. A Today with nothing on the agenda and one reminder due had nothing
      # else to fail on, so a draft talking about the thread's own earlier
      # messages instead went out first try with the reminder unsaid.
      def unnamed_due(body)
        Array(briefing_facts[:due]).select { |reminder|
          reminder.is_a?(::Hash) && !named_in?(body, {
            title: due_title(reminder),
            time:  Familiar::SeedItem.clock_time(Familiar::BriefingFacts.due_time(reminder)),
          })
        }
      end

      # Without its closing punctuation, since the name test is a substring and
      # a reminder written as a sentence ends in a period the prose won't.
      def due_title(reminder)
        reminder[:body].to_s.strip.sub(/[.!?]+\z/, "")
      end

      # A week item is its DAY and its title together, where an item on today is
      # only its title.
      #
      # The same appointment can sit on two days - a 9am IT visit this morning
      # and another next Saturday - and `named_in?` matches on either the title
      # or the time, so naming this morning's satisfied the check for both and
      # the Saturday one went out of the week silently.
      #
      # A label with no weekday in it reads as said. `day_label` writes
      # "tomorrow", "Saturday", "next Saturday" or "Sat 9/26", and the last of
      # those has no word a briefing is obliged to use - demanding one would
      # send every draft round again over wording it was never given.
      def week_named_in?(body, item)
        named_in?(body, item) && day_said?(body, item[:day])
      end

      DAY_WORDS = /\b(today|tomorrow|monday|tuesday|wednesday|thursday|friday|saturday|sunday)\b/i

      def day_said?(body, day)
        word = day.to_s[DAY_WORDS]
        word.blank? || body.match?(/\b#{Regexp.escape(word)}/i)
      end

      # Somebody else's appointment, handed to the reader as their own.
      #
      # A briefing opened "You've got the 1pm meeting with <partner>, then
      # <her other thing> at 6pm" off a seed carrying both items as
      # `mine: false` with her named as the owner. The first is hers with her
      # demoted to a guest at it; the second drops her altogether. The reader
      # had nothing of his own that day, so the whole message was another
      # person's afternoon handed over to plan around.
      #
      # The data and the seed were both right - the flag, the owner, the
      # `:partner` rule, and a line rendered "1pm · <owner>: <title>". Only the
      # prose was wrong, which is why this is a check rather than a reworded
      # rule.
      #
      # It sits beside `unnamed_agenda` and `unnamed_week`, which ask whether
      # the item was NAMED. Both of these were.
      def unowned_items(body)
        rows = Array(briefing_facts[:today]) + Array(briefing_facts[:week])
        rows.select { |item|
          item.is_a?(::Hash) && item[:mine] == false && item[:owner].present? &&
            named_in?(body, item) && !owned_in?(body, item)
        }
      end

      # CLAUSES, not sentences, and that is the whole of it: one sentence
      # carried both items and named the owner once, in the half belonging to
      # the other one. A sentence-wide test reads that as two attributions and
      # it is none.
      CLAUSE_SPLIT = /(?<=[.!?])\s+|,|;|\bthen\b|\band\b/i

      def owned_in?(body, item)
        named = body.split(CLAUSE_SPLIT).map(&:strip).compact_blank
        named = named.select { |clause| clause_names?(clause, item) }
        # Split across a clause break rather than sitting in one - nothing to
        # say about it, and the conservative answer is the quiet one.
        return true if named.empty?

        named.any? { |clause| subject_of?(clause, item[:owner].to_s, body) }
      end

      # Half the title's words, or the item's own clock time - the same give
      # `named_in?` takes, and for the same reason: a briefing writes "chai
      # pickup" for "Pick up chai from LOC".
      def clause_names?(clause, item)
        return true if time_said?(clause, item[:time])

        words = Familiar::Flourish.significant(item[:title])
        return false if words.empty?

        said = Familiar::Flourish.significant(clause).to_set
        words.count { |word| said.include?(word) } >= (words.length / 2.0)
      end

      # Named as whose it is, rather than as who else is going.
      #
      # "with <owner>" is the one construction that makes them a companion at
      # the reader's own appointment, which is exactly the misreading. Every
      # way a briefing has actually said it right - "<owner>'s yoga", "<owner>
      # has the 9am", "a hair trim for <owner>" - leaves the name standing once
      # the companion phrase is taken out.
      def subject_of?(clause, owner, body)
        return false if owner.blank?
        return true if carried_over?(clause, owner, body)
        return false unless clause.match?(/\b#{Regexp.escape(owner)}\b/i)

        clause.gsub(/\bwith\s+#{Regexp.escape(owner)}\b/i, " ").match?(/\b#{Regexp.escape(owner)}\b/i)
      end

      # "her 6pm thing", once a sentence already said whose it is.
      #
      # A second item belonging to the same person gets a pronoun from anybody
      # telling it naturally, and demanding the name in every clause would send
      # a correct draft round again. It gives up nothing on the failure this
      # exists for: the clause that dropped the owner carried no possessive at
      # all, only "then".
      POSSESSIVE_RX = /\b(?:her|his|their)\b/i

      def carried_over?(clause, owner, body)
        clause.match?(POSSESSIVE_RX) && body.match?(/\b#{Regexp.escape(owner)}\b/i)
      end

      # Jobs are the opposite case and get counted as a whole: they ARE meant to
      # be summarized, so five bin rows becoming "it's trash day" is the rule
      # working (Familiar::TodayBriefing::WRITING_RULES[:jobs]) and naming each one
      # would be the failure. What can't be right is a day with jobs in it whose
      # briefing touches none of them.
      #
      # Matched on the words rather than the rows, since a job reaches a
      # sentence conjugated - "Fold Laundry" arrives as "fold the laundry" - and
      # the group word is what a summarized one leaves behind.
      #
      # Nothing said at all stays the one blanket line, and the day that lost
      # all eleven of its chores is why: that is answered by summarizing them,
      # not by eleven sentences.
      #
      # Once SOMETHING was said it is counted per group, because one group's
      # words used to answer for every other group's. Rocco's trash-day
      # briefing spelled out all three trash chores and never said recycling -
      # the other half of the same day - and "trash" cleared the whole check;
      # Chelsea's, off the same facts, said both. A group is the unit the
      # summarizing rule works in, so it is the unit this counts in; a lone
      # ungrouped chore is NOT counted this way, being the one thing a
      # summarized day is allowed to leave behind.
      def dropped_jobs(body)
        rows    = job_rows
        buckets = job_word_buckets(rows)
        return [] if buckets.empty?

        every = buckets.values.flatten
        return ["the jobs on today"] if every.none? { |word| job_word_said?(body, word) }

        groups = rows.filter_map { |row| row[:group].presence }.uniq
        distinct_job_words(buckets).slice(*groups).filter_map { |group, words|
          "the #{group} jobs" if words.none? { |word| job_word_said?(body, word) }
        }
      end

      # Only ever when the thought was actually FLOATED. Leaving it out is legal -
      # the rule asks for it "occasionally, and not most days" - so an arm that
      # fired on a briefing which correctly skipped it would turn a rare mention
      # into a daily one, and the nudge would be asking for the age of something
      # the briefing was right not to raise.
      #
      # The thought itself needs no arm: it came through on all six of the
      # briefings that lost the bracket, and Familiar::StashClaim already cuts a
      # float that reaches for the thought and names none of it.
      def stash_age_dropped?(body)
        idea = Familiar::BriefingFacts.stash_floated(briefing_facts).first
        return false if idea.blank?
        return false unless Familiar::StashClaim.named?(body, briefing_facts)

        !Familiar::TodayBriefing.stash_age_said?(body, idea)
      end

      def job_rows
        Array(briefing_facts[:jobs]).select { |row| row.is_a?(::Hash) }
      end

      def job_word_said?(body, word)
        body.match?(/\b#{Regexp.escape(word)}/i)
      end

      # Four letters and up, so "the", "out" and "and" don't make every draft
      # look like it mentioned the jobs. One bucket per group, and one for each
      # chore that belongs to no group.
      def job_word_buckets(rows)
        buckets = rows.group_by { |row| row[:group].presence || row[:name].to_s }
        buckets.transform_values { |members|
          members.flat_map { |row|
            [row[:group], row[:name]].compact_blank.join(" ").scan(/[[:alpha:]]{4,}/)
          }.uniq
        }
      end

      # A word two buckets share cannot tell them apart, and one of them being
      # said answered for both: "Gather trash" and "Gather recycling" each
      # leave "Gather", so the briefing that spelled out the trash and lost the
      # recycling still had a recycling word in it. A group left with no word of
      # its own drops out of the check rather than counting as said, since
      # nothing in the body could settle it either way - across a month of
      # briefings that has not happened once.
      def distinct_job_words(buckets)
        counts = buckets.values.flatten.tally
        pruned = buckets.transform_values { |words| words.select { |word| counts[word] == 1 } }
        pruned.reject { |_key, words| words.empty? }
      end

      def unsaid_departures(body)
        items = briefing_facts[:today]
        return [] unless items.is_a?(Array)

        items.select { |i|
          i.is_a?(::Hash) && i[:leave_by].present? && named_in?(body, i) &&
            !body.include?(i[:leave_by].to_s.sub(/\s*[ap]\.?m\.?\z/i, "").strip)
        }
      end

      # See Familiar::SeedItem.
      def named_in?(body, item)
        Familiar::SeedItem.named_in?(body, item)
      end

      def time_said?(body, time)
        Familiar::SeedItem.time_said?(body, time)
      end

      # What get_context actually served this turn, or nothing if it was never
      # called. Never builds the context itself: a turn that didn't look has
      # nothing to be checked against, and paying for the whole of it at the end
      # of every briefing to find that out would be the expensive way to learn it.
      def served_context
        read_talents[ContextTalent::NAME].served
      rescue StandardError
        {}
      end

      # What this thread was told last time, so the same opener doesn't land two
      # mornings running.
      def previous_briefing_body
        @conversation.messages
          .where(direction: :inbound)
          .where("messages.metadata ->> 'self_initiated' = 'true'")
          .where.not(id: @reply.id)
          .order(id: :desc)
          .limit(1)
          .pick(:body)
      end

      # A briefing that announces itself instead of being itself.
      #
      # "Hiii! Your Today is ready ✨" is not a briefing, it's a claim that one
      # happened — and nothing else is coming, so the person is left with a
      # receipt for a message that was never written. It shows up two ways: the
      # `today_briefing` talent used to be callable from the briefing turn, and once
      # one reply lands like this it sits in history teaching every briefing
      # after it.
      #
      # Both halves are shut now - the turn is offered no tools and is built
      # from the seed alone - and this stays because it is cheap and because the
      # repair is what proved the talent was the cause the first time.
      #
      # A REPAIR, in the same spirit as with_greeting: the claim is cut and
      # whatever real briefing followed it stands. Only when nothing is left does
      # this report — that's a briefing that never got written, and it should be
      # loud rather than silently empty.
      # Matches the CLAIM, not the sentence around it. An earlier cut anchored
      # to the start of a line and "Hiii! Your Today is ready" walked straight
      # past it; taking the whole sentence instead would have eaten the real
      # briefing in "…went out 💛 Dentist at 2".
      #
      # The state word has to follow the noun almost immediately — only a
      # linking verb between them — so "Today the bins go out" is left alone
      # while "Your Today briefing went out" is not.
      BRIEFING_CLAIM_RX = /
        (?:\b(?:your|the)\s+)?
        (?:today(?:'s|\u2019s)?(?:\s+briefing)?|briefing|rundown)\s*
        (?:is|was|has|just)?\s*(?:already\s+)?
        (?:ready|up(?:\s+now)?|out(?:\s+now)?|sent|posted|delivered|
           coming(?:\s+up)?|on\s+its\s+way|went\s+out|popped\s+in)
        \b[!.?]*\s*[✨💛💙🌟🎉]*\s*
      /xi

      # Below this, what survived the strip is a greeting and nothing else — so
      # the "briefing" was only ever the claim.
      MIN_BRIEFING_CHARS = 25

      # `report: false` for the speculative pass `delivered_text` makes - the same
      # briefing would otherwise be reported twice for one turn.
      def without_briefing_claim(body, report: true)
        return body unless today_briefing?

        stripped = body.to_s.gsub(BRIEFING_CLAIM_RX, "").squeeze(" ").strip
        return body if stripped == body.to_s.strip

        if report && stripped.length < MIN_BRIEFING_CHARS
          # Nothing was written. Report loudly rather than shipping either the
          # lie or an empty message — what's left is a bare hello, which is
          # useless but at least true.
          Familiar::Errors.report(
            section:   "turn.briefing_claim",
            exception: RuntimeError.new("Today briefing was only a claim that it had been sent"),
            user:      @user,
            extra:     { conversation_id: @conversation.id, body: body.to_s.truncate(200) },
          )
        end

        stripped
      rescue StandardError => e
        Rails.logger.warn("[Familiar::Oracle::Turn] briefing claim strip failed: #{e.class}: #{e.message}")
        body
      end

      # A briefing sets nothing up: it is offered no talent that could, and
      # nothing follows it. So a sentence in one saying a reminder, timer or
      # lookout is being set, or has been, is never true, and it is the kind that
      # matters most - they skip setting their own because they were told it was
      # done. The whole sentence goes, since its "so it reaches you at 7" half
      # is the same claim.
      BRIEFING_SETUP_RX = /
        \bi(?:(?:'|\u2019)(?:m|ll|ve)|\s+(?:am|will|have))?\s+
        (?:just\s+|also\s+|already\s+|now\s+)?
        (?:set(?:ting)?|add(?:ed|ing)|schedul(?:ed|ing)|put(?:ting)?|pop(?:ped|ping))\s+
        (?:up\s+|in\s+)?(?:you\s+)?(?:an?\s+|another\s+|one\s+)?(?:\w+\s+)?
        (?:reminders?|nudges?|timers?|lookouts?|alarms?)\b
      /xi

      def without_briefing_setup(body)
        return body unless today_briefing?

        lines = body.to_s.split("\n", -1).map { |line|
          sentences = line.split(/(?<=[.!?])\s+/)
          kept = sentences.grep_v(BRIEFING_SETUP_RX)
          kept.length == sentences.length ? line : kept.join(" ")
        }
        lines.join("\n")
      rescue StandardError => e
        Rails.logger.warn("[Familiar::Oracle::Turn] briefing setup strip failed: #{e.class}: #{e.message}")
        body
      end

      # The clock line at the top of the prompt, copied out as an opener: "Mon
      # 2026-12-28 at 8am, Rocco." The name after it goes too, since on its own
      # it is a fragment, and the greeting repair puts a real hello in front.
      BRIEFING_STAMP_RX = /
        \A\s*(?:(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun)[a-z]*,?\s+)?\d{4}-\d{2}-\d{2}
        (?:,?\s+(?:at\s+)?\d{1,2}(?::\d{2})?\s*[ap]m)?(?:\s+[A-Z]{2,4}T)?
        (?:,\s*\p{Lu}\p{L}*)?\s*[.!,]?[ \t]*
      /x

      # A line that is nothing but a bold label: "**Today's on your plate:**".
      # It turns a catch-up into a form, and the lines under it read the same
      # without it.
      BRIEFING_HEADING_RX = /^[ \t]*\*\*[^*\n]+(?::\*\*|\*\*:)[ \t]*\n?/

      def without_briefing_form(body)
        return body unless today_briefing?

        text = body.to_s.sub(BRIEFING_STAMP_RX, "").gsub(BRIEFING_HEADING_RX, "")
        text.gsub(/\n{3,}/, "\n\n").strip
      rescue StandardError => e
        Rails.logger.warn("[Familiar::Oracle::Turn] briefing form strip failed: #{e.class}: #{e.message}")
        body
      end

      # Only on a briefing that was ORDERED to greet. Familiar::TodayBriefing
      # decides that from the thread, and when it decides not to, a reply with no
      # hello is exactly right — so this must never fire on that half.
      def greeting_missing?(body)
        return false unless today_briefing?
        return false if body.strip.empty?
        return false unless Familiar::TodayBriefing.greeting_ordered?(@inbound.body.to_s)

        !body.sub(STRAY_MARKER_RX, "").match?(GREETING_OPENER_RX)
      end

      # They are telling Familiar it didn't do the thing it said it did.
      #
      # Four times over two days, and the answer was written without looking
      # every time. "Oh you didn't do anything" gets "Ahh, nope, I did." off
      # nothing. "That's not correct, that's the laundry button being pressed"
      # gets "I've got a watch on the dryer stop call already" when the lookout
      # really is on the button. And a dispute that is simply WRONG - the refile
      # had happened - is agreed with anyway, with a reason invented that
      # contradicts the turn's own receipt.
      #
      # Note which way those cut: two arguments and two capitulations. The
      # error isn't a leaning, it's answering the question at all without the
      # one thing that settles it. Both `personality.rb` and the get_context
      # description already say to read `recent_actions` the moment this
      # happens, and it keeps happening anyway. So the check stops being
      # something the model elects to do.
      #
      # Reads the REQUEST, like COMMAND_REQUEST_RX and for the same reason: the
      # reply can be worded any number of ways, but a person disputing an
      # action says so in a small handful of shapes.
      DISPUTED_ACTION_RX = /
          \byou\s+(?:didn(?:'|\u2019)?t|did\s+not|never)\s+(?:actually\s+|really\s+|even\s+)?\w+
        | \bi\s+don(?:'|\u2019)?t\s+think\s+you\s+(?:actually\s+|really\s+|ever\s+)?\w+
        | \b(?:that(?:'|\u2019)?s|this\s+is|you(?:'|\u2019)?re)\s+(?:a\s+)?(?:lie|lying|made\s+up)\b
        | \bnothing\s+(?:actually\s+)?(?:ran|happened|got\s+done)\b
        | \bdid\s+you\s+(?:actually|really|even)\b
        | \byou\s+just\s+(?:copied|repeated|re-?said)\b
        | \bwithout\s+(?:actually\s+)?(?:running|doing|calling|sending)\b
        # A correction arrives at the FRONT of the message or not at all, so
        # anchoring keeps this off an ordinary sentence that happens to contain
        # the words.
        #
        # The determiner is not optional decoration. "That's not THE correct
        # company" puts one word between `not` and `correct`; without the
        # alternation no nudge goes out, the model answers from memory, says
        # nothing ran, and `retract_false_claim!` agrees with it while the row
        # it just wrote sits in the database.
        | \A\s*(?:no,?\s+|um,?\s+)?that(?:'|\u2019)?s\s+not\s+(?:the\s+|an?\s+|my\s+)?(?:correct|right|true|what)\b
      /xi

      # Never on a self-initiated turn: nobody spoke, so there is no dispute to
      # answer. A turn that already read `recent_actions` has done the thing
      # this would ask for.
      # Familiar asked something, they answered, and the reply took the answer in
      # without doing anything with it - no call of any kind, no question back.
      # Reading counts: an answer to "which list?" is used by showing the list.
      # An acknowledgment on that turn reports something that never happened.
      def answer_unheeded?(body)
        return false if @called || @acted || @asked_choice || @later.any? || question_answered.nil?
        return false if body.strip.match?(ASKED_RX) || body.match?(DENIAL_RX)

        !@inbound.body.to_s.strip.match?(DECLINED_RX)
      end

      def disputed_action?
        return false if self_initiated?
        return false if @read_actions

        @inbound.body.to_s.match?(DISPUTED_ACTION_RX)
      end

      # No sentence of Familiar's own is written out here, and that is not a style
      # note. This nudge used to quote one - a ready-made concession for the
      # "it isn't there" branch, with `then do it` as the two words after it.
      # What comes back is a paraphrase of the quote and a question asking what
      # the ritual was supposed to do: the quote used, the instruction behind
      # it dropped. Same failure as the camera line in `check_weather`, in a
      # surface nobody had swept. See feedback_no_sample_replies_in_prompts.
      # Their message ends a reply that asked them something, and only reads as
      # an aside when the question is forgotten.
      ASKED_RX = /\?["'\u201d)*_]*\z/

      # An answer that means nothing should happen, which a short acknowledgment
      # is the right reply to.
      DECLINED_RX = /\A(?:no|nope|nah|never\s*mind|nvm|not\s+now|skip(?:\s+it)?|forget\s+it|cancel|don'?t)\b/i

      ANSWER_UNHEEDED_NUDGE = <<~TXT.freeze
        STOP. Your last message asked them a question, and this message is their
        answer to it. You acknowledged it without doing anything, so nothing
        happened.

        Go back to what you were asking about and finish it with their answer:
        - If it was the missing piece of an action, make that call now.
        - If it was something about them worth knowing later, save it with
          `remember`.
        - If their answer means nothing should happen, say that plainly.

        Do not acknowledge an answer you haven't used.
      TXT

      CHECK_ACTIONS_NUDGE = <<~TXT.freeze
        STOP. They are disputing something you said you did, and you answered
        without looking it up. What you remember about this turn is the thing
        in question, so it cannot also be the evidence.

        Call `get_context` for `recent_actions` now, plus whichever section
        holds the thing itself - `active_lookouts`, `stashed_ideas`,
        `upcoming_reminders`, `running_timers`.

        Then answer from what you read, not from what you expect:
        - It IS there: say so plainly and name it, with the time it ran.
        - It ISN'T there: agree in one short sentence of your own, and then DO
          THE THING, in this same reply, with the talent that does it. The doing
          is the answer. Conceding on its own leaves them exactly where they
          were, still waiting, having to ask a third time. Never invent a reason
          why it didn't happen.

        Agreeing with them is not the safe default. They can be wrong about
        this, and conceding something that really did happen leaves them with a
        record they no longer trust and a correction you made up to explain it.
      TXT

      # The mirror of a disputed action: they aren't saying something DIDN'T
      # happen, they're saying something that DID happen shouldn't have.
      #
      # "No, I didn't mean to undo that!" seconds after a dispel row is answered
      # "Nothing got undone on my side, so you're still good!" - while the
      # record really is gone. Nothing in DISPUTED_ACTION_RX covers this shape,
      # because none of it reads as a dispute: the person is correcting
      # themselves, not Familiar.
      #
      # The cost is the same either way: they are told a record exists that
      # doesn't, by the thing whose whole job is keeping it.
      DISPEL_REGRET_RX = /
          \bdidn(?:'|\u2019)?t\s+mean\s+to\s+(?:undo|dispel|remove|delete|cancel|unlearn|drop|forget)\b
        | \bdidn(?:'|\u2019)?t\s+want\s+(?:you\s+)?to\s+(?:undo|dispel|remove|delete|cancel|unlearn|drop|forget)\b
        | \bwhy\s+did\s+you\s+(?:undo|dispel|remove|delete|cancel|unlearn|drop|forget)\b
        | \bundo\s+the\s+undo\b
        | \bput\s+(?:it|that|them|those)\s+back\b
        | \bi\s+still\s+want(?:ed)?\s+(?:it|that|them|those)\b
      /xi

      def dispel_regret?
        return false if self_initiated?
        return false if @read_actions

        @inbound.body.to_s.match?(DISPEL_REGRET_RX)
      end

      DISPEL_REGRET_NUDGE = <<~TXT.freeze
        STOP. They are telling you that something you took away shouldn't have
        gone. That is a statement about YOUR record, and you answered it from
        memory - which is the one thing that can't settle it.

        Call `get_context` for `recent_actions` now. A dispel leaves a receipt
        there like any other action, and it names what came off.

        Then, in the same reply:
        - It DID come off: say so plainly, and PUT IT BACK with the talent that
          created it in the first place. You have the arguments; they're sitting
          in your own receipt. Don't ask whether they want it back. They just
          told you.
        - It didn't: say what the dispel actually removed, so they can point at
          the right one.

        Never reassure them that nothing happened. Telling somebody their record
        is intact over one that is already gone leaves them believing they have
        something they don't, and they find out weeks later.
      TXT

      # Asking to SEE what a camera has, as opposed to asking what happened.
      #
      # The line between the two is the whole of this arm, and it is not the
      # tense. "When was the last time somebody was at the door?" is a question
      # about a time, and answering it with the time of the last alert is
      # correct and wanted - no camera needs consulting to say when the doorbell
      # rang. What needs a camera is a request for the PICTURE: "show me the
      # last person that rang the doorbell", "can you show me the last person
      # that came to the door", "show me the last person who
      # was at the door". All three get "I can't pull that up from here"
      # with `Camera Last Seen` sitting unused in the index, where it has never
      # run once since it was created.
      #
      # `who` counts as asking to see. Identifying a person is a question about
      # a face, and a face only comes off a frame - "who was at the door
      # yesterday morning" wants the picture even though it never says so.
      #
      # It reads the REQUEST rather than the reply because the reply gives
      # nothing away: a refusal is exempted from the false-claim guard on
      # purpose (DENIAL_RX - declining honestly is right when nothing ran), so
      # there is no arm below that can see this.
      #
      # Two rewrites of the spell's description were aimed here first, plus
      # `cast_sigil`'s own "never tell them you can't check something
      # that has a sigil for it". All landed, and the newest was broken
      # within the hour. The description is not the lever.
      # The nouns tolerate a space in the middle, because people write them that
      # way and the whole arm hangs off this lookahead. "Show me the back yard"
      # and "can you show me the back yard?" miss on the space alone, the nudge
      # never fires, and Familiar answers from the thread's own history of
      # failures — claiming a call it never made.
      #
      # `printer` and not `print`: the printer has a webcam, but "show me the
      # print queue" is a list.
      CAMERA_LOOK_RX = /
        (?=.*\b(?:camera|door\s*bell|door|drive\s*way|back\s*yard|porch|printer|print\s*bed)\b)
        (?:
            \bshow\s+(?:me|us)\b
          | \b(?:let\s+me|let\s+us|can\s+i|could\s+i|wanna|want\s+to|lemme)\s+see\b
          | \b(?:pull|bring)\s+up\b
          | \b(?:picture|photo|image|snapshot|screenshot|frame|footage|clip)\b
          | \bwho\s+(?:was|were|is|came|rang|showed|that)\b
        )
      /xi

      # The same nouns in a FORWARD-looking request are a lookout, not a lookup -
      # "let me know the next time somebody comes to the door" is
      # `remind_when` and gets the doorbell attunement, which is a different talent
      # and a correct answer. Ordinarily the proposal it produces keeps this arm
      # from ever being reached; this is for the turn where the lookout itself
      # failed to resolve, so the nudge doesn't send it after a camera instead.
      CAMERA_WATCH_RX = /
        \b(?:next\s+time|let\s+me\s+know|tell\s+me\s+when|ping\s+me|notify\s+me
           |remind\s+me|whenever|from\s+now\s+on|going\s+forward)\b
      /xi

      # The same request with no verb of seeing in it at all. "What's going on
      # in the backyard?" is asking for the VIEW - there is no
      # event in it, no time, and no record anywhere that could answer it. Only
      # the picture can.
      #
      # It missed CAMERA_LOOK_RX completely, because that arm hangs off a word
      # that already means a picture. Nothing was called, and the answer came
      # off the thread's own history of failures - "The backyard camera still
      # isn't handing over a frame" - eighteen hours after the backyard camera
      # started working again.
      #
      # Tighter nouns than CAMERA_LOOK_RX, deliberately. There, the verb is
      # already a request to see, so a bare `door` is safe next to it. Here the
      # verbs are ordinary and the noun is carrying the whole thing: "what's
      # going on with the garage door" is a broken door, not a frame. So only
      # the places a camera POINTS AT count.
      CAMERA_SCENE_RX = /
        (?=.*\b(?:back\s*yard|drive\s*way|porch|front\s+door|door\s*step|camera)\b)
        (?:
            \bwhat(?:'|\u2019)?s\s+(?:going\s+on|happening|up)\b
          | \bwhat\s+is\s+(?:going\s+on|happening)\b
          | \bwhat\s+do\s+you\s+see\b
          | \banything\s+(?:going\s+on|happening|out\s+there)\b
          | \b(?:take\s+a\s+)?look\s+(?:at|in|outside)\b
          | \bcheck\s+(?:on\s+)?the\b
        )
      /xi

      # "How's the printer looking?" asks how it LOOKS, and the printer's status
      # only says what it reports. With no verb of seeing in it, neither regex
      # above fired, and whether the camera got used was left to the model's
      # own pick. Only nouns a camera points at: a bare `door` here would send
      # "how's the garage door looking" after a picture of a door that has no
      # camera, and `print queue` is a list.
      CAMERA_HOW_LOOKS_RX = /
        (?=.*\b(?:printer|print\s*bed|print(?!\s*queue)|back\s*yard|drive\s*way|porch
                 |front\s+door|door\s*step)\b)
        \bhow\b.*\blook(?:s|ing)?\b
      /xi

      # A cast that waits on its result runs inside the turn and proposes
      # nothing, so without this the reply describing the frame it got back
      # still reads as unanswered, and the nudge sends it after a second one.
      def camera_look_unanswered?
        return false if self_initiated? || @camera_cast

        body = @inbound.body.to_s
        seeing = [CAMERA_LOOK_RX, CAMERA_SCENE_RX, CAMERA_HOW_LOOKS_RX]
        return false unless seeing.any? { |rx| body.match?(rx) }
        return false if body.match?(CAMERA_WATCH_RX)

        camera_sigils.any?
      end

      # Matched on the same word camera_sigils looks them up by, because
      # `cast_sigil` takes a fuzzy name that needn't equal the sigil's own.
      def camera_cast?(name, arguments)
        return false unless %i[cast_spell cast_sigil].include?(name)
        return false unless arguments.is_a?(Hash)

        (arguments["name"] || arguments[:name]).to_s.match?(/camera/i)
      end

      # The camera sigils this person can actually call, by name.
      #
      # Looked up rather than assumed, because the nudge names them: pointing
      # someone at a sigil that isn't in their index is telling them to invent a
      # name, which is the one thing `cast_sigil` warns hardest against.
      # An empty list means no camera is wired here and the refusal was honest.
      def camera_sigils
        return @camera_sigils if defined?(@camera_sigils)

        @camera_sigils = begin
          if defined?(Spell)
            scope = @user.accessible_spells.familiar_visible.sigils
            # `uniq` because accessible_spells LEFT JOINs shared_spells and pluck
            # drops its DISTINCT, so a spell both owned and shared comes back twice.
            scope.where("spells.name ILIKE ?", "%camera%").limit(5).pluck(:name).uniq
          else
            []
          end
        rescue StandardError => e
          Rails.logger.warn("[Familiar::Oracle::Turn] camera sigil lookup failed: #{e.class}: #{e.message}")
          []
        end
      end

      # Interpolated rather than frozen, because naming the sigils is most of
      # the point - the failure is never that it lacked the instruction, it's
      # that it didn't connect the question to the entry in the index.
      def camera_nudge
        <<~TXT
          STOP. They asked to SEE something, and a camera is what shows it.

          #{camera_sigils.map { |n| "`#{n}`" }.to_sentence} #{"is".pluralize(camera_sigils.length)} in your `sigils` index right now. Call `cast_spell` with `expect_result: true` and answer from what comes back.

          A camera holds what it already saw as well as what it can see now, and
          both are yours to pull. "Show me the last person that rang", "who was
          at the door yesterday morning" - these are asking for the FRAME. If
          one of those sigils reads a past sighting, pass it the time they named.

          "Who" is a request to see. Recognising a person is a question about a
          face, and a face is only ever in a picture.

          Once you have the frame, describe what's actually in it. If the
          sigil comes back empty, say so plainly and say how far back you
          looked - that is a real answer, and it's one you can only give after
          looking.
        TXT
      end

      # Worth a corrective round: nothing was proposed, we haven't already spent
      # the one retry we allow, and the reply either claims an action, points at
      # output that isn't there, waves off news nobody has heard yet, or opened a
      # briefing cold. Returns the nudge to send, or nil.
      # Every proposal is a `then_continue` wait and nothing is held to ride
      # one. Anything else in the reply is what the wait was for, and
      # ProposalBuilder puts it behind the wait.
      def empty_wait?(proposals, nudged, rounds)
        return false if nudged || @acted || @later.any?
        return false if rounds >= MAX_ROUNDS || Time.current > @deadline

        waits = proposals.select { |c| self.class.queues_rest?(c[:name], c[:arguments]) }
        waits.any? && waits.length == proposals.length
      end

      def nudge_for(proposals, spoken, nudged, rounds)
        return nil if nudged || proposals.any?
        return nil if rounds >= MAX_ROUNDS || Time.current > @deadline
        return NOTIFY_NUDGE if self_initiated? && spoken.to_s.match?(DISMISSAL_RX)
        # Before the arms that read the reply. Those ask whether the words are
        # backed; this one asks whether the words were ever checked, and on a
        # disputed action that question comes first no matter how the reply is
        # phrased - a confident "I did" and a meek "you're right" are the same
        # failure when neither looked.
        return CHECK_ACTIONS_NUDGE if disputed_action?
        # Same footing and for the same reason: whether the record is right is
        # not a thing to answer off memory. Below the dispute arm only because
        # a message can be both, and "you didn't do that" is the older shape.
        return DISPEL_REGRET_NUDGE if dispel_regret?
        # Above the reply-reading arms, and for the same reason the two above it
        # are: whether it LOOKED comes before anything about how the answer is
        # worded. This one is invisible down there - the reply that goes out is
        # a refusal, and DENIAL_RX exempts those by design.
        return camera_nudge if camera_look_unanswered?
        # Same footing as the camera arm: not about how the reply is worded, but
        # about whether it was ever grounded in anything.
        return AFFIRMATION_NUDGE if hollow_affirmation?
        # First of the arms that read the REPLY, because it is the only one
        # holding proof of intent rather than an inference from wording. See
        # TOOL_CALL_LEAK_RX for the prod turn, and note that the two halves are
        # both needed: the scrub keeps JSON off the screen, this gets the thing
        # the person asked for done inside the same turn instead of over three
        # messages.
        return LEAKED_CALL_NUDGE if spoken.to_s.match?(TOOL_CALL_LEAK_RX)
        # The three arms below are about Familiar having ACTED, and a briefing is
        # offered no tools, so it has no such claim to make. `start_over?` draws
        # this exact line for these exact three arms and says why: briefing prose
        # like "it's on your list" is a sentence about THEIR day, and the arms
        # read it as Familiar claiming to have put it there.
        #
        # It was missing here, and the cost is worse on this side. RETRY_NUDGE
        # ends "say so plainly and say what you'd need" - so a briefing that
        # tripped an arm spent its round and went out as a refusal asking for
        # the day's details back, with ten real items sitting in the seed. The
        # arms below this block read the briefing's own prose and still apply.
        unless today_briefing?
          # Not on an answer read out of the record - see answered_from_record?.
          return RETRY_NUDGE if unbacked_claim(spoken.to_s).present? && !answered_from_record?
          # The broad arm, on the same footing as the narrow one above it and
          # for the same purpose: get the call MADE, rather than only stopping
          # the sentence about it. `proposals` is already empty by the guard at
          # the top of this method, so `@acted` is the whole of "did anything
          # happen".
          return RETRY_NUDGE if !@acted && self.class.silent_turn_claim?(spoken.to_s, asked: asked_about_state?)
          # They asked for a thing to happen and nothing was called. Worth the
          # corrective round on its own — this is the half that gets the TV
          # actually turned off, rather than only stopping the lie about it.
          #
          # `!@acted` for the same reason the arm above it carries one, and it
          # matters more here: this arm reads the REQUEST rather than the reply,
          # so without it a turn that silently wrote lore gets sent a nudge
          # opening "you called no talent, so nothing happened" - which is simply
          # untrue, and the model's job is then to reconcile a correct reply with
          # being told it was wrong, which costs the turn two rounds.
          return RETRY_NUDGE if !@acted && commanded_action_unanswered?(spoken.to_s)
          return ANSWER_UNHEEDED_NUDGE if answer_unheeded?(spoken.to_s)
        end

        return POINTER_NUDGE if spoken.to_s.strip.match?(DANGLING_POINTER_RX)
        # The mirror of the unbacked claim, and the quieter failure of the two:
        # that one says a thing happened when it didn't, this one says a thing
        # COULD happen and then drops it. Nobody notices, because the sentence
        # is helpful and the person just asks again.
        return UNFILED_OFFER_NUDGE if self.class.unfiled_offer?(spoken.to_s)
        # Last, because it is the most speculative arm here and the only one
        # whose answer might legitimately be "no, the question was right". It
        # reads position rather than intent, so it is the one most likely to
        # spend a round and change nothing - and it is above nothing, so it only
        # ever runs when every arm with real evidence has passed.
        #
        # Not on an answer to a question. There the offer is to change what they
        # only asked about, and told to "do it", the model does: "is the TV on?"
        # turns it off, and "do we still have the 5:45 at 6?" moves it to 6.
        return nil if asked_about_state?
        return TRAILING_OFFER_NUDGE if self.class.trailing_offer?(spoken.to_s)

        nil
      end

      def unbacked_claim(body)
        self.class.unbacked_claim(body)
      end

      # They tapped Affirmation and nothing was read. See AFFIRMATION_NUDGE.
      def hollow_affirmation?
        return false if @read_context

        quick_action == "affirmation"
      end

      # ---- cost accounting ---------------------------------------------------

      # One row per API call, attached to the reply so per-message cost is a sum
      # over them. Wrapped: losing a usage row is an accounting gap, never a
      # reason to fail a turn the person is waiting on.
      def record_usage(result)
        FamiliarUsage.record!(
          result,
          user:         @user,
          kind:         :turn,
          conversation: @conversation,
          message:      @reply,
        )
      rescue StandardError => e
        Rails.logger.warn("[Familiar::Oracle::Turn] usage record failed: #{e.class}: #{e.message}")
      end

      # Denormalize the per-message total onto the reply so the client can show a
      # cost without joining, and so the number survives even if usage rows are
      # pruned later.
      def stamp_usage_rollup
        rollup = FamiliarUsage.rollup_for_message(@reply)
        return if rollup.nil?

        @reply.update!(metadata: (@reply.metadata || {}).merge("usage" => rollup))
      rescue StandardError => e
        Rails.logger.warn("[Familiar::Oracle::Turn] usage rollup failed: #{e.class}: #{e.message}")
      end

      # ---- prompt + tools ----------------------------------------------------

      def instructions
        @instructions ||= Familiar::Personality.for(
          @user,
          conversation: @conversation,
          at_glance:    at_glance,
          recap:        recap,
          briefing:     today_briefing?,
          held_ideas:   leave_out.exclude?(:stashed_ideas),
          hands_free:   Familiar::ListeningMode.block(hands_free_glance, name: @conversation.familiar_name),
        )
      end

      # Is this turn the Today briefing? Only that seed carries the marker (see
      # Familiar::TodayBriefing.deliver! and QuickActionsController#dispatch_invocation),
      # so an ordinary question about chores is untouched by it - ask "what
      # chores do I have" and you still get the whole list, because that time
      # you asked for it.
      def today_briefing?
        quick_action == "today"
      end

      # Which quick action started this turn, if one did. Only the seeds carry
      # the marker (Familiar::QuickActionsController#dispatch_invocation).
      def quick_action
        return "" unless @inbound.metadata.is_a?(Hash)

        @inbound.metadata["familiar_action"].to_s
      end

      # A briefing turn is offered NOTHING to call.
      #
      # It was already handed its whole day by Familiar::BriefingFacts, and what it
      # writes IS the message with nothing following it - so there is no call it
      # could make whose result could reach anybody. What the forty-odd schemas
      # bought instead was rounds: four and five calls and 300k+ tokens each on
      # a turn with nothing to look up, and one companion spending a call on
      # `request_feature` for "Weekly weather forecast" against a seed that
      # already carried `This week: rain Sun & Mon`. That one carried outward -
      # a chip in one thread and a push into another saying somebody had asked
      # for something Familiar couldn't do, which they had not.
      #
      # Familiar::Talents made this argument for `today_briefing` alone, and it holds
      # word for word for the rest: prose telling a model not to call a talent is
      # advice, and not offering it is the enforcement.
      #
      # Asked every round rather than once a turn: a round that opened a talent
      # changes what the next one is offered (see Familiar::TalentIndex).
      def tools
        return [] if today_briefing?

        named = seed_talents
        if named.any?
          @seeded_talents ||= Familiar::TalentIndex.everything(user: @user, conversation: @conversation).select { |schema|
            named.include?(schema[:name].to_s)
          }
          # Offered in full, so they're open: a call to one is never a pick.
          loaded_talents.merge(@seeded_talents.map { |schema| schema[:name].to_sym })
          return held_back(@seeded_talents)
        end

        held_back(Familiar::TalentIndex.schemas(user: @user, loaded: open_talents, conversation: @conversation))
      end

      def held_back(schemas)
        return schemas unless reminder_ringing?

        schemas.reject { |schema| REMINDER_HOLDS_BACK.include?(schema[:name].to_s.to_sym) }
      end

      # The seed a standing reminder fires when it rings
      # (Familiar::ReminderFirer.deliver_prompted_reminder).
      def reminder_ringing?
        meta = @inbound.metadata
        meta.is_a?(Hash) && meta["source"].to_s == "reminder" && meta["standing"] == true
      end

      # What the model has in full: what this turn opened, or every talent when
      # the client sends them all up front. Kept apart from loaded_talents, which
      # is what gets carried into the next turn.
      def open_talents
        everything = @client.respond_to?(:opens_everything?) && @client.opens_everything?
        return loaded_talents unless everything

        @every_talent ||= Familiar::TalentIndex.indexed(user: @user, conversation: @conversation)
        loaded_talents | @every_talent.to_set { |talent| talent[:name].to_sym }
      end

      # The indexed talents this turn has opened. Kept across a retried attempt:
      # the second try is the same request and needs the same talents.
      #
      # A turn answering Familiar's own question starts with whatever that question
      # was asked over already open. The question was half of an action, and
      # without the talent in reach the answer reads as small talk: a one-word
      # reply gets a one-word acknowledgment and the action is never finished.
      def loaded_talents
        @loaded_talents ||= Set.new(Array(question_answered&.metadata&.dig("opened_talents")).map(&:to_sym))
      end

      # Familiar's last message in the thread, when it was a question and this
      # message is the next thing the person said.
      def question_answered
        return @question_answered if defined?(@question_answered)
        return @question_answered = nil if self_initiated?

        prior = @conversation.messages.not_hidden.where(id: ...@inbound.id).where(
          "messages.metadata ->> 'kind' IS NULL OR messages.metadata ->> 'kind' NOT IN (?)",
          Message::SILENT_KINDS,
        ).order(id: :desc).first
        asked = prior&.inbound? && prior.body.to_s.strip.match?(ASKED_RX)
        @question_answered = asked ? prior : nil
      end

      # A seed that came to have ONE thing done is offered the talents for that
      # thing and nothing else.
      #
      # A job-mail seed sent to log one beat can come back having called
      # `complete_chore` instead - marking a chore for somebody who had not done
      # it, saying the sentence it was asked for, and never logging the beat.
      #
      # Nothing in such a seed mentions chores. What it has is forty talents and a
      # transcript with an unrelated form in it from an hour earlier, which is
      # all a model needs to do somebody else's job on the way past. The briefing turn has been `[]` here since the same
      # reasoning (`today_briefing?` above): a model that can reach for twenty
      # things will reach for one of them.
      #
      # The LIST rather than `seed_call`, because the two are different
      # questions: `seed_call` is the one call whose absence means the seed was
      # wasted, and a job-mail seed naming `add_job_note` may still correctly
      # answer with `add_job_application` when the role is a new one.
      def seed_talents
        meta = @inbound.metadata
        return [] unless meta.is_a?(Hash)

        Array(meta["seed_talents"]).map(&:to_s).compact_blank
      end

      # Built by Familiar::JobMailOffer, whichever of its seeds it was: each one
      # offers the job talents and nothing else.
      def job_mail_seed?
        seed_talents.include?("add_job_note")
      end

      # The handful of always-needed values, inlined so a chat-only turn never
      # has to spend a round trip on get_context just to know its own face.
      #
      # open_questions_from_partner is here rather than behind get_context because
      # it changes how an otherwise meaningless message should be read: a bare
      # "tacos" is an answer to relay back if a question is open, and small talk
      # if none is. Familiar can't know to go looking for something it has no hint
      # exists, so the count rides along every turn.
      def at_glance
        {
          user:                        @user.first_name,
          open_questions_from_partner: open_relay_count,
          answering_reminder:          answering_reminder,
          builds_asking:               builds_asking,
          **hands_free_glance,
        }.compact
      end

      # Whether this was said aloud, and the mode the session is in. See
      # Familiar::ListeningMode.
      def hands_free_glance
        @hands_free_glance ||= Familiar::ListeningMode.glance(@conversation, @inbound)
      end

      # Sessions on the Mini - Feature Builders and `/q`s - whose last turn is
      # waiting on this person. Here for the reason open_questions_from_partner
      # is: "yes, go with your defaults" answers one of these when it's open
      # and nothing at all when none is. Only the end of what it said: that's
      # where a session puts its questions, and it only has to tell one build
      # from another. `said_last` marks the one whose message is the last thing
      # said in this thread before theirs, which is what a bare "yep, do it"
      # is most likely answering.
      def builds_asking
        return nil unless Familiar::Features.enabled?(@user, :mac)

        last_build_id = (last_companion_message&.metadata.to_h["feature_build_id"] if @conversation && @inbound)
        builds = FeatureBuilder.awaiting_reply(@user).map { |build|
          asked = build.question.to_s.squish
          asked = "…#{asked.last(300)}" if asked.length > 300
          entry = { id: build.id, title: build.thread_title, asked: asked }
          entry[:said_last] = true if last_build_id.to_s == build.id.to_s
          entry
        }
        builds.presence
      rescue StandardError
        nil
      end

      # The reminder they are replying to, when the last thing said in the
      # thread was one going off.
      #
      # Here for exactly the reason `open_questions_from_partner` is here: it
      # changes how an otherwise meaningless message should be read. "Not yet,
      # let's try in about 90 minutes" is a snooze if something just rang and
      # nothing at all if it didn't, and a turn that never calls `get_context`
      # has no way to find that out.
      #
      # A reminder rings, is answered 40 minutes later with "let's try in about
      # 90 minutes", and `move_reminder` is called against a DIFFERENT reminder
      # whose text happens to be sitting in the transcript. The one that rang
      # never comes back and the other goes off saying the wrong thing.
      #
      # The right row is findable: the talent searches `fired_at` inside
      # SNOOZE_WINDOW, and the row is in `upcoming_reminders` under
      # `already_rang`. A turn that spends its calls on one talent round and the
      # reply never looks. Earlier wrong-row moves were fixed inside the talent's
      # lookup, which is not where this one is: the lookup did what it was
      # asked, with the wrong needle.
      #
      # The ID rather than the text, because `match` takes either and an id
      # cannot be fuzzy-matched onto its neighbour.
      #
      # Only on a turn the person started. A seeded turn has its own job, and a
      # reminder that rang a second before it is a neighbour, not something
      # being replied to: told it was answering one, the turn read that one back
      # instead of doing its own.
      def answering_reminder
        return nil if self_initiated?

        msg = last_companion_message
        return nil unless msg&.metadata.is_a?(Hash) && msg.metadata["source"].to_s == "reminder"

        id = msg.metadata["reminder_id"]
        return nil if id.blank?
        return nil if msg.created_at < Familiar::Talents::SNOOZE_WINDOW.ago

        { id: id, body: msg.body.to_s.delete_prefix("Reminder: ").first(120) }
      rescue StandardError
        nil
      end

      # The last thing the companion said before this message, receipts and
      # cards skipped - a chip posted under the reminder must not hide it.
      def last_companion_message
        @conversation.messages.where(direction: :inbound)
          .where(messages: { created_at: ...@inbound.created_at })
          .where("metadata->>'kind' IS NULL OR metadata->>'kind' <> 'familiar_activity'")
          .order(:created_at).last
      end

      def open_relay_count
        FamiliarRelay.open_questions_for(@user, conversation: @conversation).count
      rescue StandardError
        0
      end

      def recap
        @conversation.metadata.is_a?(Hash) ? @conversation.metadata["familiar_recap"] : nil
      end

      # The hidden seed CompanionDelivery#deliver_prompt writes to make Familiar
      # speak unprompted. `true` or nil rather than false, so `.compact` keeps
      # the flag off ordinary replies instead of stamping every one of them.
      def self_initiated?
        meta = @inbound.metadata
        return nil unless meta.is_a?(Hash) && meta["kind"].to_s == "familiar_invocation"

        true
      end

      # Sections of their state this turn does without, named by whatever
      # started it (Familiar::ReminderFirer).
      def leave_out
        Array(@inbound.metadata.to_h.stringify_keys["leave_out"]).map(&:to_sym)
      end

      # ---- message lifecycle -------------------------------------------------

      # A spoken message can be taken back until this turn does something with
      # it (Familiar::Withdrawal). Every other message is never withdrawable, and
      # these cost nothing for it: no lock, no reload.
      def withdrawable?
        @inbound.metadata.to_h.stringify_keys[Familiar::Withdrawal::WITHDRAWABLE].present?
      end

      # Claims the message before the first thing anyone could see. Raises
      # Withdrawn when it was taken back first, or answers false with
      # `raising: false`, for the one caller inside the client's stream.
      def commit_inbound(raising: true)
        return true if @committed || !withdrawable?

        Familiar::Withdrawal.commit!(@inbound)
        @committed = true
      rescue Familiar::Withdrawal::Withdrawn
        @withdrawn = true
        raise if raising

        false
      end

      def stand_down_if_withdrawn!
        raise Familiar::Withdrawal::Withdrawn if withdrawn_now?
      end

      def withdrawn_now?
        return false if @committed || !withdrawable?

        @withdrawn ||= Familiar::Withdrawal.withdrawn?(@inbound)
      end

      def create_reply
        msg = @conversation.messages.create!(
          user:      @user,
          direction: :inbound,
          state:     :streaming,
          body:      PLACEHOLDER,
          metadata:  {
            "kind"           => "familiar",
            "in_reply_to"    => @inbound.id,
            # Familiar speaking on its OWN initiative rather than answering: a
            # reminder firing, a lookout tripping, the morning briefing. Carried
            # onto the reply because by the time MessageNotifier sees it, the hidden
            # seed that started it is out of scope — and a nudge nobody asked for
            # is exactly the one that must not be swallowed by presence.
            "self_initiated" => self_initiated?,
          }.compact,
        )
        broadcast(msg)
        msg
      end

      # Record that a stashed thought was raised, so the next few mornings leave it
      # alone. See Familiar::BriefingFacts::STASH_SPACING for the count of them.
      #
      # On the REPLY, not on the seed. The seed carrying the section is only a
      # decision to OFFER the thought; this is the thing that reached him. The
      # rule asks for the float "occasionally, and not most days", so a briefing
      # that declines to mention it has raised nothing - stamping there would take
      # the thought away for three days without him ever having heard it.
      #
      # Reuses `StashClaim.named?`, which is the same question the age arm asks:
      # did the words reach the thought at all. So a float that got cut for
      # renaming it stamps nothing either, and it comes back tomorrow.
      def stamp_floated_stash(body)
        return unless today_briefing?
        return unless Familiar::StashClaim.named?(body, briefing_facts)

        idea = Familiar::BriefingFacts.stash_floated(briefing_facts).first
        Familiar::BriefingFacts.mark_floated!(@user, idea)
      rescue StandardError => e
        Rails.logger.warn("[Familiar::Oracle::Turn] could not stamp the floated stash: #{e.class}: #{e.message}")
      end

      def finalize_success(outcome)
        @repairs = []
        body = trimmed_of_removals(display_body(outcome[:text]))
        draft = body
        # One thing said twice: a single call with no tools answers the question
        # and then answers it again, reworded. See
        # Familiar::Restatement for why this compares word sets rather than
        # phrasing, and why the bar for dropping anything is as high as it is.
        body = repaired(:restatement, body) { |b| Familiar::Restatement.collapse(b) }
        # A job-mail notification reading "Done." over the beat it filed, when
        # the beat is what the push was for. See Familiar::FilingReceipt.
        body = repaired(:filing_receipt, body) { |b|
          job_mail_seed? ? Familiar::FilingReceipt.mend(b, outcome[:proposals]) : b
        }
        # A trailing "which is <something charming>" carrying no fact. Briefing
        # only, because that is where it lives and where the day it should have
        # been talking about is available to check against. See Familiar::Flourish
        # for why this is mechanism rather than a fourth wording of the rule.
        body = repaired(:flourish, body) { |b| today_briefing? ? Familiar::Flourish.trim(b, briefing_facts) : b }
        # Bold on every name and every figure, which is a briefing with no
        # emphasis wearing a lot of asterisks. Briefing only, because that is
        # the turn whose own history teaches it the habit. See Familiar::Emphasis -
        # mechanism, for the same reason as the line above.
        body = repaired(:emphasis, body) { |b| today_briefing? ? Familiar::Emphasis.thin(b) : b }
        # A sentence about tomorrow, the weekend or a named weekday that the
        # facts never mentioned. Briefing only, and for the same reason as the
        # line above: it is the one turn whose whole content was handed over in
        # advance, so anything outside it came from the conversation. See
        # Familiar::DayClaim for the morning this cost.
        body = repaired(:day_claim, body) { |b| today_briefing? ? Familiar::DayClaim.trim(b, briefing_facts) : b }
        # Naming back one of the heavy things they are carrying, on the one turn
        # where they did not raise it - because on a briefing there is no they.
        # See Familiar::UnpromptedLore.
        body = repaired(:unprompted_lore, body) { |b|
          today_briefing? ? Familiar::UnpromptedLore.trim(b, prompt_lore, briefing_facts, seed: @inbound.body) : b
        }
        # Floating one of their stashed thoughts under a name they never gave
        # it. The guard above cuts lore the seed withheld; this one cuts
        # lore the seed HANDED OVER and the draft renamed. See
        # Familiar::StashClaim.
        body = repaired(:stash_claim, body) { |b| today_briefing? ? Familiar::StashClaim.trim(b, briefing_facts) : b }
        # The weather repairs run today's figures first, then today's hours,
        # then the week at home, then the week in the canyon, so what gets
        # appended reads in the order a person would say it. Each one only fills
        # its own silence; see Familiar::TodayBriefing.
        body = repaired(:weather, body) { |b| with_weather(b) }
        body = repaired(:temperatures, body) { |b| with_corrected_temperatures(b) }
        body = repaired(:rain_hours, body) { |b| with_rain_hours(b) }
        body = repaired(:week_weather, body) { |b| with_week_weather(b) }
        body = repaired(:alpine_week_odds, body) { |b| with_alpine_week_odds(b) }
        body = repaired(:leave_times, body) { |b| with_leave_times(b) }
        body = repaired(:greeting, body) { |b| with_greeting(b) }
        body = with_forecast_table(body)
        body = with_briefing_show(body)
        # Scrubbing can empty a reply outright - a leaked form marker can be the
        # whole body.
        #
        # A body of exactly `PLACEHOLDER` counts as empty too, and is worse than
        # empty: it is familiar-identical to the pulsing bubble minted at turn start,
        # so the reply lands as a typing indicator that never resolves - three
        # of them in one afternoon, each a five-token answer to a one-word
        # message with nothing to say back.
        spoke = body.present? && body.strip != PLACEHOLDER
        @reply.update!(state: :delivered, body: (spoke ? body : ""), delivered_at: Time.current)
        stamp_floated_stash(body) if spoke
        if spoke && body.strip.match?(ASKED_RX) && loaded_talents.any?
          @reply.update!(metadata: @reply.metadata.merge("opened_talents" => loaded_talents.map(&:to_s)))
        end

        proposals = outcome[:proposals]
        result    = build_proposals(proposals)
        nothing   = result[:action].nil? && !result[:auto_ran] && Array(result[:forms]).empty?

        # The model wrote something, the scrubbers took all of it, and the turn
        # put nothing else on screen either. That is a turn with nothing to say,
        # and the honest form of it is SILENCE: the bubble is withdrawn and the
        # pulsing "…" comes off every screen that was waiting on it.
        #
        # "Ok, let me check!" answered with "that came out empty on my side,
        # say it again and I'll get it?" is a delivery failure blamed on the
        # person, for a message that arrived perfectly well.
        #
        # A friendlier canned line in its place would be the same mistake with
        # better manners. A turn with nothing to say must not be handed words to
        # say anyway - those words are wrong the first time the thing they were
        # answering was not small talk.
        #
        # Narrow on purpose, twice over.
        #
        # A turn that never spoke AT ALL is a different animal - that is the
        # round budget going on tool calls - and it still falls through to the
        # branches below, which say the minimum rather than leaving a bare
        # checklist under nothing.
        #
        # And a BRIEFING with nothing to say is a fault, not a quiet moment. It
        # was ordered, the day was handed to it, and going silent would hide
        # that while also skipping `queue_daily_audit` - which hangs off this
        # turn finishing and is the only thing watching.
        return finalize_silence if !spoke && nothing && outcome[:text].present? && !today_briefing?

        # A seed built around a call, answered in prose. `start_over?` has
        # already spent its second attempt inside this turn by now.
        #
        # None of the guards below can see this one, because they all read the
        # REPLY for a claim and the reply is honest - a job-mail seed asks for a
        # sentence about what the MAIL said, which asserts nothing about Familiar.
        # `seed_skipped_its_call?` is the only evidence there is.
        #
        # Decided HERE, ahead of the body, because a turn going round again
        # wants no placeholder in front of it. FALLBACK_BODY is a question, and
        # on a hidden seed it is a question about a message the person never
        # wrote - pushed to their phone, over a mail they have never seen. The
        # retry then opens by telling the model they have already read an
        # answer, which they have: this one. When the retry declines, the
        # placeholder is still right, because then nothing else is coming.
        retrying = (retry_seed!(nil, prefix: SEED_CALL_RETRY) if nothing && seed_skipped_its_call?)

        # A tool call that gets discarded (a chore name that resolves to nothing,
        # an arg that fails validation) is silent by design — ProposalBuilder just
        # drops it. But the model has ALREADY written its line by then, and that
        # line usually claims the thing happened. Left alone, the person reads
        # "You got it, checking that off." under a reply that recorded nothing and
        # shows no checkbox, and they have no way to tell.
        #
        # So when we had proposals and NONE survived, the prose can't stand.
        # Replace it rather than appending: "checking that off, but actually I
        # couldn't" is worse than a clean honest ask.
        if proposals.any? && nothing
          Rails.logger.warn(
            "[Familiar::Oracle::Turn] all #{proposals.length} proposal(s) discarded for " \
            "message=#{@reply.id} user=#{@user.id}: #{proposals.map { |p| p[:name] }.inspect}",
          )
          retrying ? hush_for_retry! : @reply.update!(body: stand_in_body(nothing))
        elsif @reply.body.to_s.strip.empty?
          # Never leave a blank bubble. Running the round budget out on tool
          # calls without ever speaking is the way this happens now, and a bare
          # checklist with no words above it reads as broken, so say the minimum
          # rather than nothing.
          if retrying
            hush_for_retry!
          else
            @reply.update!(body: stand_in_body(nothing))
          end
        else
          retract_false_claim!(result)
          correct_false_denial!(result)
        end

        # A brain in the corner of the bubble. Writing to somebody's lore is
        # otherwise completely silent — that is the point of these being silent
        # talents, and silent is not the same as invisible. Stamped here rather
        # than at create_reply, which runs before any round has fired.
        @reply.update!(metadata: @reply.metadata.to_h.merge("kept" => true)) if @kept
        # A nudge that gets answered leaves the reply looking ordinary, so the
        # claim that set it off goes on the reply where the audit can read it.
        if @claim_nudged.present?
          @reply.update!(metadata: @reply.metadata.to_h.merge("claim_nudged" => @claim_nudged))
        end
        # Which repairs FIRED, on the reply itself.
        #
        # Every one of them only fills a silence, so one firing is the model
        # having dropped a fact it was handed. Three briefings - three people,
        # three companions - can close on the same two sentences byte for byte,
        # because the weather and week fallbacks wrote them all three times.
        # That is what a briefing "becoming robotic" is, and nothing in the data
        # said how often it was happening. Now the daily
        # audit can count it instead of anybody guessing.
        # The model's own words go beside them, so what a repair cut can be read
        # back rather than guessed at.
        if @repairs.present?
          repairs = { "repairs" => @repairs.map(&:to_s), "unrepaired" => draft }
          @reply.update!(metadata: @reply.metadata.to_h.merge(repairs))
        end

        stamp_usage_rollup
        settle_expression(acted: executed_anything?(result), landed: landed?)
        broadcast(@reply.reload)
        MessageNotifier.notify(@user, @reply) unless retrying
        queue_daily_audit
      end

      # A reply that is standing aside for a retry. Quiet the way
      # `finalize_silence` is quiet - the row stays, because it is what the turn
      # COST, and `hidden` takes it out of the thread and the unread count -
      # except that the turn carries on from here, so the broadcast and the
      # stamps at the tail of finalize_success do the rest.
      def hush_for_retry!
        @reply.update!(
          body:     "",
          metadata: (@reply.metadata || {}).merge("hidden" => true, "silent" => true),
        )
      end

      # The morning briefing is what the daily audit waits for: the report reads
      # best directly under it, one being what's coming and the other what broke.
      #
      # Hung off the turn FINISHING rather than polled for. A sweep asking every
      # few minutes whether the briefing had landed would spend all day answering
      # no, and the one moment it needs to know about is this one - the reply is
      # written, it's on screen, and nothing else is going to happen to it.
      def queue_daily_audit
        return unless @user.me?
        return unless scheduled_today?

        DailyAuditWorker.perform_async
      rescue StandardError => e
        Rails.logger.warn("[Familiar::Oracle::Turn] daily audit enqueue failed: #{e.class}: #{e.message}")
      end

      # Was the seed behind this reply the SCHEDULED broadcast, as opposed to a
      # tap on the hero chip? Someone asking for a Today at four in the afternoon
      # is not the morning, and shouldn't drag a report along with it.
      def scheduled_today?
        meta = @inbound.metadata
        meta.is_a?(Hash) && meta["source"].to_s == "today_scheduled"
      end

      # A check-in that had nothing left to ask, which its seed asks for by
      # name: "If you no longer have anything useful to ask - it plainly
      # resolved itself in the conversation since - say nothing at all rather
      # than manufacturing a question."
      #
      # A piece of lore can fire a follow-up whose own notes say it is already done.
      # The model then says nothing, which is exactly right, and the empty turn
      # comes back as a failure — so a
      # check-in's reply, which IS the notification, went out as "Something
      # went wrong on my end and that one didn't make it out." with nothing to
      # point at. Four minutes and six model calls of "For what?" later, Byte
      # had talked itself out of a statement that was true.
      #
      # Only for a check-in. A briefing or a reminder that comes back empty is
      # a real failure and still says so.
      def said_nothing_on_purpose?(outcome)
        outcome[:error].to_s == Client::EMPTY_TURN && check_in?
      end

      def check_in?
        meta = @inbound.metadata
        meta.is_a?(Hash) && meta["source"].to_s == "check_in"
      end

      # Nothing was said, so there is nothing to show and nothing to push. The
      # row stays — it is what the turn COST — but `hidden` takes it out of the
      # thread, out of the unread count, and out of the notifier, which is only
      # reached from the success path.
      #
      # Broadcast rather than left alone: `upsertMessage` removes the node for
      # a message that arrives hidden, and that is what takes the pulsing "…"
      # off any screen that was already watching for the answer.
      #
      # `checked_in_at` needs no stamping here. `Familiar::CheckIns#deliver!`
      # stamps it before the turn starts, because the stamp is also the claim
      # that stops a second worker delivering the same one.
      def finalize_silence
        take_back_ran_now!
        @reply.update!(
          state:    :delivered,
          body:     "",
          metadata: (@reply.metadata || {}).merge("hidden" => true, "silent" => true),
        )
        stamp_usage_rollup
        settle_expression
        broadcast(@reply.reload)
      end

      # `kind` is `:outage` only when the ACCOUNT is unusable — see
      # Familiar::Oracle::Client#kind_of, which draws that line narrowly. Anything
      # else is one turn going wrong and must not put the house to sleep.
      def finalize_failure(error, kind: nil)
        Rails.logger.warn("[Familiar::Oracle::Turn] turn failed: #{error}")
        take_back_ran_now!
        Familiar::Outage.down!(detail: error.to_s) if kind == :outage
        retrying = retry_seed!(kind)
        @reply.update!(
          state:    :failed,
          body:     failure_body(error, retrying: retrying),
          metadata: (@reply.metadata || {}).merge(
            "kind"  => "familiar",
            "error" => error.to_s.truncate(600),
          ),
        )
        # A failed turn still cost something; stamp what it was.
        stamp_usage_rollup
        settle_expression
        broadcast(@reply.reload)
      end

      # What the failure SAYS.
      #
      # "Something went wrong on my end" is enough for a turn the person
      # started: they can see what they sent. A self-initiated one is the
      # opposite — the seed is hidden, so the apology arrives attached to
      # nothing at all: an apology can sit above a mail confirmation the person
      # has no way of knowing existed, with the only way to find out what went
      # missing being to read the message row in the database.
      #
      # Naming it is also what makes asking for it again SAYABLE. "Have another
      # go at the ApartmentIQ one" needs the words to have been on screen.
      def failure_body(error, retrying: false)
        label = seed_label
        return FAILURE_BODY if label.blank?

        opener = (
          if error.to_s == "timed out"
            "Looks like I timed out after #{TURN_BUDGET_SECONDS}s trying to read #{label}."
          else
            "Something went wrong on my end reading #{label}."
          end
        )
        "#{opener} #{retrying ? "I'll have another go in a minute." : "Want me to try that one again?"}"
      end

      # The talent a seed demanded, named by whoever built it. Only a seed whose
      # whole purpose is a call sets this — a check-in or a briefing is asked
      # for words and must never be sent round again for want of a tool call.
      def seed_skipped_its_call?
        meta = @inbound.metadata
        meta.is_a?(Hash) && meta["seed_call"].present?
      end

      # One line saying what a self-initiated turn is ABOUT, set by whoever
      # built the seed. Nothing else can work it out: the seed's body is
      # instructions, and the first sentence of an instruction is not a subject.
      def seed_label
        meta = @inbound.metadata
        return nil unless meta.is_a?(Hash)

        meta["seed_label"].presence
      end

      # Another go at a seed nobody asked for, once.
      #
      # Without it the mail is gone: the watcher has already marked it read, the
      # seed is spent, and nothing comes back to it — the beat that confirmation
      # carried simply never logged. A turn the PERSON started
      # needs none of this; they can see what they sent and say it again.
      #
      # Also reached from finalize_success for a turn that SUCCEEDED and skipped
      # the call it existed to make; `prefix` is what tells the two apart. A
      # fresh turn rather than another corrective round either way, because
      # History.build rebuilds the thread from the message rows and leaves the
      # failed attempt out of what the model sees.
      #
      # Guarded exactly the way start_over? is, and for the same reason: a turn
      # that already ran something would run it twice. Once only — the copy
      # carries `retry_of`, and a copy never makes another. Never during an
      # outage, where the next sixty seconds are no more likely to work than the
      # last, and Familiar::Outage is already the thing tracking it.
      def retry_seed!(kind, prefix: nil)
        return false if seed_label.blank?
        return false if kind == :outage
        return false if @acted || @asked_choice
        return false if @inbound.metadata["retry_of"].present?

        copy = @conversation.messages.create!(
          user:      @user,
          direction: :outbound,
          state:     :pending,
          body:      "#{prefix}#{@inbound.body}",
          metadata:  @inbound.metadata.merge("retry_of" => @inbound.id),
        )
        FamiliarDeliverWorker.perform_in(SEED_RETRY_DELAY, copy.id)
        true
      rescue StandardError => e
        # The apology has to go out either way. A retry that couldn't be queued
        # is worth knowing about and is not worth losing the message over.
        Rails.logger.warn(
          "[Familiar::Oracle::Turn] could not queue a retry: #{e.class}: #{e.message}",
        )
        false
      end

      # Phrases that assert the thing ALREADY HAPPENED. Kept deliberately narrow
      # and unambiguous: a false negative here is a missed catch, but a false
      # positive rewrites a perfectly good reply, which is worse. Anything hedged
      # ("want me to", "I can") is not a claim and isn't listed.
      #
      # The last four alternatives are the HOUSE-COMMAND shape: "Turn the fan to
      # low" answered "Done. Fan's on low now." off a single API call with no
      # tool use anywhere and no execution to show for it. A bare "Done."
      # and a device reported in its new state are the whole tell, and neither
      # was covered.
      #
      # The two anchored to a LINE start are anchored on purpose - unanchored,
      # "I can set that to low if you want" reads as a claim when it's an offer.
      # What they want is the start of a line, which is not the same thing as
      # the start of the MESSAGE: "Send me a reminder at 12:50" was answered
      # "Mooooorning" and then "Done. Your 12:50 reminder will read..." with no
      # reminder row anywhere, and a paragraph of greeting in front of the claim
      # was the whole of how it got past this.
      COMPLETION_CLAIM_RX = /
        \b(?:check(?:ing|ed)?\s+(?:that|it|those|them|this)\s+off)\b
        | \b(?:checked\s+off|marked\s+(?:it|that|those)?\s*(?:off|done)|crossed\s+off)\b
        # The same claim with the thing NAMED instead of pronouned. Everything
        # above takes "it", "that" or nothing, and Familiar is told everywhere else
        # to name the record rather than gesture at it — so the reply that
        # follows the house style is the one shape this rule couldn't see:
        # "I marked `Make Meal` off instead of logging it." with no call of any
        # kind, and the chore only completed two messages later.
        #
        # Matched on the DELIMITERS rather than a word budget, the way the
        # emphasised receipt shape below is. A bare gap of a few words also
        # swallows "I checked and the fan is off", which is an honest sentence;
        # backticks and bold are how a record name is written here, and they
        # can't appear by accident.
        # (No slashes in these comments - see the note further down.)
        | \b(?:check(?:ing|ed)?|mark(?:ing|ed)|cross(?:ing|ed)|tick(?:ing|ed))\s+
            (?:\*\*|`)[^*`\n]{1,60}(?:\*\*|`)\s*(?:off|done)\b
        | \b(?:logged|recorded|credited|crediting)\b
        | \b(?:timer(?:'|\u2019)?s\s+set|reminder(?:'|\u2019)?s\s+set|set\s+(?:a|the)\s+timer)\b
        # "those three", "both of them", "the three items" - a COUNT is how a
        # multi-item add gets referred to, and a pronoun-only form misses every
        # one of them. Bounded to a short phrase so "I added milk to what you
        # asked me about earlier" doesn't drag a sentence in behind it.
        | \bi(?:(?:'|\u2019)ve)?\s+(?:just\s+)?added\s+
            (?:it|that|them|those|these|both|all)\b[^.!?\n]{0,30}?\bto\b
        | \bi(?:(?:'|\u2019)ve)?\s+(?:just\s+)?added\s+
            (?:the\s+)?(?:\w+\s+){0,2}(?:items?|things?|entries|lines)\s+to\b
        | \b(?:it(?:'|\u2019)?s\s+(?:on\s+the\s+list|done|logged|set))\b
        | \b(?:that(?:'|\u2019)?s\s+(?:done|logged|counted))\b
        | (?:\A|\n)[ \t]*(?:done|all\s+set|got\s+it\s+done)\b[.!,]
        | \b(?:turned|switched|flipped)\s+(?:it|that|the)\b
        | (?:\bis|\bare|(?:'|\u2019)s)\s+(?:on|off)\s+(?:now|high|low|mid|medium)\b
        | (?:\A|\n)[ \t]*(?:set|setting)\s+(?:it|that|the\s+\w+)\s+to\b
        | \b(?:saved\s+(?:it|that|as)|(?:it|that)(?:'|\u2019)?s\s+saved|now\s+runs)\b
        # The EDIT shape. Everything above is a thing being added, set, logged,
        # run or taken away; none of it covers a thing being CHANGED, which is
        # what a correction always is. "The script was supposed to be darkness,
        # NOT total darkness" gets "I fixed the script wording to darkness."
        # while the ritual still reads `total_darkness`, its `updated_at`
        # identical to its `created_at`.
        #
        # First person and past tense, both load-bearing. "I've changed my mind"
        # survives (`my` isn't an object here), and so does "that changed
        # everything" - a bare verb is far too common to match on.
        | \bi\s+(?:just\s+)?(?:fixed|corrected|changed|updated|swapped|edited|reworded|renamed)\s+
            (?:it|that|the|your|both)\b
        | \bi(?:'|\u2019)ve\s+(?:just\s+)?(?:fixed|corrected|changed|updated|swapped|edited|reworded|renamed)\s+
            (?:it|that|the|your|both)\b
        | \b(?:running|firing)\s+(?:\*\*|`)[^*`\n]{1,60}(?:\*\*|`)
        # "Print again" gets "Yep. Running the last print again." and then,
        # when told it hadn't, "Yep, it's running again now." — neither
        # turn called anything. The emphasised form above only catches the
        # receipt shape ("Firing **Fan High**"); a plain-prose claim walked
        # straight past it, twice, and the person had to notice on their own.
        #
        # `running` on its own is far too common to match ("running late",
        # "running low", "the dishwasher is running"), so this is anchored to
        # the START of the reply and requires an object right after the verb.
        # Both halves are load-bearing; the turn spec carries the
        # false-positive list they exist to protect.
        # (No slashes in these comments - inside a regex literal, even an
        # extended-mode comment ends at one.)
        | \A\s*(?:yep|yeah|yes|sure|ok(?:ay)?|on\s+it|got\s+it)?[\s\-—:.,!]*
            (?:running|re-?running|firing|kicking\s+off)\s+(?:it|that|the|your|another)\b
        | \b(?:it|that)(?:'|\u2019)?s\s+(?:running|firing)\s+(?:again|now)\b
        | \bi(?:'|\u2019)?m\s+(?:running|re-?running|firing)\s+(?:it|that|the|your)\b
        | \b(?:counted|counting)\s+(?:it|that|those|them|\*\*|\d)
        # The PICTURE shape. "Show me the doorbell" gets "Posted a live doorbell
        # frame." with no call of any kind — the wording lifted from an earlier
        # turn that HAD run, sitting in history.
        #
        # A picture is the one claim nobody can verify by looking, because the
        # absence of an image reads as an image that hasn't loaded yet.
        #
        # Anchored on the NOUN rather than the verb: "sent" and "posted" are
        # everywhere ("I sent that to Chelsea", "posted on the fridge"), but a
        # delivery verb landing on a picture noun within a few words is only
        # ever this claim. Up to three words between them covers "a live
        # doorbell frame" and "the backyard camera picture".
        # (No slashes in these comments - see the note above.)
        | \b(?:posted|sent|shared|dropped|pulled\s+up|grabbed)\s+
            (?:you\s+)?(?:a|an|the|your|it|that|another)\s+
            (?:[\w-]+\s+){0,3}
            (?:frames?|photos?|pictures?|images?|snapshots?|shots?)\b
        | \b(?:frame|photo|picture|image|snapshot)\s+(?:is\s+)?
            (?:in|on)\s+(?:the\s+)?(?:thread|chat)\b
        # The CANCELLATION shape. "I don't need to water the front flower bed"
        # gets "I pulled the front flower bed reminder down so it won't keep
        # bugging you!" over a cancel_reminder that was only ever PROPOSED. It
        # reads as handled, never gets tapped, and the reminder goes off again
        # the next morning and every morning after.
        #
        # Every alternative above is about a thing being added, set, logged or
        # run. Not one of them covers a thing being taken AWAY, which is half of
        # what gets asked for and the half nobody notices has failed - an
        # unwanted reminder that keeps arriving reads as the system working.
        #
        # Past tense only, and each one needs an object. "want me to remove
        # that?" and "I can cancel it" are offers and must survive.
        | \b(?:cancell?ed|removed|deleted|unscheduled)\s+(?:it|that|those|them|the|your|this)\b
        # "pulled the reminder down", "took it off". The particle is what makes
        # it a removal - a bare "pulled up your calendar" is not a claim of one.
        #
        # Split in two because `the` plus an arbitrary noun is where this bites:
        # "Eve took the puppy out" is an ordinary sentence and the first draft
        # retracted it. A pronoun can be trusted with the particle alone; a noun
        # has to be one of the things that actually gets scheduled.
        | \b(?:pulled|took)\s+(?:it|that|this|those|them)\s+(?:down|off)\b
        # The MOVE shape. "I found the one dinner item and moved it onto the
        # right calendar name" can come back after six model calls with a search
        # among them and no `conversation_actions` row at all, the item still on its old
        # calendar with `updated_at` identical to `created_at`.
        #
        # A move is not an add, a set, a log, a run or a removal, and it is not
        # in the edit-verb list either - so the one shape edit_agenda_item's own
        # receipt uses ("Moved X to Y") was the shape this couldn't see.
        #
        # The DESTINATION is what makes it a claim rather than a report. First
        # person can't be required the way the edit shape requires it: the "I"
        # here is nine words upstream, behind a whole other clause. A pronoun
        # object instead, so "Chelsea moved the dentist to Thursday" - Familiar
        # relaying somebody else's change - still survives.
        # (No slashes in these comments - see the note above.)
        | \b(?:moved|shifted|rescheduled|relocated)\s+(?:it|that|those|them)\s+
            (?:to|onto|over\s+to|across\s+to|back\s+(?:to|onto))\b
        | \b(?:pulled|took)\s+(?:the|your)[^.!?\n]{0,40}?
            \b(?:reminder|alarm|timer|watch|lookout|event|chore|item|task|notification)s?\s+(?:down|off)\b
        | \b(?:it|that)(?:'|\u2019)?s\s+(?:cancell?ed|removed|deleted|off\s+the\s+list)\b
        # The reassurance that comes WITH a cancellation and says the same thing.
        # `remind` is deliberately absent: "I won't remind you unless you ask" is
        # an honest description of what it does, not a claim to have stopped.
        | \bwon(?:'|\u2019)?t\s+(?:keep\s+)?(?:bug|bugg?ing|bother(?:ing)?|nag(?:ging)?|pester(?:ing)?)\s+you\b
        | \A\s*sent\b[.!,]
        | \b(?:passed|sent)\s+(?:it|that|this|them|those)\s+(?:along|on|over|to)\b
        | \b(?:told|messaged|pinged|texted)\s+(?:her|him|them)\b
        | \bin\s+the\s+loop\s+now\b
        | \b(?:she|he|they)\s+(?:knows?|has\s+it)\s+now\b
        # The CALL shape. Every alternative above is a claim about a RECORD -
        # added, logged, set, marked, running, moved, cancelled. A claim about
        # the CALL ITSELF looks like "there's a camera snapshot call in the
        # recent actions, and it came back clean" with no such execution within
        # four hours either side - and it survives being disputed twice.
        #
        # The noun is what carries it. "Came back" and "went through" are
        # ordinary English about anything ("the test came back", "the payment
        # went through"), so one of the words for a thing Familiar RUNS has to be
        # in the same sentence - no .!? between them.
        # (No slashes in these comments - see the note above.)
        | \b(?:call|snapshot|request|lookup|function|tool|talent)\b[^.!?\n]{0,60}
            \b(?:came\s+back|went\s+through|ran\s+(?:fine|clean|green|ok(?:ay)?))\b
        | #{RELAY_FRAMING_RX}
      /xi

      # The same fabrication in the FIRST PERSON, and the one shape that must
      # not be excused by having read the action log.
      #
      # "I did try now", "I hit the wrong kind of garage control just now".
      # Both name THIS turn - now, again, just - so
      # what `recent_actions` holds about earlier turns cannot back either one.
      # `retract_false_claim!`'s `@read_actions` carve-out exists for a
      # completion sentence about an EARLIER turn ("yep, logged it at 6:03"),
      # and these are the opposite of that.
      #
      # Past tense and a present-turn object, both load-bearing: "I'll try that"
      # is an offer, "I tried calling her" names somebody rather than a call,
      # and "I ran that by Chelsea" is a conversation.
      TRIED_CLAIM_RX = /
        \bi\s+(?:just\s+)?(?:did\s+)?(?:tried|try|fired|ran)\s+
          (?:it|that|that\s+one|one|now|again)\b(?!\s+by\b)
        | \bi\s+(?:just\s+)?hit\s+the\s+wrong\b
      /xi

      # Promises to act NOW that were never backed by a call. Different failure
      # from a past-tense claim and just as damaging: prod message 1048 answered
      # "you didn't add it to the Harmon's category" with "Ah, gotcha. I'll fix
      # that." and called nothing. The person reads that as handled.
      #
      # Restricted to concrete, immediate promises about their data. Vague future
      # intent ("I'll keep an eye out") is conversational and deliberately absent,
      # as is anything hedged into an offer.
      #
      # The second group covers promises to WATCH for something later, which are
      # broken the same way but read as harmless. Prod message 1106 answered "can
      # you watch and let me know when the deploy finishes?" with "You got it -
      # I'll keep an eye on that." and called nothing, so the deploy came and went
      # in silence. The distinction that keeps this precise is the object: "keep
      # an eye ON <that>" names a thing and is a commitment, while "keep an eye
      # OUT" is small talk. Likewise "I'll let you know WHEN" is a promise about a
      # future event; a bare "I'll let you know" is not.
      #
      # See SOLICITS_INFO_RX: a promise CONDITIONAL on an answer is legitimate and
      # must not be retracted.
      ACTION_PROMISE_RX = /
        \b(?:i(?:'|\u2019)?ll|i\s+will|let\s+me|i(?:'|\u2019)?m\s+(?:going\s+to|gonna))\s+
          (?:go\s+)?
          (?:fix|redo|re-?add|add|update|change|rename|correct|put|move|set|log|record|mark|remove|delete)\b
        | \b(?:fixing|recasting|re-?adding|adding|updating|changing|renaming|correcting|moving|removing)\s+
          (?:that|it|those|them|this)\b
        | \b(?:on\s+it,?\s+(?:fixing|adding|updating))\b
        | \b(?:keep(?:ing)?\s+an\s+eye\s+on)\b
        | \b(?:i(?:'|\u2019)?(?:ll|m)\s+watch(?:ing)?\b|watching\s+for\b)
        | \b(?:i(?:'|\u2019)?ll|i\s+will)\s+
          (?:let\s+you\s+know|tell\s+you|ping\s+you|remind\s+you|give\s+you\s+a\s+(?:heads-?up|shout))\s+
          (?:when|once|as\s+soon\s+as|the\s+(?:moment|second|minute))\b
      /xi

      # A promise is fine when it's waiting on an answer — "tell me which one and
      # I'll fix it" is the correct move on an ambiguous reference, not a broken
      # one. Only applied to promises; a past-tense claim is false whether or not
      # a question trails it.
      SOLICITS_INFO_RX = /
        \?
        | \b(?:tell\s+me|let\s+me\s+know|which\s+(?:one|item|chore|list)|remind\s+me\s+which)\b
      /xi

      # ---- the claim the reply's own words can't give away --------------------
      #
      # Everything above reads the REPLY, which is deliberate and usually right.
      # It cannot settle the plainest device answer there is. "Turn the tv off"
      # answered "Kk! TV's off." with no tool call and nothing run trips no rule
      # here — because that exact sentence is also
      # the correct answer to "is the TV on?", where nothing SHOULD have run.
      # The claim arm above dodges the ambiguity by demanding a trailing "now" or
      # "low" ("the fan is on low now"), so the bare form walks straight past.
      #
      # The words can't tell those two apart. What the person ASKED for can, and
      # it's sitting right there: an imperative orders a thing to happen, and a
      # question doesn't. So this arm reads the REQUEST, and only then asks
      # whether the reply behaved like one that did it.
      #
      # The verb list is the part that has to keep earning its place. It started
      # as house-device vocabulary, and "print again" walked past it: answered
      # "Yessss, the printer's running the last file again." off a single call
      # with nothing run — the third time that same request came back with a
      # fabricated receipt. Each of the earlier rounds patched the claim regex
      # below instead, and each time
      # the next occurrence dodged it by naming a different noun ("it's running"
      # → "the printer's running"). The request side can't be dodged that way:
      # "print again" is an imperative no matter how the reply is worded.
      #
      # So the verbs here are the ones that ONLY read as orders in this app,
      # each tied to a real talent. Anything with an everyday non-command sense
      # ("tell me...", "save it for later") stays out — a false positive here
      # rewrites a good reply, which is worse than a missed catch.
      COMMAND_REQUEST_RX = /
        \A\s*(?:hey[\s,]+\w+[\s,]+)?
        # A leading WHEN or IF clause, which does not stop a sentence being an
        # order. "Every night at 9pm, can you add these items to that list:" is
        # as plain a command as exists, and misses on the anchor alone - `\A`
        # wants the verb first and gets a schedule. Bounded
        # to one short clause ending in a comma, so this stays an anchor rather
        # than becoming a search for a verb anywhere in a paragraph.
        (?:(?:every|each|at|on|in|by|when|whenever|after|before|tomorrow|tonight|
             today|this|next|starting)\b[^,\n]{0,40},\s*)?
        (?:(?:please|can\s+you|could\s+you|would\s+you|go\s+ahead\s+and|go|just|let(?:'|\u2019)?s)\s+)*
        (?:turn|switch|toggle|set|start|stop|shut|open|close|lock|unlock|play|pause|
           resume|dim|brighten|run|fire|launch|restart|reboot|enable|disable|mute|unmute|
           print|reprint|queue|preheat|cancel|remind|schedule|undo|dispel|recast|
           # The RECORD verbs. Everything above moves something physical, and
           # the list read like the house rather than the app: "add these items
           # to that list" is the single most common order there is and none of
           # these words was in here.
           add|put|create|make|log|mark|check|tick|complete|delete|remove|clear|
           move|rename|edit|update|change|rewrite|file|stash|save|send|text|tell|
           message|ask|track|watch|note)
        # An object, not a preposition. "start with the milk" and "run by me
        # first" open with a command verb and are conversation, so the thing
        # right after the verb is what separates an order from a turn of phrase.
        \b(?!\s+(?:with|by|from|about)\b)
        # The VERBLESS imperative. "Monitors off" gets "Kk! Monitors are dark.
        # *squish*" off a single API call with no `conversation_actions` row behind it.
        # Every alternative above needs a verb, and the shortest
        # way to say a house command has none in it - a device and the state you
        # want it in is the whole sentence.
        #
        # The reply cannot settle this one. "Kk! Monitors are dark. *squish*"
        # and "Yep - lights are off. *click*" are the same words, and the second
        # is an honest answer to a question; only the REQUEST says which. So it
        # is read here, off the person's own message, where a question opens
        # with "are" and an order opens with the thing itself.
        #
        # Anchored at both ends: "monitors off" is an order, "the monitors are
        # off again" is a remark, and nothing between them is worth the risk of
        # rewriting a good reply.
        | \A\s*(?:hey[\s,]+\w+[\s,]+)?
          (?:monitors?|screens?|displays?|lights?|lamps?|blinds?|shades?|tvs?|fans?)\s+
          (?:on|off|up|down|dark|open|closed?|high|low|mid|medium)
          (?:\s+please)?[\s.!,]*\z
        # Skipping the NEXT of something that recurs - a nap, a reminder. Bare
        # "skip that" is conversation, so the time word is what makes it an
        # order.
        | \A\s*(?:hey[\s,]+\w+[\s,]+)?
          (?:(?:please|can\s+you|could\s+you|let(?:'|\u2019)?s|just)\s+)*
          skip\s+(?:(?:the|her|his|my|our)\s+)?(?:next|tonight(?:'|\u2019)?s|today(?:'|\u2019)?s|tomorrow(?:'|\u2019)?s)\b
        # A mode and how long to hold it, still with no verb: "Quiet until 2:15",
        # "quiet for an hour". A question about the mode opens with "is".
        | \A\s*(?:hey[\s,]+\w+[\s,]+)?
          (?:whisper\s+)?(?:quiet|silent|silence|mute|dnd)(?:\s+mode)?(?:\s+on)?\s+
          (?:until|till|til|for)\b
      /xi

      # ---- a command that said WHEN ------------------------------------------
      #
      # "Play Whisper Nap sound at 11." is answered "Playing the nap sound on
      # Whisper." with `cast_sigil` fired on the spot - the sound going
      # off in the room a quarter of an hour early, next to a sleeping dog.
      #
      # This is the same failure `message_partner` carries a whole section
      # about ("A DELAY IS IN THE INSTRUCTION, NEVER IN THE NOTE") and prose
      # didn't hold, for the reason prose never holds here: the talent that acts
      # NOW is right there, its description says nothing about time, and every
      # example in it is immediate. The difference is that a relay sent early is
      # embarrassing and a sound played early is physical.
      #
      # So the request decides, not the reply. A person who says when is
      # unambiguous, and unlike the reply there is only a small handful of ways
      # to say it.
      #
      # Every alternative needs a real clock or a real deferral word. `at 72`
      # (a thermostat) and `at 50` (a dimmer) must not read as times, so a bare
      # hour is capped at 12 and anything longer needs a colon or a meridiem.
      DEFERRED_COMMAND_RX = /
          \bat\s+(?:1[0-2]|[1-9])\s*(?:am|pm|o'?clock)\b
        | \bat\s+\d{1,2}:\d{2}\s*(?:am|pm)?\b
        | \bat\s+(?:1[0-2]|[1-9])\b(?!\s*(?:%|percent|degrees?))
        | \bat\s+(?:noon|midnight)\b
        | \bin\s+(?:an?|\d+)\s+(?:sec|second|min|minute|hour|hr)s?\b
        | \b(?:tonight|tomorrow|later\s+today|in\s+the\s+morning)\b
        | \bthis\s+(?:morning|afternoon|evening)\b
        | \bbefore\s+(?:bed|bedtime|dinner|lunch|work)\b
        | \bwhen\s+i\s+(?:get\s+(?:home|back|up)|wake\s+up)\b
        | \b(?:once|as\s+soon\s+as|(?:the\s+)?next\s+time|whenever)\s+(?:i|i'm|we|we're|she|he|they|the|my|our|someone|somebody)\b
        | \bwhen\s+(?:i|we|she|he|they)\s+(?:leave|arrive|get|wake|go|finish|head)\b
        | \bwhen\s+(?:the|my|our)\s+\w+(?:\s+\w+)?\s+(?:opens?|closes?|finish(?:es)?|starts?|arrives?|rings?)\b
      /xi

      # The other half of an imperative, for the writes the verb list above
      # doesn't reach. COMMAND_REQUEST_RX is device vocabulary and it also arms
      # `retract_false_claim!`, where a false positive REWRITES a good reply —
      # so verbs that only matter to this gate get their own list rather than
      # being pushed into that one, where being wrong costs more.
      #
      # Without it, "Add something to my todo list in 2 minutes" never reaches
      # the gate at all, because "add" is not a device verb and never will be.
      WRITE_REQUEST_RX = /
        \A\s*(?:hey[\s,]+\w+[\s,]+)?
        (?:(?:please|can\s+you|could\s+you|would\s+you|go\s+ahead\s+and|go|just|let(?:'|\u2019)?s)\s+)*
        (?:add|put|remove|delete)
        # Same guard as above: the word after the verb is what separates an
        # order from a turn of phrase.
        \b(?!\s+(?:with|by|from|about)\b)
      /xi

      # The talents that mean LATER. One of these landing in the same turn says the
      # model understood the time, and nothing here should get in its way.
      # How a reply says a thing put on the clock this turn. The model was
      # reading these notes back as its reply: "Start the car in 40 minutes"
      # was answered "The car start is already on the clock. The tool came back
      # queued for 4:08 PM, so nothing more needs doing." - the notes' own words,
      # to someone hearing of it for the first time, which reads as a request
      # that was turned away.
      SAY_LATER = "Tell them in plain words what will happen and when, as you'd say it to them: " \
                  "\"I'll start the car at 4:08.\" They asked for it just now, so never say it was " \
                  "already set, and never mention a talent, a queue, or what came back.".freeze

      # What a call put on the clock for later is told, in place of its result.
      LATER_AT_NOTE = "Queued, not done yet: it happens on its own at that time. Say it as something that will " \
                      "happen then, never as done. Don't also set a timer or a schedule for it - that would do it " \
                      "twice. #{SAY_LATER}".freeze

      # The talents a held call is put on the clock with when it's one of these
      # (see Turn#clocked), and how short a verbless order is (Turn#short_order?).
      ARCANA_RUNNERS = %i[cast_spell cast_sigil invoke_spell].freeze
      SHORT_ORDER_WORDS = 6

      SCHEDULING_TALENTS = %i[
        schedule_reminder vow schedule_sigil alarm set_timer remind_when move_reminder
      ].freeze

      # Does this call actually put something on the clock? `set_timer` is the
      # one that has to be read rather than just named, because a BARE countdown
      # defers nothing. The shape to watch is an add plus a plain timer: the
      # timer IS the artifact of the mistake, and letting it stand in for
      # "the model understood the time" is what lets the write through. Only a
      # wait carrying the rest of the sequence counts.
      def self.defers?(name, arguments)
        name = name.to_sym
        return false unless SCHEDULING_TALENTS.include?(name)
        return true unless name == :set_timer

        args = arguments || {}
        wait = args[Familiar::Talents::WAIT_ARG.to_s].presence || args[Familiar::Talents::WAIT_ARG]
        # `cast` answers nil for a missing flag, and a predicate that answers
        # nil reads fine in an `if` and wrongly in everything else.
        ActiveModel::Type::Boolean.new.cast(wait).present?
      end

      # Did this call put the THING ITSELF on the clock?
      #
      # Every scheduler but one takes the payload and the time together, so
      # after it there is nothing left for this turn to do early. `set_timer` is
      # the exception and always has been: it carries no payload of its own, and
      # `then_continue` only says the rest of the sequence rides on the wait —
      # what the rest IS lives in the calls around it.
      def self.puts_on_clock?(name, arguments)
        name.to_sym != :set_timer && defers?(name, arguments)
      end

      # ...and did it open a wait for the rest to queue behind?
      def self.queues_rest?(name, arguments)
        name.to_sym == :set_timer && defers?(name, arguments)
      end

      # ---- a call that is for later ------------------------------------------

      # Whether a do-it-now call is really for later, and if so what it waits
      # on. nil runs it now.
      #
      # This is decided from the whole turn rather than from the order the model
      # happened to send its calls in, because that order is the thing that kept
      # going wrong. "Turn the TV off in 30" came back as the TV call and then a
      # 30 minute wait - so the TV went off at once and the wait rang over
      # nothing - and as the wait first and the TV call a round later, and as
      # the call on its own beside a time in the words. Each of those is caught
      # here, ahead of anything running:
      #
      # - the call carries its own `run_in_minutes` / `run_at`
      # - what they said IS a saved ritual, which runs instead
      # - a `then_continue` wait sits ahead of it, in this round or an earlier
      #   one, or after it with nothing else behind - the model reading the
      #   delay as a second thing to do rather than as when to do the first
      # - the words name a time, and nothing else this turn put it on the clock
      def later_for(call, timing)
        return { at: nil, unreadable: true } if timing == :unreadable
        return { at: timing, own: true } if timing
        return { at: nil, ritual: true } if outright_ritual && call[:name].to_sym != Familiar::Rituals::RUNNER
        if (wait = riding_wait(call))
          return { at: nil, wait: wait }
        end
        # A wait in this same round that this call isn't riding: the model put
        # it ahead of the wait, which is it saying this half is for now ("add
        # milk now, then in a minute add eggs").
        return nil if @round_wait&.dig(:ids)&.include?(call[:call_id])
        if (scheduler = clocked_by(call))
          return { covered: scheduler }
        end
        # "Do this now and that at 11" - something else in the reply is on the
        # clock, and this one is the half that's for now.
        return nil if @scheduled
        return nil unless deferred_command?

        { at: Familiar::DeferredTime.at(@inbound.body, user: @user) }
      end

      # Where each call sits in the order the model asked for things, and the
      # wait in this round if there is one. A wait from an EARLIER round holds
      # everything that comes after it.
      def note_round_wait(acting)
        @earlier_wait ||= @round_wait
        acting.each { |c| @order[c[:call_id]] ||= @order.size }
        @clocked_names ||= Set.new
        acting.each { |c|
          next unless self.class.puts_on_clock?(c[:name], c[:arguments])

          target = clock_target(c)
          @clocked_names << [target, c[:name].to_s] if target
        }

        idx = acting.index { |c| self.class.queues_rest?(c[:name], c[:arguments]) }
        @round_wait = idx && {
          call_id:  acting[idx][:call_id],
          index:    idx,
          ids:      acting.pluck(:call_id),
          # Nothing after it for it to hold, so what it was meant to hold is
          # what came before it. Familiar::ProposalBuilder#hoist_dangling_wait
          # reads the same shape for the calls that reach it.
          dangling: acting[(idx + 1)..].none? { |c| actionable?(c) },
        }
      end

      def riding_wait(call)
        return @earlier_wait if @earlier_wait

        wait = @round_wait
        return nil if wait.nil? || wait[:call_id] == call[:call_id]

        pos = wait[:ids].index(call[:call_id])
        return nil if pos.nil?

        pos > wait[:index] || wait[:dangling] ? wait : nil
      end

      def actionable?(call)
        name = call[:name].to_sym
        return false if read_talents.key?(name) || Familiar::SideEffects.handles?(name)
        return false if @opening&.include?(call[:call_id])

        talent = Familiar::Talents[name]
        talent.present? && (!Familiar::Talents.answers?(talent) || Familiar::Talents.acts?(talent))
      end

      # The scheduler in this turn that already puts THIS call on the clock -
      # `schedule_sigil` for the same spell beside the spell itself is the
      # model doing it twice, and only the scheduled one is wanted.
      def clocked_by(call)
        target = clock_target(call)
        return nil if target.nil?

        Array(@clocked_names).find { |name, _| name == target }&.last
      end

      def clock_target(call)
        args = (call[:arguments] || {}).transform_keys(&:to_s)
        (args["name"].presence || args["scope"]).to_s.downcase.squish.presence
      end

      # `run_in_minutes` / `run_at`, taken off the call. :unreadable when one was
      # given and can't be turned into a time to come - which is held, never
      # run: a call that said "later" and couldn't say when is still for later.
      def take_timing!(call)
        args = call[:arguments]
        return nil unless args.is_a?(Hash)

        keys = Familiar::Talents::TIMING_ARGS.flat_map { |k| [k, k.to_s] }
        given = args.select { |k, v| keys.include?(k) && v.present? }.transform_keys(&:to_sym)
        call[:arguments] = args.except(*keys) if args.keys.intersect?(keys)
        return nil if given.empty?

        minutes = given[Familiar::Talents::RUN_IN_ARG]
        return Time.current + minutes.to_f.minutes if minutes.to_f.positive?

        at = (Familiar::TalentContext.new(@user).resolve_time(given[Familiar::Talents::RUN_AT_ARG]) rescue nil)
        at.present? && at > Time.current ? at : :unreadable
      end

      # Hold it: checked the way a ritual step is, so a name that matches
      # nothing is said now rather than when the wait runs out, and nothing
      # about it happens yet.
      def hold_for_later(call, talent, later)
        args = Familiar::Talents.normalize_function_arguments(talent, call[:arguments])
        payload, errors = Familiar::Talents.validate_payload(talent, args, zone: Familiar::Day.zone(@user))
        raise errors.join("; ") if errors.any?

        talent[:confirm].call(payload, Familiar::TalentContext.new(@user, conversation: @conversation))

        entry = later.slice(:at, :own, :wait, :ritual).merge(call: call)
        # Asked for again a round later, after reading that it's queued - still
        # one thing to do, not two.
        again = @later.find { |e| e[:call][:name].to_s == call[:name].to_s && e[:call][:arguments] == call[:arguments] }
        if again && (again[:at] || again[:wait] || entry[:at].nil?)
          @later_ids << call[:call_id]
          return JSON.generate(later_note(again, later))
        end
        # The same call made again with a time on it replaces the one that had
        # none - that's the model answering the note below.
        if entry[:at]
          @later.reject! { |e|
            e[:at].nil? && e[:wait].nil? && e[:call][:name].to_s == call[:name].to_s &&
              clock_target(e[:call]) == clock_target(call)
          }
        end
        @later << entry
        @later_ids << call[:call_id]
        Rails.logger.info(
          "[Familiar::Oracle::Turn] holding #{call[:name]} for later on message=#{@inbound.id} " \
          "user=#{@user.id}: #{later.except(:wait).compact.inspect}",
        )
        JSON.generate(later_note(entry, later))
      rescue StandardError => e
        @failed << call[:call_id]
        JSON.generate(
          status: "failed",
          error:  e.message,
          note:   "Not done, and not held for later either - this call can't run as written.",
        )
      end

      def later_note(entry, later)
        if entry[:ritual]
          { status: "held", note: "Not done by hand. What they said is their saved ritual, and the ritual runs instead." }
        elsif entry[:wait]
          { status: "queued", note: "Queued behind the wait in this reply: it happens on its own when that wait is up. " \
                                    "Say it as something that will happen then, never as done. #{SAY_LATER}" }
        elsif entry[:at]
          { status: "queued", runs_at: Familiar::Clock.day_at(entry[:at], zone: @user.timezone), note: LATER_AT_NOTE }
        else
          reason = later[:unreadable] ? "The run_in_minutes / run_at on it couldn't be read as a time to come." : "They want it later, but not at a time that can be pinned down."
          { status: "held", note: "Held, NOT done. #{reason} Make this same call again with `run_in_minutes` or " \
                                  "`run_at`, or set_timer with then_continue: true for the delay. Never do it now." }
        end
      end

      def covered_output(later)
        JSON.generate(
          status: "covered",
          note:   "Not run now: #{later[:covered]} in this reply puts this on the clock. Nothing more to call for it. " \
                  "#{SAY_LATER}",
        )
      end

      # Every held call, put where it belongs among the turn's proposals.
      #
      # Riding a wait: placed right behind that wait, and Familiar::ProposalBuilder
      # queues it there - the same path a wait has always held an add_list_item
      # on, so it runs when the wait is up whichever order it was asked in.
      # With a time and no wait: put on the clock here (see clocked). With
      # neither: there is nothing honest to do with it, and it's marked failed so
      # a reply saying it's set up gets taken down.
      def with_later_calls(proposals)
        return proposals if @later.empty?

        ritual, later = @later.partition { |e| e[:ritual] }
        later = later.reject { |e| clocked_by(e[:call]) }
        # Held because what they said is a saved ritual. When that ritual
        # can't run after all, these are what they asked for and they go ahead.
        proposals += ritual.pluck(:call) unless ritual_runs?
        waits = proposals.select { |c| self.class.queues_rest?(c[:name], c[:arguments]) }.to_h { |c| [c[:call_id], c] }
        anchor = waits.values.first

        # A call carrying its own time goes on the clock for that time rather
        # than behind whichever wait happens to be in the reply.
        riding, loose = later.partition { |e|
          wait_id = (
            if e[:wait] && waits.key?(e[:wait][:call_id])
              e[:wait][:call_id]
            elsif !e[:own]
              anchor&.dig(:call_id)
            end
          )
          e[:wait_id] = wait_id
          wait_id.present?
        }
        timed, lost = loose.partition { |e| e[:at] }
        lost.each { |e| @failed << e[:call][:call_id] }

        placed = proposals + riding.pluck(:call)
        rank   = riding.to_h { |e| [e[:call][:call_id], [@order[e[:call][:call_id]].to_f, @order[e[:wait_id]].to_f + 0.5].max] }
        placed = placed.each_with_index.sort_by { |c, i| [rank.fetch(c[:call_id]) { @order.fetch(c[:call_id], Float::INFINITY).to_f }, i] }.map(&:first)
        timed.any? ? without_stray_countdown(placed, timed, riding) + clocked(timed) : placed
      end

      def ritual_runs?
        return true if @asked_ritual

        Familiar::Rituals.check_runnable!(outright_ritual, Familiar::TalentContext.new(@user, conversation: @conversation))
        true
      rescue StandardError
        false
      end

      # The Arcana runners go on as `schedule_sigil`, the scheduler built for
      # them, and a list add goes on as `schedule_list_items`, which waits on
      # the clock with no countdown in the window. Anything else waits behind
      # a countdown made for it, one per moment, each starting where the last
      # one ends.
      def clocked(timed)
        arcana, rest = timed.partition { |e| ARCANA_RUNNERS.include?(e[:call][:name].to_sym) }
        adds, rest = rest.partition { |e| e[:call][:name].to_sym == :add_list_item }
        out = arcana.map { |e| as_scheduled_sigil(e) } + adds.map { |e| as_scheduled_list_add(e) }

        far, near = rest.partition { |e| e[:at] > Time.current + Familiar::DeferredTime::MAX_AHEAD }
        far.each { |e| @failed << e[:call][:call_id] }

        from = Time.current
        near.sort_by { |e| e[:at] }.chunk_while { |a, b| (b[:at] - a[:at]).abs < 30 }.each_with_index { |group, i|
          seconds = (group.first[:at] - from).round
          out << {
            name:      :set_timer,
            call_id:   "later-wait-#{i}",
            arguments: { "seconds" => [seconds, 1].max, Familiar::Talents::WAIT_ARG.to_s => true },
          }
          out.concat(group.map { |e| e[:call] })
          from = group.first[:at]
        }
        out
      end

      def as_scheduled_sigil(entry)
        call = entry[:call]
        args = (call[:arguments] || {}).transform_keys(&:to_s).except("expect_result")
        at   = entry[:at].in_time_zone(@user.timezone).strftime("%Y-%m-%dT%H:%M:%S")
        { name: :schedule_sigil, call_id: "later-#{call[:call_id]}", arguments: args.merge("at" => at) }
      end

      def as_scheduled_list_add(entry)
        call = entry[:call]
        args = (call[:arguments] || {}).transform_keys(&:to_s)
        at   = entry[:at].in_time_zone(@user.timezone).strftime("%Y-%m-%dT%H:%M:%S")
        {
          name:      :schedule_list_items,
          call_id:   "later-#{call[:call_id]}",
          arguments: args.slice("list", "section").merge("items" => args["item"].to_s, "at" => at),
        }
      end

      # A countdown beside a call that's now on the clock for the same moment.
      # That timer was the model's way of saying "later", and left in it rings
      # like a kitchen timer at the hour the thing happens anyway - or, as a
      # wait with nothing behind it, sits in the window for hours holding
      # nothing.
      def without_stray_countdown(proposals, timed, riding)
        held = riding.pluck(:wait_id).to_set
        proposals.each_with_index.reject { |c, i|
          next false unless c[:name].to_sym == :set_timer

          holding = held.include?(c[:call_id]) || proposals[(i + 1)..].any?
          next false if holding && self.class.queues_rest?(c[:name], c[:arguments])

          ends = countdown_end(c[:arguments])
          ends && timed.any? { |e| (e[:at] - ends).abs <= 90 }
        }.map(&:first)
      end

      def countdown_end(arguments)
        args = (arguments || {}).transform_keys(&:to_s)
        return Time.current + args["seconds"].to_i if args["seconds"].to_i.positive?
        return Time.current + args["minutes"].to_i.minutes if args["minutes"].to_i.positive?

        Familiar::TalentContext.new(@user).resolve_time(args["ends_at"]) if args["ends_at"].present?
      rescue StandardError
        nil
      end

      # "When I get home, turn on the porch light, add milk and tell Chelsea."
      # One lookout holding three calls, made the way the model makes any call -
      # the alternative was a JSON array of steps written into one argument,
      # which is the ceremony that kept it from ever being used.
      #
      # The calls after the holder are held, in this round and every later
      # one. Calls BEFORE it in the same round are only held when they're the
      # do-it-now talents, because that is the order the model emits "turn on
      # the light when I get home" in - the time phrase read as a second thing
      # to do, after the first. Anything else ahead of it is a separate request
      # that happened to share the reply.
      def note_holder(acting)
        idx = acting.index { |c| holds_rest?(c) }
        return if idx.nil?

        @holder = acting[idx]
        @hold_before = acting[...idx].to_set { |c| c[:call_id] }
      end

      # Does this call hold the rest of the reply? See Familiar::Talents::HOLD_ARG.
      def holds_rest?(call)
        talent = Familiar::Talents[call[:name]]
        talent.present? && Familiar::Talents.holds_rest?(talent, (call[:arguments] || {}).transform_keys(&:to_sym))
      end

      def held?(call)
        return false if @holder.nil? || call[:call_id] == @holder[:call_id]

        name = call[:name].to_sym
        return false if read_talents.key?(name) || Familiar::SideEffects.handles?(name)
        return false if @hold_before.include?(call[:call_id]) && Familiar::Talents::IMMEDIATE_ACTION_TALENTS.exclude?(name)

        talent = Familiar::Talents[name]
        return false if talent.nil? || Familiar::Talents.internal?(talent) || !Familiar::Talents.ritual_step?(talent)
        # A lookup tells the model something it needs now, in this reply.
        return false if Familiar::Talents.answers?(talent) && !Familiar::Talents.acts?(talent)
        # Another scheduler is its own plan item, not a step of this one. A
        # wait is the exception: "then wait two minutes" inside the chain.
        return self.class.queues_rest?(name, call[:arguments]) if SCHEDULING_TALENTS.include?(name)

        true
      end

      # Checked the way a ritual step is, so a name that matches nothing
      # comes back now rather than when the garage opens.
      def hold_call(call)
        # A holder that also tells someone, or starts a timer of its own, can't
        # take steps as well - and finding out after the reply is too late to
        # say so. Its message belongs in the steps, as a `message_partner`.
        holder_args = (@holder[:arguments] || {}).transform_keys(&:to_s)
        clash = %w[notify timer].find { |key| holder_args[key].present? }
        raise "#{@holder[:name]} has `#{clash}` set, so it can't run steps too - drop it and make that a step" if clash

        ctx = Familiar::TalentContext.new(@user, conversation: @conversation)
        # The one spell it runs of its own is the first thing it does, so it
        # becomes the first step rather than a reason to refuse the rest.
        if holder_args["run"].present? && !@run_folded
          payload = { "name" => holder_args["run"], "args" => holder_args["run_args"].presence || {} }
          @held << Familiar::Rituals.sanitize_step({ "talent_name" => "cast_spell", "payload" => payload }, 1, ctx)
          @run_folded = true
        end

        row  = { "talent_name" => call[:name].to_s, "payload" => (call[:arguments] || {}) }
        step = Familiar::Rituals.sanitize_step(row, @held.length + 1, ctx)
        @held << step
        @held_ids << call[:call_id]
        JSON.generate(
          status: "held",
          note:   "NOT done now. This is step #{@held.length} of what #{@holder[:name]} runs when it fires. " \
                  "Say it as something that will happen then, never as done.",
        )
      rescue StandardError => e
        @failed << call[:call_id]
        JSON.generate(status: "failed", error: e.message, note: "Not held either - this step can't run as written.")
      end

      # The held calls become the holder's steps, after any it was given. A
      # holder that didn't make it leaves them with nothing to run them, and
      # they're marked failed - the model was told they were queued, and a
      # reply saying so is now the false claim the retraction is for.
      def with_held_steps(proposals)
        return proposals if @held.empty?

        holder = proposals.find { |c| c[:call_id] == @holder&.dig(:call_id) }
        if holder.nil?
          @failed.merge(@held_ids)
          return proposals
        end

        args  = (holder[:arguments] || {}).transform_keys(&:to_s)
        given = args["steps"].present? ? Familiar::Rituals.parse_rows(args["steps"]) : []
        args  = args.except(Familiar::Talents::HOLD_ARG.to_s, *(%w[run run_args] if @run_folded))
        args  = args.merge("steps" => JSON.generate(given + @held))
        proposals.map { |c| c.equal?(holder) ? c.merge(arguments: args) : c }
      end

      # Did they order something done AND say when? Both halves required: "at
      # 11" on its own is conversation, and "play the nap sound" on its own is
      # exactly what these talents are for.
      def deferred_command?
        return false if self_initiated?

        body = @inbound.body.to_s
        return false unless body.match?(COMMAND_REQUEST_RX) || body.match?(WRITE_REQUEST_RX) || short_order?(body)

        body = without_list_names(body)
        body.match?(DEFERRED_COMMAND_RX) || Familiar::DeferredTime.at(body, user: @user).present?
      end

      # A list named for a time ("Before Bed", "Tonight") is somewhere to put
      # things, so its name is taken out before the request is read for a when.
      # Longest first, so "Before Bed Kids" goes whole rather than leaving "Kids".
      def without_list_names(body)
        names = @user.lists.pluck(:name).compact_blank.sort_by { |name| -name.length }
        names.reduce(body) { |text, name| text.gsub(/\b#{Regexp.escape(name)}\b/i, " ") }
      end

      # "TV off in 30" is an order with no verb in it, and too short to be
      # anything else. A longer verbless sentence with a time in it ("my show
      # starts in 20, put the TV on") is as likely to be about now.
      def short_order?(body)
        body.split.length <= SHORT_ORDER_WORDS
      end

      # A reply that DECLINES is honest and must survive. "I can't reach the TV
      # from here" is the right answer when nothing ran, and retracting it would
      # replace a real answer with a shrug.
      DENIAL_RX = /
        \b(?:can(?:'|\u2019)?t|cannot|couldn(?:'|\u2019)?t|won(?:'|\u2019)?t|unable|no\s+way\s+to)\b
        | \b(?:don(?:'|\u2019)?t|do\s+not|didn(?:'|\u2019)?t)\s+(?:have|see|find)\b
        | \b(?:isn(?:'|\u2019)?t|not)\s+(?:wired|set\s+up|hooked|connected|available)\b
      /xi

      # Byte's own sound effect for having just flipped something physical. In
      # every one of the 18 times it has appeared in prod it sat on a claim
      # about a device — lights, monitors, blinds, the printer — and never on
      # ordinary conversation. It is the one completion marker the persona OWNS
      # rather than one a regex has to guess at, so it can't be dodged by
      # renaming the noun, which is how the claim regex keeps getting walked
      # past. "Good night" is not an imperative and has no verb to match, but
      # it comes back "Total darkness, and the monitors are out. *click* 💙"
      # off a single call with nothing run.
      CLICK_RX = /\*click\*/i

      # It belongs HERE and not in COMPLETION_CLAIM_RX because the same sentence
      # is the right answer to "did you turn the lights off?" — reporting a
      # state Familiar set earlier, with correctly nothing running this turn.
      # Asking is the whole difference, and unlike the reply, the question is
      # unambiguous.
      QUESTION_RX = /
        \?
        | \A\s*(?:is|are|was|were|did|do|does|can|could|will|would|has|have|had|
                  how|what|when|where|why|which|who)\b
      /xi

      # An order to HAND SOMETHING OVER, aimed at the person already being
      # spoken to. The reply IS the delivery, so there is no call to miss and
      # nothing for a retraction to be right about.
      #
      # "Can you send me a link to my Doctor list?" answered WITH the link gets
      # that answer replaced by "Nothing actually ran. Want me to have another
      # go at it?" It costs two extra
      # rounds on the way there too, because the same predicate arms the
      # corrective nudge — which told the model to call a talent for something no
      # talent does.
      #
      # `send`, `tell` and `show` are in COMMAND_REQUEST_RX for "text Chelsea"
      # and "tell Eve I'm running late", where the recipient is somebody else
      # and a talent really is the only way it reaches them. **`me` is the whole
      # difference**, which is why this reads the object rather than the verb.
      #
      # Nothing is lost by standing down here. This arm never reads the reply
      # for an assertion - it infers the failure from the request alone - so a
      # reply that genuinely lies about a delivery ("sent that to your phone")
      # is still caught by SILENT_TURN_CLAIM_RX, which has `sent` in it.
      #
      # `text` and `message` stay OUT: those name a channel rather than an act
      # of telling, and "text me the address" really does want an SMS.
      HANDOVER_REQUEST_RX = /
        \b(?:send|give|show|tell|read|share|link)\s+
        (?:me|us)\b
      /xi

      def asked_about_state?
        return false if self_initiated?

        self.class.state_question?(@inbound.body)
      end

      # They asked how things stand, and the turn went and looked. The reply is
      # then a report of what the record says, written in the record's own
      # words: "Where was I Oct 27?" comes back as a day of events, and a day
      # of events is full of "logged" and "recorded" about things that
      # happened weeks ago. Read as claims about this turn, the whole answer is
      # nudged, started over and finally replaced by "nothing ran", which is
      # true and answers nothing.
      #
      # Both halves are load-bearing. A question answered from memory can still
      # be a made-up "yep, logged it", and an order that only looked things up
      # still owes the thing it ordered.
      def answered_from_record?
        @looked_up && asked_about_state?
      end

      # A call that reads and changes nothing.
      def lookup?(name)
        return true if read_talents.key?(name)

        talent = Familiar::Talents[name]
        Familiar::Talents.answers?(talent) && !Familiar::Talents.acts?(talent)
      end

      # Did they order something done, and did the reply act like it happened?
      #
      # Two ways in. Either the REQUEST was an imperative, or the reply carries
      # Familiar's own tell for having done a physical thing and the request wasn't
      # a question. Whether anything actually RAN is the caller's half, and it's
      # the same three-part test the reply-text guard uses. A reply that asks a
      # question back or says it can't is doing the right thing with a command
      # it couldn't carry out.
      def commanded_action_unanswered?(body)
        return false if self_initiated?
        return false if body.to_s.strip.empty?
        return false if body.match?(SOLICITS_INFO_RX) || body.match?(DENIAL_RX)
        return false if @inbound.body.to_s.match?(HANDOVER_REQUEST_RX)
        return true if @inbound.body.to_s.match?(COMMAND_REQUEST_RX)

        body.match?(CLICK_RX) && !@inbound.body.to_s.match?(QUESTION_RX)
      end

      # HARD CHECK: never let a reply claim it did something when nothing ran.
      #
      # The prompt covers this at length (tense discipline, the three levels), but
      # prompt rules are guidance and this one has already broken twice in prod:
      # "You got it, checking that off." against an unresolvable chore, and
      # "Timer's set for 5 minutes." with no set_timer call at all. Claiming a
      # thing happened when it didn't is the single worst failure mode for
      # something whose job is keeping a record, because there's no signal that
      # anything went wrong.
      #
      # The reply asserts completion AND nothing executed. What a pending row
      # changes is the CORRECTION, not whether one is needed.
      #
      # This used to bail out entirely on a pending row, reasoning that a
      # checkbox is visible on its own so a wrong tense above it is only a tone
      # bug. What that costs: "I pulled the front flower bed reminder down so it
      # won't keep bugging you!" sitting above an untapped cancel_reminder. A
      # checkbox is only visible to someone still looking for one, and a
      # sentence saying the thing is already handled is precisely the
      # instruction to stop looking. It never gets tapped, and it fires again the
      # next morning.
      #
      # So a pending row earns PENDING_BODY instead of an exemption. The
      # :commanded arm is the one that still steps aside for it: that arm infers
      # a failure from the REQUEST being an imperative, and a proposal waiting on
      # screen is an answer to one, so "here's that ready to go" must survive.
      def retract_false_claim!(result)
        body    = @reply.body.to_s
        pending = pending_rows?(result)
        kind    = unbacked_claim(body) || (:commanded if !pending && commanded_action_unanswered?(body))

        # A wait holding nothing is its own evidence, and it takes precedence
        # over whatever the phrasing arms made of the words.
        #
        # No regex reaches this shape. "Whisper's nap sound is queued for 2
        # minutes" names no record, claims no completion and promises nothing in
        # the future tense the arms recognise - it describes a queue, and the
        # queue is the thing that isn't there. The machinery already knows, so
        # asking the sentence is the wrong question: every `then_continue` wait
        # in the history that came back empty was a reply promising a sequence
        # that did not exist.
        kind = :empty_wait if result[:empty_wait] && !pending

        # A claim about one thing in particular, still standing after its
        # corrective round. On a turn where something else ran, the rest of the
        # reply is true, so the claim is corrected underneath rather than the
        # whole reply going.
        hits = unbacked_claims(body)
        return correct_claims!(body, hits) if hits.any? && executed_anything?(result)

        # The gate FIRST, so the broad arm below only ever sees a turn that
        # touched nothing. Everything under here already assumed that; it was
        # just being asked after the phrasing rather than before it, which meant
        # the phrasing was doing work the machinery had already done.
        return if executed_anything?(result)

        kind ||= (:named if hits.any?)

        # A briefing executes nothing BY CONSTRUCTION, so that gate is open on
        # every one of them, every morning - and it ate two of Eve's whole,
        # leaving "This one hasn't actually happened" where her day should have
        # been. Nothing in the words was wrong; the second day carried no repairs
        # at all and was retracted just the same.
        #
        # A briefing makes no claim about Familiar having acted, because it is handed
        # nothing to act with. See `start_over?`, which stands the same three arms
        # down for the same reason.
        return if today_briefing?

        # Nothing ran, nothing is waiting on a tap, and the reply is written in
        # the voice of having acted. See SILENT_TURN_CLAIM_RX - this is the arm
        # that doesn't need a new alternative every time the model finds a new
        # way to say it.
        kind ||= (:silent if !pending && self.class.silent_turn_claim?(body, asked: asked_about_state?))
        return if kind.nil?
        # Everything below assumes the claim is about THIS turn, which is why
        # "nothing executed" reads as "nothing happened". A turn that fetched
        # `recent_actions` is answering from the record instead, and the true
        # answer to "did you do that?" is frequently a completion sentence about
        # an EARLIER turn: "yep, logged it at 6:03." Same carve-out QUESTION_RX
        # makes for "did you turn the lights off?", extended to the case where
        # Familiar went and looked rather than being asked outright — which
        # CHECK_ACTIONS_NUDGE now pushes it into on every disputed action.
        #
        # `:call` is the one kind that does NOT get it. Those name this turn -
        # "I did try now", "I hit the wrong one just now" - so the action log is
        # what the sentence is misreading rather than what backs it: these go
        # out on a turn that HAS read `recent_actions` and then describes a call
        # that is not in them.
        # `:empty_wait` joins `:call` in not getting it, and for the same reason:
        # the wait is THIS turn's, so the action log has nothing to say about it.
        # `:named` has already made this call for itself, in unbacked_claims.
        # A question answered out of the record stands on the same footing as
        # the action log: see answered_from_record?.
        from_record = @read_actions || answered_from_record?
        return if from_record && [:call, :empty_wait, :named].exclude?(kind)

        Rails.logger.warn(
          "[Familiar::Oracle::Turn] retracted unbacked #{kind}" \
          "#{" over a pending row" if pending} " \
          "on message=#{@reply.id} user=#{@user.id}: #{body.truncate(160).inspect}",
        )
        metadata = (@reply.metadata || {}).merge("retracted_claim" => true)
        metadata["unbacked_claims"] = hits.map { |hit| hit.claim.target } if hits.any?
        @reply.update!(body: retraction_body(kind, pending, result), metadata: metadata)
      end

      # The targets go on the reply so the audit can find each one and say
      # whether its entry needs widening or narrowing.
      def correct_claims!(body, hits)
        Rails.logger.warn(
          "[Familiar::Oracle::Turn] corrected unbacked #{hits.map { |hit| hit.claim.target }.join(", ")} " \
          "on message=#{@reply.id} user=#{@user.id}: #{body.truncate(160).inspect}",
        )
        corrections = hits.map { |hit| format(CLAIM_CORRECTION, did: hit.claim.did) }
        @reply.update!(
          body:     [body.rstrip, *corrections].join("\n\n"),
          metadata: (@reply.metadata || {}).merge("unbacked_claims" => hits.map { |hit| hit.claim.target }),
        )
      end

      # The words for a bubble whose own can't stand: blank, or claiming what
      # nothing on the card did.
      #
      # A turn that put a "Which one?" up has understood perfectly, and the
      # question is sitting right under the bubble. FALLBACK_BODY there says it
      # didn't follow, over four questions showing it did.
      def stand_in_body(nothing)
        return ASKED_BODY if nothing && @asked_choice
        return FALLBACK_BODY if nothing

        @ran_out ? RAN_OUT_BODY : "Here you go:"
      end

      # Every branch below is on a turn where nothing executed - `retract_false_claim!`
      # gates on that before it gets here - so FALLBACK_BODY ("I don't quite
      # follow, can you give me a little more to go on?") was the wrong apology
      # in every one of them. The request was understood perfectly; it just
      # didn't happen, and asking them to rephrase puts the failure on them.
      # It stays the fallback for an EMPTY reply, which is what it was written
      # for.
      def retraction_body(kind, pending, result=nil)
        return pending_retraction(result) if pending
        return EMPTY_WAIT_BODY if kind == :empty_wait
        return NO_CALL_BODY if kind == :call
        return refused_body if @refused
        return UNDONE_BODY if kind == :commanded

        SILENT_BODY
      end

      # Nothing ran because a call was turned away, and the reason it was is
      # the one useful thing left to say: a stock "nothing ran" leaves them
      # guessing between a typo, a broken device and Familiar misreading them.
      def refused_body
        # The first sentence: anything after it is advice to the model.
        reason = @refused.to_s.squish.split(/(?<=[.!?])\s/).first.to_s
        format(REFUSED_BODY, reason.sub(/[.!]+\z/, ""))
      end

      # A retraction on a turn FAMILIAR started still has to say what it is about.
      #
      # PENDING_BODY names nothing, which is fine on a turn they started: their
      # own message is right above it and the card is right below. On a
      # self-initiated one it is the whole of the notification. The push for
      # "Canceled event: Interview with Reserv" came out as "Almost - I've got
      # that ready right below, it just needs your tap", which on a lock screen
      # could be any of the applications he has open.
      #
      # The row's LABEL rather than its sublabel: a label is built to name the
      # record and the beat ("Cancelled - Reserv"), where a sublabel carries the
      # sender's own words truncated and can be anything at all.
      def pending_retraction(result)
        return PENDING_BODY unless self_initiated?

        row   = buttons(result).detect { |b| b["status"].to_s == "pending" }
        about = row && (row["label"].presence || row["sublabel"].presence)
        return PENDING_BODY if about.blank?

        format(PENDING_ABOUT_BODY, about: about.to_s.strip.delete_suffix("."))
      end

      # A turn that DID the work and then said it hadn't. The mirror of
      # `retract_false_claim!`, and see DENIAL_CORRECTION for what it cost.
      #
      # Narrow on purpose, because the PARTIAL turn is the ordinary shape and is
      # honest - "timer's set, but I couldn't reach the TV" has a real miss in
      # it, and a correction stapled to that would be the wrong fact. So every
      # row on the card has to have executed, nothing may be waiting on a tap,
      # and nothing may have failed to resolve. What's left is a turn where all
      # of it landed and the words over the top deny it.
      #
      # Rows only. `@acted` and `auto_ran` also mean something ran, but an
      # acting answering talent that RETURNS a miss ("couldn't get a frame") is
      # a completed call reporting a failure, and that reply is correct.
      SELF_DENIAL_RX = /
          \bi\s+did\s*n['\u2019]?t\s+(?:actually\s+|quite\s+|really\s+)?
            (?:get|do|manage|finish|land|pull|make)\b
        | \bnot\s+going\s+to\s+pretend\b
        | \bi\s+tripped\s+over\b
        | \bnothing\s+(?:changed|happened|went\s+through|actually\s+ran)\b
        | \b(?:it|that|this)\s+(?:did|does)\s*n['\u2019]?t\s+(?:go\s+through|land|take|stick)\b
        | \bi\s+have(?:\s*n['\u2019]?t|\s+not)\s+(?:changed|touched|moved|done)\s+anything\b
      /xi

      def correct_false_denial!(result)
        return if @failed.any? || pending_rows?(result)
        return unless @reply.body.to_s.match?(SELF_DENIAL_RX)

        ran = fully_executed_labels(result)
        return if ran.empty?

        Rails.logger.warn(
          "[Familiar::Oracle::Turn] corrected a false denial on message=#{@reply.id} " \
          "user=#{@user.id} over #{ran.inspect}: #{@reply.body.to_s.truncate(160).inspect}",
        )
        @reply.update!(
          body:     "#{@reply.body.to_s.rstrip}\n\n#{format(DENIAL_CORRECTION, ran.to_sentence)}",
          metadata: (@reply.metadata || {}).merge("corrected_denial" => true),
        )
      end

      # Every row on the action card, and only when every one of them ran.
      def fully_executed_labels(result)
        rows = buttons(result)
        return [] if rows.empty? || rows.any? { |b| b["status"].to_s != "executed" }

        rows.filter_map { |b| b["label"].to_s.strip.presence }.uniq
      end

      # Something genuinely ran: an acting answering talent settled inside the
      # turn, a level-1 talent fired, or a level-2 row came back executed. A
      # "failed" or "partial" row explicitly does NOT count.
      #
      # Nor does a WAIT that came back holding nothing. `set_timer` with
      # `then_continue: true` runs for real - the countdown exists - but its
      # only job is to hold the rest of the reply back, and one that deferred
      # nothing deferred nothing. The reply above it says the thing is queued,
      # no queue exists, and the countdown then rings at them at the hour the
      # thing was supposed to happen. `auto_ran` alone vouched for that, which
      # is how "Whisper's nap sound is queued for 2 minutes" stood with no call
      # behind it and the sound never played.
      #
      # Familiar::ProposalBuilder sets `empty_wait` only when nothing else ran, so
      # a wait alongside real work still vouches for the turn.
      def executed_anything?(result)
        return true if @acted
        return true if result[:auto_ran] && !result[:empty_wait]

        buttons(result).any? { |b| b["status"].to_s == "executed" }
      end

      # Did this turn get where it was going? Two signals, and the second is the
      # one that matters most often.
      #
      # A call in `@failed` is machinery saying so. But a talent can run start to
      # finish and STILL report a miss — a sigil that returns "couldn't
      # get a frame" completed perfectly as far as the talent layer can tell, and
      # that is exactly the turn that wore the wrong face. Only the words know.
      #
      # Which is why this reads them, narrowly, and only ever to point the
      # automatic face the other way. A false positive costs a `sad` where a
      # `happy` was due on a turn the model declined to have an opinion about —
      # the same size of mistake, not a new one — and the model leading with its
      # own marker skips this entirely.
      # Curly and straight apostrophes both, because the model writes curly ones
      # and writes "couldn\u2019t" for this. `can\u2019t` excludes a following "wait" —
      # "I can\u2019t wait to hear how it goes" is the opposite of a setback and the
      # one cheerful phrase that would otherwise land in here.
      SETBACK_RX = /
          \bi\s+could\s*(?:not|n['\u2019]t)\b
        | \bi\s+ca(?:nnot|n\s*not|n['\u2019]t)(?!\s+wait)\b
        | \bwas\s*(?:not|n['\u2019]t)\s+able\b
        | \b(?:did|does)\s*(?:not|n['\u2019]t)\s+(?:work|go\s+through)\b
        | \bno\s+luck\b
        | \bwent\s+wrong\b
        | \bnothing\s+came\s+back\b
      /xi

      def landed?
        return false if @failed.any?

        !@reply&.body.to_s.match?(SETBACK_RX)
      end

      # A posted form is a pending row in every sense that matters here: it's
      # visible, it's waiting on them, and the reply above it is allowed to say
      # so without being retracted.
      def pending_rows?(result)
        return true if Array(result[:forms]).any?

        buttons(result).any? { |b| b["status"].to_s == "pending" }
      end

      def buttons(result)
        Array(result[:action]&.buttons)
      end

      def build_proposals(proposals)
        proposals = with_held_steps(proposals)
        return { action: nil, auto_ran: false, forms: [] } if proposals.empty?

        markers = proposals.flat_map { |call|
          talent  = Familiar::Talents[call[:name]]
          payload = Familiar::Talents.normalize_function_arguments(talent, call[:arguments])
          # A ritual run is a stand-in for the steps it names. Swapping it here,
          # rather than letting it execute and fan out on its own, means the
          # steps reach ProposalBuilder as ordinary markers — so they order,
          # gate, and wait exactly like the same calls typed out by hand.
          Familiar::Rituals.expand(@user, talent, payload) ||
            [{
              talent_name:       call[:name],
              payload:           payload,
              ran:               ran_now[call[:call_id]],
              resolve_after_tap: (true if after_tap.include?(call[:call_id])),
            }.compact]
        }
        markers = drop_lone_questions(markers)
        return { action: nil, auto_ran: false, forms: [] } if markers.empty?

        Familiar::ProposalBuilder.create(user: @user, message: @reply, markers: markers)
      end

      # An `ask_me` with no step behind it holds nothing, so its answer is
      # filed under a name no step reads and the form goes nowhere. When the
      # reply already asks in words, a typed answer comes back as an ordinary
      # turn, which is the one place an answer to it can land. A reply that
      # asks nothing keeps the form, since it is then the only question.
      def drop_lone_questions(markers)
        return markers unless @reply.body.to_s.include?("?")

        markers = markers.dup
        markers.pop while markers.last&.dig(:talent_name).to_s == "ask_me"
        markers
      end

      # Resolve the transient `thinking` overlay set at turn start, and hand the
      # face to Familiar::Sentiment, which reads what kind of moment this is and
      # picks the nearest face to it. That is the WHOLE mood system now: the
      # model used to lead its reply with a `[[mood:]]` marker, or call
      # `set_mood`, and both are gone.
      #
      # `acted` and `landed` are passed through rather than deciding anything
      # here: they say whether the thing worked, which blends the reading toward
      # the miss faces - a gleeful laugh over "I couldn't get a frame from the
      # backyard camera" - without pretending to know the room.
      #
      # `unprompted` has to be passed for the same reason: a seed is hidden, so
      # by the time the reading runs there is nothing in the thread to tell a
      # turn nobody started from one they did. See
      # Familiar::Sentiment::UNPROMPTED_NOTE for what the reading does with it.
      #
      # Asynchronous, so the reply is never waiting on it.
      def settle_expression(acted: false, landed: true)
        unprompted = self_initiated?.present?
        Familiar::Sentiment.later(
          @conversation,
          acted:        acted,
          landed:       landed,
          unprompted:   unprompted,
          mood_session: (@client.mood_session if @client.respond_to?(:mood_session)),
        )
        Familiar::ExpressionState.settle!(@conversation)
      rescue StandardError => e
        Rails.logger.warn("[Familiar::Oracle::Turn] settle failed: #{e.class}: #{e.message}")
      end

      # Framing the model was given to READ and echoed back into what it SAYS.
      # Both get stripped rather than shown, and both get logged: a marker means
      # some prompt section still teaches the retired protocol, and a relay
      # bracket means Familiar imitated a bridged message instead of sending one.
      def display_body(text)
        raw   = text.to_s
        all   = {
          marker:  STRAY_MARKER_RX,
          relay:   RELAY_FRAMING_RX,
          form:    FORM_FRAMING_RX,
          standin: ACTION_STANDIN_RX,
          call:    TOOL_CALL_LEAK_RX,
        }
        stray = all.select { |_kind, rx| raw.match?(rx) }
        # A fenced block is the one place a JSON object is there on purpose. He
        # asks about his own system, so an answer quoting the shape of a
        # attunement's data is a real reply, and scrubbing it would be the fix
        # doing more damage than the fault. Across 60 days, every inbound
        # message with a JSON object at the start of a line was fenced except
        # one - 5662, this incident.
        stray.delete(:call) if raw.include?("```")
        stray.each { |kind, rx| Rails.logger.warn("[Familiar::Oracle::Turn] stray #{kind} in output: #{raw[rx]}") }

        cleaned = stray.each_value.reduce(raw) { |body, rx| body.gsub(rx, "") }
        dedupe_paragraphs(dashes(cleaned).gsub(/\n{3,}/, "\n\n").strip)
      end

      def dashes(body)
        self.class.normalize_dashes(body)
      end

      # Drop a paragraph that repeats one already said.
      #
      # Familiar::Oracle::Client does this too, across the message parts of a response
      # — but it compares them BEFORE the markers come off, and a response whose
      # parts differ only by a `[[mood:...]]` prefix therefore isn't caught.
      # "Turn the tv off" can come back as "Kk! TV's off." twice, the two parts
      # identical except that the first carried a mood marker that is
      # stripped four lines above this. Once it's gone they're the same sentence,
      # and the person reads it, reads it again, and learns nothing the second
      # time.
      #
      # So the check belongs HERE as well, after every normalization, which is
      # also the last point before the body is broadcast. A single part that
      # simply repeats itself is caught by the same pass.
      #
      # Exact match is not enough on its own. The same retraction comes back
      # twice, reworded in the middle: "it's still sitting in home
      # already, so there wasn't anything to move" and "it's already in home,
      # so there wasn't anything to move", opening and closing identically. To
      # a reader that is one sentence said twice; to `==` it is two sentences.
      # A model redrafting mid-response produces exactly this shape.
      def dedupe_paragraphs(body)
        kept = []
        body.split(/\n{2,}/).filter_map { |para|
          para = para.strip
          next nil if para.empty?
          next nil if kept.any? { |seen| restatement?(seen, para) }

          kept << para
          para
        }.join("\n\n")
      end

      # Two paragraphs saying the same thing. Word-level Sørensen–Dice over the
      # bare words, so punctuation, casing and a few swapped words don't hide a
      # repeat.
      #
      # The threshold is deliberately high and the floor deliberately exists:
      # short replies ARE mostly stock phrases, and "Okie!" against "Ok!" or
      # "Done." against "Done!" must stay two separate things whenever Familiar
      # genuinely meant both. Below eight words this stays out of the way and
      # exact match (which already ran) does the work.
      SIMILAR_ENOUGH = 0.8
      MIN_COMPARABLE = 8

      # Containment is the hole under the floor. "Sure thing, what time later?"
      # followed by "What time later?" — five words and three, so
      # Dice never ran, and the two aren't identical. A LATER paragraph whose
      # words appear as a contiguous run inside an EARLIER one adds nothing the
      # earlier one didn't already say. Directional on purpose: the other way
      # round ("Water the plants" then "Water the plants at 5") is the second
      # paragraph adding to the first, and both belong.
      MIN_CONTAINED = 3

      def restatement?(a, b)
        return true if a.casecmp?(b)

        left, right = words_of(a), words_of(b)
        return true if contained?(left, right)
        return false if left.size < MIN_COMPARABLE || right.size < MIN_COMPARABLE

        overlap = left.tally.sum { |word, n| [n, right.count(word)].min }
        (2.0 * overlap / (left.size + right.size)) >= SIMILAR_ENOUGH
      end

      # Is `later` a contiguous run of words inside `earlier`? Floored so
      # "Okie!" against "Ok!" — the pair the size guard exists to protect —
      # stays two separate things.
      def contained?(earlier, later)
        return false if later.size < MIN_CONTAINED || later.size > earlier.size

        earlier.each_cons(later.size).any? { |run| run == later }
      end

      def words_of(para)
        para.downcase.scan(/[\p{L}\p{N}']+/)
      end

      # ---- progress ----------------------------------------------------------

      # One line per tool call, pushed to the bubble as it happens.
      #
      # Deliberately NOT persisted. These describe a turn in flight and mean
      # nothing once it lands, so they ride on the broadcast only: the reply row
      # never holds them, finalize has nothing to clear, and a reload mid-turn
      # simply shows the placeholder it always did.
      def note_progress(name, args=nil)
        @steps ||= []
        phrase = Familiar::Progress.phrase_for(name, args)
        return if phrase.nil?
        # A round that repeats a call (the model restating itself) would
        # otherwise stutter the same line twice.
        return if @steps.last == phrase

        @steps << phrase
        broadcast(@reply, steps: @steps)
      end

      def broadcast(message, steps: nil)
        wire = message.as_wire
        wire = wire.merge(metadata: (wire[:metadata] || {}).merge("steps" => steps)) if steps.present?
        MonitorChannel.broadcast_to(@user, {
          id:      :familiar,
          channel: :familiar,
          data:    { kind: :message, message: wire },
        })
      rescue StandardError => e
        Rails.logger.warn("[Familiar::Oracle::Turn] broadcast failed: #{e.class}: #{e.message}")
      end
    end
  end
end

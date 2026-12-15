module Familiar
  # Takes the model's proposal tool calls (see Familiar::Oracle::Turn, which maps each
  # `function_call` to `{ talent_name:, payload: }`), validates them against
  # the talent registry, dedups/merges by talent.merge_key, and attaches ONE
  # ConversationAction (multi_select: true) to the given Familiar reply message.
  # Each button row in the action carries { id, label, talent_name, payload,
  # status: "pending", count } — everything the executor needs to run and
  # everything the client needs to render.
  module ProposalBuilder
    module_function

    # How long a proposal checklist stays tappable. Long, because it lives in
    # the thread — the person may confirm it minutes or hours later.
    PROPOSAL_TTL = 3.days

    # The invisible action a WAIT parks its queue on, keyed to the timer that
    # will release it. Never mirrored into message metadata: there's nothing to
    # tap, and the countdown is already on screen.
    TIMER_GATE = "familiar_timer_gate".freeze

    # The same idea for a question put to another person: invisible, keyed to
    # the relay whose answer will release it.
    RELAY_GATE = "familiar_relay_gate".freeze

    # How long a sequence will wait on someone else to answer. A clock always
    # finishes; a person may simply not reply, and the rest of the sequence
    # can't sit pending forever waiting to find out.
    AWAIT_TTL = 3.days

    # Step kinds that never merge with a neighbour of the same kind: each one is
    # a separate wait, so "wait, X, wait, Y" has to nest rather than collapsing
    # into one wait with two things behind it.
    SOLO_KINDS = [:timer, :relay].freeze

    # Returns { action: <ConversationAction or nil>, auto_ran: <bool> } so the caller
    # can pick the right expression: something to confirm (action present) vs
    # something already done (auto_ran) vs nothing.
    #
    # Whatever these calls schedule is one plan (see Familiar::Plan).
    def create(user:, message:, markers:)
      Familiar::Plan.within(message) { compose(user: user, message: message, markers: markers) }
    end

    def compose(user:, message:, markers:)
      return { action: nil, auto_ran: false, forms: [] } if markers.blank?

      # Build validated per-marker proposals.
      raw = markers.filter_map { |m|
        talent = Familiar::Talents[m[:talent_name]]
        next nil if talent.nil?
        # A talent for a feature this person doesn't have is dropped exactly like
        # an unknown one. The model was never offered it, so this only fires on
        # a stale ritual or a hand-built marker — either way it must not run.
        next nil unless Familiar::Features.allows_talent?(user, talent)
        # An answering talent reports to the MODEL, during the turn, and Turn
        # keeps it out of the proposals for exactly that reason (see
        # Turn#proposal?), so reaching here means a RITUAL — a saved step, run
        # by a button press, with no model turn behind it.
        #
        # Only the ones that answer and do NOTHING ELSE are dropped. A lookup
        # has nobody to report to here, and running it would chip a query
        # nobody can read. But `cast_sigil` and `print_again` also ACT,
        # and a ritual is exactly the case where that's the whole point: the
        # person tapped a button labelled "Yoga Lamp" and meant the lamp.
        #
        # Dropping those was silent and total: a ritual whose only step is a
        # `cast_sigil` loses every step on every tap, and the only reply
        # is "Nothing in it could run just now - what it points at might be
        # gone", which points at the device instead of at this line.
        # The talents didn't change under it either; they gained `answers: true`
        # so they could report mid-turn, and that quietly retired every ritual
        # built on them.
        next nil if Familiar::Talents.answers?(talent) && !Familiar::Talents.acts?(talent)

        # Already ran during the turn (see Turn#run_now!): its row is built
        # from what came back, and nothing about it is checked or run again.
        if m[:ran]
          next {
            talent:    talent,
            payload:   m[:ran][:payload],
            args:      m[:payload],
            count:     m[:ran][:outcomes].size,
            merge_key: safely { talent[:merge_key].call(m[:ran][:payload]) } || SecureRandom.uuid,
            ran:       m[:ran],
          }
        end

        payload, errors = Familiar::Talents.validate_payload(talent, m[:payload], zone: Familiar::Day.zone(user))
        next nil if errors.any?
        next nil unless Familiar::Features.allows_payload?(user, talent, payload)

        # Names something a checkbox earlier in the turn will make, so it can't
        # be looked up until that is tapped (see rehydrate_calls).
        if m[:resolve_after_tap]
          next {
            talent:            talent,
            payload:           payload,
            args:              payload,
            count:             payload[Familiar::Talents::COUNT_ARG] || 1,
            merge_key:         SecureRandom.uuid,
            resolve_after_tap: true,
          }
        end

        # A form talent's confirm is its PRE-SUBMIT gate and runs when the person
        # sends. Running it here rejects a half-filled form for being half-filled
        # — which is the entire thing a form exists to let them finish. Its
        # `fields` proc resolves it instead, inside FormAction.post!.
        if Familiar::Talents.form?(talent)
          next { talent: talent, payload: payload, count: 1, merge_key: safely { talent[:merge_key].call(payload) } || SecureRandom.uuid }
        end

        ctx = Familiar::TalentContext.new(user, conversation: message.conversation)
        confirm = safely { talent[:confirm].call(payload, ctx) }
        next nil if confirm.nil?

        resolved_payload = payload.merge(confirm[:resolved] || {})
        {
          talent:    talent,
          payload:   resolved_payload,
          # What was ASKED for, before confirm resolved names into ids. Kept
          # alongside because the two answer different questions: the resolved
          # payload is what to run now, and this is what the request meant —
          # which is the only half worth saving into a Ritual, since a
          # `spell_id` captured today points somewhere else next month.
          args:      payload,
          count:     payload[Familiar::Talents::COUNT_ARG] || 1,
          merge_key: safely { talent[:merge_key].call(resolved_payload) } || SecureRandom.uuid,
        }
      }

      return { action: nil, auto_ran: false, forms: [] } if raw.empty?

      # Merge duplicates by merge_key. Count sums; payload takes the first.
      # Calls that already ran only merge with each other, and their row then
      # holds every run, so unticking it takes all of them back.
      groups = raw.group_by { |p| [p[:ran].present?, p[:merge_key]] }
      merged = groups.values.map { |group|
        first = group.first
        total_count = group.sum { |g| g[:count] }
        ran = ({ payload: first[:ran][:payload], outcomes: group.flat_map { |g| g[:ran][:outcomes] } } if first[:ran])
        first.merge(count: total_count, ran: ran).compact
      }

      # ORDER matters, not just level. "Move it to Ours and let her know"
      # produces add_agenda_item (level 3, a checkbox) plus message_partner
      # (level 1, fires on arrival). Splitting purely on level runs them
      # backwards — the other person is told the event moved before the checkbox
      # is tapped, and would be told even if it never was.
      #
      # So the calls become ordered STEPS (see build_steps). Everything up to and
      # including the first GATE — the first thing that has to finish before the
      # rest can honestly happen — goes out now; everything after it rides on
      # that gate and lands when it resolves (see advance_queue!). split_at_gate
      # leaves the gate as the last step of `head`, so it's the only step handed
      # anything to carry, and a level-2-only checklist never takes the queue.
      steps        = hoist_dangling_wait(build_steps(merged), merged)
      head, queue  = split_at_gate(steps)
      head         = runnable_now(user, message.conversation, head)
      queued       = serialize_steps(queue)
      gate         = (head.last if gate?(head.last))
      conversation = message.conversation

      auto_ran = false
      action   = nil
      posted   = []
      # A `then_continue` wait that started and found nothing to hold, on a turn
      # where nothing else ran either. That shape is a countdown wearing a
      # sequence's clothes: the reply says the thing is queued, no queue exists,
      # and the timer rings like a kitchen timer at the hour the thing was meant
      # to happen. Reported so Familiar::Oracle::Turn can take the sentence down - see
      # `executed_anything?`.
      wait_ran = false
      wait_held = false
      other_ran = false
      # What the steps SAID, as opposed to that they ran. Only collected from
      # the head: a step behind a gate finishes minutes later, long after the
      # message these would go on has been read.
      answers  = []
      # Whether the queue found something to ride on. A gate that refuses to
      # materialize (every form's target gone, a countdown that won't start)
      # leaves nothing to advance it, so it runs below rather than being dropped.
      carried  = queued.empty?

      head.each { |step|
        deferred = (step.equal?(gate) ? queued : [])
        case step[:kind]
        when :autos
          ran       = run_auto(user, message, step[:calls]) { |r| answers.concat(spoken(r)) }
          auto_ran  = ran || auto_ran
          other_ran ||= ran
        when :timer
          ran, holding = run_wait!(user, message, step[:calls], deferred: deferred)
          auto_ran   ||= ran
          carried    ||= holding
          wait_ran   ||= ran
          wait_held  ||= holding
        when :relay
          asked, holding = run_ask!(user, message, step[:calls], deferred: deferred)
          auto_ran  ||= asked
          carried   ||= holding
          other_ran ||= asked
        when :rows
          action = attach_checklist!(user, message, step[:calls], deferred: deferred)
          carried ||= deferred.any?
        when :forms
          posted = post_forms(user, conversation, step[:calls], deferred: deferred)
          carried ||= deferred.any? && posted.any?
        end
      }

      run_steps!(user, conversation, message, queued) unless carried

      {
        action:     action,
        auto_ran:   auto_ran,
        forms:      posted,
        answers:    answers,
        empty_wait: wait_ran && !wait_held && !other_ran && action.nil? && posted.empty?,
      }
    end

    # Re-materialize a proposal from an EXPIRED row so the person doesn't have to
    # re-type the request — tapping the stale checkbox reissues it as a fresh,
    # tappable checklist on a new message. Rebuilds through the normal `create`
    # path (re-validates + re-confirms), so the resolved data is refreshed and a
    # target that's since vanished degrades to an honest note.
    def reissue(user:, conversation:, button:, body: "Here you go again:")
      msg = conversation.messages.create!(
        user:         user,
        direction:    :inbound,
        state:        :delivered,
        body:         body,
        metadata:     { "kind" => "familiar_reply", "source" => "reissue" },
        delivered_at: Time.current,
      )

      talent_name = button["talent_name"].to_s
      payload   = (button["payload"] || {}).symbolize_keys
      result    = create(user: user, message: msg, markers: [{ talent_name: talent_name.to_sym, payload: payload }])

      if result[:action].nil? && !result[:auto_ran]
        msg.update!(body: "Hmm, I couldn't set that back up - what it pointed at might be gone now. Just ask me again?")
      end

      broadcast_message(user, msg.reload)
      result
    end

    # Run a set of markers with no model turn behind them: the Quick grid taps a
    # ritual and its steps are already decided, so spending a round trip on
    # having the model re-say them costs money and introduces the one thing a
    # saved sequence exists to remove - a different answer each time.
    #
    # `body` is the line the steps hang under, since a checklist needs a message
    # to attach to and silence would read as nothing having happened.
    # `body` is the line that goes over whatever the markers produce, or nil for
    # a set of steps that each post a whole message of their own (see
    # Familiar::Rituals.speaks_for_itself?).
    #
    # The row is still created either way, because it's the anchor a checklist
    # hangs off and `create` reads the conversation from it. With no body it's
    # marked hidden instead, which the PWA already drops on receipt — the same
    # mechanism the Today seed uses. So nothing renders above the message the
    # step is about to post.
    #
    # `quiet` is for steps a button or phrase was programmed with: the press is
    # the whole request, so what ran says nothing in the thread - no answer and
    # no receipt chip. A step that FAILED still shows, as does a run where
    # nothing could run at all, because those are the presses that need a look.
    def run_markers!(user:, conversation:, markers:, body:, quiet: false)
      silent = body.blank? || quiet
      msg    = conversation.messages.create!(
        user:         user,
        direction:    :inbound,
        state:        :delivered,
        body:         body.presence || "…",
        metadata:     { "kind" => "familiar_reply", "source" => "quick_action", "hidden" => silent }.compact_blank,
        delivered_at: Time.current,
      )

      result = Familiar::ActivityChip.quietly(quiet) { create(user: user, message: msg, markers: markers) }

      # A step that ANSWERED gets its answer said. There is no model turn behind
      # a ritual, so nothing else is left to read it back: a Garage ritual
      # posts "Running **Garage**" and a receipt, which is the same
      # message whether it just opened or just closed. The spell itself has known
      # all along — `Toggle Garage` returns "Closing the garage now" — and this
      # is only a matter of not dropping it on the floor. Verbatim, deliberately:
      # rephrasing it costs a model turn to say something the spell already said.
      if result[:answers].present? && !quiet
        # The header is a label for something that has now described itself, so
        # when the one answer says what the label said, the label goes. Prod
        # 5401: "Whisper nap sound." over "Playing the nap sound on Whisper",
        # which is one message saying one thing twice. Only with a SINGLE
        # answer - over two or more the header is what groups them.
        answers = result[:answers]
        header  = msg.body.presence unless silent
        header  = nil if header && answers.one? && Familiar::Restatement.restates?(header, answers.first, min_words: 2)

        msg.update!(
          body:     [header, *answers].compact.join("\n\n"),
          metadata: msg.metadata.to_h.except("hidden"),
        )
      end

      # Every step dropped out - each one's target is gone, or the whole thing is
      # feature-gated away. Say so on the same message rather than leaving a
      # bare heading over nothing, in the same voice the heading was written in
      # (Familiar::VoiceLines), and drop the face out of the pleased-to-help
      # expression the announcement just put it in.
      #
      # A SILENT run has to be un-hidden here. Its steps were going to do the
      # talking and none of them ran, so leaving the row hidden is a tap that
      # produces nothing at all and no way to tell why.
      if result[:action].nil? && !result[:auto_ran] && result[:forms].blank?
        line = Familiar::VoiceLines.pick(
          conversation.familiar_theme, :ritual_empty, avoid: conversation.familiar_expression
        )
        Familiar::ExpressionState.wear(conversation, line[:mood]) if line[:mood]
        msg.update!(
          body:     [body.presence, line[:text]].compact.join("\n\n"),
          metadata: msg.metadata.to_h.except("hidden"),
        )
      end

      broadcast_message(user, msg.reload)
      result
    end

    # Take the queue off the action so it can only ever run once. Called INSIDE
    # the caller's `with_lock` (before its `save!`), so two taps racing can't
    # both claim it; running the talents happens after the lock is released, since
    # they post messages and broadcast and have no business holding a row lock.
    def claim_deferred(action)
      input = action.talent_input.is_a?(Hash) ? action.talent_input : {}
      queue = Array(input["deferred"])
      return [] if queue.empty?

      action.talent_input = input.merge("deferred" => [], "deferred_claimed_at" => Time.current.iso8601)
      queue
    end

    # Is this timer a WAIT with the rest of a sequence lined up behind it?
    # Familiar::Timers asks before it words the alarm, so a pause the familiar took on its
    # own doesn't announce itself as a countdown that merely ran out.
    def waiting_on?(timer)
      timer_gate(timer).present?
    end

    # Is the first thing this wait releases something only they can move on - a
    # checklist to tick or a form to fill? Everything else runs by itself and
    # posts its own chip, so the end of the wait has nothing to tell them.
    def waiting_on_them?(timer)
      action = timer_gate(timer)
      return false if action.nil?

      input = action.talent_input.is_a?(Hash) ? action.talent_input : {}
      %w[rows forms].include?(rehydrate_steps(input["deferred"]).first&.dig("kind").to_s)
    end

    # Release what the wait was holding. Called by Familiar::Timers the moment the
    # countdown fires. The queue is claimed under a lock, so a re-delivered fire
    # job can't run the follow-up twice.
    #
    # Nothing releases it early. A timer stopped before it rings releases
    # nothing either, and says so (see abandon_after_stop!).
    #
    # A timer can hold more than one queue: a wait the familiar started, then
    # something chained onto it later, or two things chained onto one of their
    # own countdowns. Every one of them goes, oldest first.
    def resume_after!(timer)
      gates = timer_gates(timer)
      return false if gates.empty?

      gates.map { |action|
        queue = nil
        action.with_lock do
          queue = claim_deferred(action)
          action.update!(state: :decided, decided_at: Time.current)
        end
        queue.present? && advance_queue!(action, queue, executed: true)
      }.any?
    end

    # The timer was stopped before it went off, so whatever was riding it will
    # never run. Say what, rather than leave them assuming it happened.
    def abandon_after_stop!(timer)
      timer_gates(timer).each { |action|
        queue = nil
        action.with_lock do
          queue = claim_deferred(action)
          action.update!(state: :decided, decided_at: Time.current)
        end
        named = Familiar::Talents::SetTimer.called(timer).upcase_first
        abandon_queue!(action, queue, because: "#{named} was stopped") if queue.present?
      }
    end

    # One timer standing in for another - a timer that starts later becoming
    # the real countdown - takes over everything that was riding the first.
    def move_gates!(from, to)
      timer_gates(from).each { |action|
        action.update!(talent_input: action.talent_input.to_h.merge("timer_id" => to.id))
      }
    end

    # What's riding this timer, in words, for the timers the familiar can see.
    def queued_after(timer)
      gates = timer_gates(timer)
      return nil if gates.empty?

      gates.filter_map { |action|
        input = action.talent_input.is_a?(Hash) ? action.talent_input : {}
        steps = rehydrate_steps(input["deferred"])
        queue_summary(action.user, steps, vars_on(action)) if steps.any?
      }.join("; ").presence
    end

    # Is this relay a question a sequence is lined up behind? Familiar::CompanionRelay
    # asks before it does anything, so an ordinary question — the overwhelming
    # majority — costs one indexed lookup and nothing else.
    def awaiting_reply?(relay)
      relay_gate(relay).present?
    end

    # Release what the question was holding, now that they've answered. Called
    # the moment the answer is recorded, from the one funnel both ways of
    # answering pass through.
    #
    # Their answer becomes the gate's captured value, so the step behind it can
    # reference it. Claimed under a lock like every other release, so answering
    # twice can't run the follow-up twice.
    def resume_after_reply!(relay)
      action = relay_gate(relay)
      return false if action.nil?

      queue = nil
      var   = nil
      action.with_lock do
        var   = action.talent_input["var"].to_s.presence
        queue = claim_deferred(action)
        action.update!(state: :decided, decided_at: Time.current)
      end
      # Awaited, but with nothing lined up behind it. The promise was still made
      # out loud, so hand the answer to the familiar as a turn instead of letting it
      # land as a bubble nobody responds to.
      return pick_back_up!(action, relay) if queue.blank?

      captured = var ? { var => relay.answer } : {}
      advance_queue!(action, queue, executed: true, captured: captured)
    end

    # The familiar's turn on an answer it said it would come back to.
    #
    # The answer itself is already in the thread by now (record_answer! bridges
    # it before it gets here), so this is only the nudge to act on it — which is
    # the whole difference between the answer sitting there and the
    # plunge actually going on the calendar.
    def pick_back_up!(action, relay)
      conversation = action.conversation || Familiar::CompanionRelay.conversation_for(relay.from_user)
      return false if conversation.nil?

      Familiar::CompanionDelivery.deliver_prompt(
        user:         relay.from_user,
        conversation: conversation,
        seed:         answered_seed(relay),
        metadata:     {
          "kind"     => "familiar_invocation",
          "hidden"   => true,
          "source"   => "relay_answer",
          "relay_id" => relay.id,
        },
      )
      true
    rescue StandardError => e
      Familiar::Errors.report(section: "proposal_builder.pick_back_up", exception: e, user: relay.from_user)
      false
    end

    def answered_seed(relay)
      who    = relay.to_user&.first_name.presence || "They"
      answer = Array.wrap(relay.answer).map(&:to_s).compact_blank.join(", ").presence || "(no answer given)"

      <<~SEED.strip
        [nothing was said to you - #{who} just answered the question you were waiting on, and your reply is what happens next]

        You asked #{who}: "#{relay.body}"
        #{who} answered: #{answer}

        Their answer is already visible in the thread, so don't read it back to them. Do the thing the answer was FOR - put it on the calendar, pass it along, set the reminder, whatever you asked in order to find out - and say what you did in one short line. If the answer means there's nothing to do after all, say so warmly and stop.
      SEED
    end

    # Move the queue forward now that the gate it was waiting on has resolved.
    #
    # `executed:` is whether anything on that gate actually ran. When the person
    # cancelled it all, everything behind it is about something that never
    # happened, so it must NOT go out — but silence is how they end up assuming
    # it did, so say what was held back instead. A wait always passes true: the
    # clock can't decline.
    #
    # Level-1 steps fire and the queue keeps moving. The first step that puts
    # something in FRONT of the person — a checklist or a form — takes whatever
    # is still behind it and the queue stops there until they deal with it. That
    # is also the escape hatch: nothing advances on its own, so wandering off
    # mid-chain just leaves the rest of it unposted.
    # `captured` is whatever this gate LEARNED — a form's answers, a partner's
    # reply — folded onto the values already collected. Read off the action
    # rather than passed in by every caller, because the queue is what the
    # values belong to and the queue is already there.
    def advance_queue!(action, queue, executed:, captured: {})
      steps = rehydrate_steps(queue)
      return false if steps.empty?

      message = action.message
      return false if message.nil?

      user         = action.user
      conversation = action.conversation
      vars         = vars_on(action).merge(stringify(captured))

      unless executed
        note = "Held off on #{queue_summary(user, steps, vars)} — nothing on that list went through."
        post_message(user, conversation, note)
        return false
      end

      # "If she says yes." The asking step carried a condition on the ANSWER,
      # and the answer only exists now. Checked here rather than at either
      # caller because both of them arrive through this method: a relay released
      # by a reply, and a form released by a submit.
      #
      # An answer that doesn't clearly go either way stops the queue too, and
      # says so — see Familiar::AnswerCondition on why that's three cases.
      condition = gate_condition(action)
      outcome   = Familiar::AnswerCondition.check(condition, vars)
      if outcome != :met
        post_message(
          user, conversation,
          "#{Familiar::AnswerCondition.describe(condition, vars, outcome)}, " \
          "so I didn't go on to #{queue_summary(user, steps, vars)}."
        )
        return false
      end

      run_steps!(user, conversation, message, steps, vars)
    end

    # What this gate has to hear before it lets the rest through, or nil for the
    # overwhelming majority that will let anything through.
    def gate_condition(action)
      input = action.talent_input.is_a?(Hash) ? action.talent_input : {}
      input["continue_if"].presence
    end

    # The gate is never going to resolve, so say what won't be happening and
    # throw the queue away. Same shape as the `executed: false` path in
    # advance_queue! — silence is how someone ends up assuming a sequence
    # finished, and this is the one case where nothing else will ever say so.
    def abandon_queue!(action, queue, because:)
      steps = rehydrate_steps(queue)
      return false if steps.empty?

      conversation = action.conversation
      return false if conversation.nil?

      user = action.user
      post_message(
        user, conversation,
        "#{because}, so I didn't go on to #{queue_summary(user, steps, vars_on(action))}."
      )
    end

    # Values collected so far, as stored on whichever gate is holding the queue.
    def vars_on(action)
      input = action.talent_input.is_a?(Hash) ? action.talent_input : {}
      (input["vars"] || {}).to_h.transform_keys(&:to_s)
    end

    class << self
      private

      # The model's calls as ordered STEPS: each one a contiguous run of a single
      # kind, in the order the calls were made. That order is the only dependency
      # signal available and it's the right one, since "do X, then Y" is exactly
      # how a person phrases a sequence.
      #
      #   :autos — level 1. Fires the moment it's reached.
      #   :rows  — one checklist. A GATE when it holds anything level 3.
      #   :forms — one or more editable forms. Always a gate.
      #   :timer — a wait. Always a gate, and always alone, so "wait a minute,
      #            do X, wait five, do Y" nests instead of collapsing.
      #
      # Otherwise contiguous, not global, so the common batch still batches: two
      # agenda items asked for together stay two rows on one checklist, and three
      # summons stay three forms posted side by side.
      def build_steps(merged)
        level2, rest = split_hoistable(merged)
        steps = rest.each_with_object([]) { |p, out|
          kind = step_kind(p)
          # One waiting on a tap starts a step of its own, so it can't share a
          # checklist with the very row it's waiting on.
          if SOLO_KINDS.exclude?(kind) && out.last && out.last[:kind] == kind && !p[:resolve_after_tap]
            out.last[:calls] << p
          else
            out << { kind: kind, calls: [p] }
          end
        }
        return steps if level2.empty?

        # Whatever cleared split_hoistable executes the instant it arrives, so
        # it belongs in front rather than in a queue. It joins the first
        # checklist when that checklist is also the first gate; otherwise it
        # gets one of its own out front, which isn't a gate and so holds nothing
        # up behind it.
        gate_idx = steps.index { |s| gate?(s) }
        rows_idx = steps.index { |s| s[:kind] == :rows }
        if rows_idx && rows_idx == gate_idx
          steps[rows_idx][:calls] = level2 + steps[rows_idx][:calls]
        else
          steps.unshift({ kind: :rows, calls: level2 })
        end
        steps
      end

      # Which level-2 calls may be pulled to the front, and which have to stay
      # where the model put them.
      #
      # A WAIT earlier in the same reply is the line they can't cross (see
      # blocks_hoist?). "Ask her if she wants syrup for dinner in 5 minutes; if
      # she says yes, wait 2 minutes and then add it to the agenda" hoists the
      # agenda add ahead of both waits and puts it on the calendar before
      # anybody has been asked anything — the one step that was supposed to
      # happen last happening first, and happening whatever the answer.
      #
      # Also blocked when the call is waiting on a VALUE. Hoisting is a
      # reordering and it's harmless right up until a step's arguments depend on
      # something an earlier gate collects: `ask_me` then `log_event("{{mine}}")`
      # logged an event literally named "{{mine}}" before the question was even
      # asked.
      def split_hoistable(merged)
        waited = false
        merged.partition { |p|
          hoistable = p[:ran].present? || (
            !waited && !p[:resolve_after_tap] && p[:talent][:level] == 2 &&
            Familiar::StepVars.references(p[:payload], p[:talent]).empty?
          )
          waited ||= blocks_hoist?(p)
          hoistable
        }
      end

      # Does this step mean NOT YET for everything the model put after it?
      #
      # A countdown and a question put to someone else always do: `then_continue`
      # and `await_reply` are the model saying the rest of the sequence rides on
      # this one, and that's what those args are FOR.
      #
      # A form only does when something actually depends on the answer. "Do the
      # summons and put milk on groceries" is two independent requests and the
      # milk must not wait on a survey; "ask me whether to order it, and if yes
      # add it" is one request in two halves. `continue_if` is what tells them
      # apart — it is the model saying the follow-up hangs on what comes back.
      # A `{{var}}` reference says the same thing and is handled above.
      #
      # A level-3 checklist never blocks. Hoisting a level-2 row onto that same
      # checklist is the whole point of a level-2 row: it arrives already
      # executed, alongside the ones still to be tapped.
      def blocks_hoist?(proposal)
        kind = step_kind(proposal)
        return true if SOLO_KINDS.include?(kind)

        kind == :forms && proposal[:payload][:continue_if].present?
      end

      def step_kind(proposal)
        return :timer if Familiar::Talents.waits?(proposal[:talent], proposal[:payload])
        return :relay if Familiar::Talents.awaits_reply?(proposal[:talent], proposal[:payload])
        return :forms if Familiar::Talents.form?(proposal[:talent])

        proposal[:talent][:level] == 1 ? :autos : :rows
      end

      # A gate is anything that has to finish before whatever follows it can
      # honestly happen — usually the person, sometimes just the clock. A
      # checklist of already-executed level-2 rows is neither: nobody has to
      # touch it, so nothing may wait on it.
      def gate?(step)
        return false if step.nil?
        return true if [:forms, :timer, :relay].include?(step[:kind])

        step[:kind] == :rows && step[:calls].any? { |p| p[:talent][:level] == 3 }
      end

      # A wait the model put LAST, with nothing behind it — and the steps it
      # meant to hold sitting in front of it instead.
      #
      # "Add something to my todo list in 2 minutes" produces add_list_item then
      # set_timer(then_continue: true): the item is created on the spot and the
      # countdown rings two minutes later over a job already done. A very common
      # shape, and the cause is the trailing time
      # phrase gets read as a second thing to DO rather than as when to do the
      # first, so it's appended in the order it was spoken. Not a reordering
      # mistake — an adverb mistaken for a deliverable.
      #
      # `then_continue` is the model's own word for "the rest of this rides on
      # the wait" (see Familiar::Talents.waits? — a bare countdown never reaches
      # here, it's an ordinary :autos). A wait carrying that flag with an empty
      # tail contradicts itself, and the only steps it can have meant are the
      # ones already emitted. So move the wait in front of them.
      #
      # Only when it's the sole gate. A sequence that already has one splits at
      # THAT one and never shows this shape, so a trailing wait after it is a
      # real trailing wait ("start it, wait a minute, preheat, wait five") and
      # rotating a genuine chain would run it backwards.
      def hoist_dangling_wait(steps, merged)
        return steps unless steps.size > 1
        return steps unless steps.last[:kind] == :timer
        return steps unless sole_trailing_wait?(merged)

        [steps.last, *steps[..-2]]
      end

      # Asked of the model's OWN call order, never of `steps`. build_steps
      # hoists every level-2 call to the front whatever position it was in, so
      # by then "add milk, wait, add eggs" and "add milk, add eggs, wait" look
      # identical — and only the second one is the mistake. Reading `merged`
      # keeps the two apart.
      def sole_trailing_wait?(merged)
        calls = merged.map { |p| { kind: step_kind(p), calls: [p] } }
        return false unless calls.last[:kind] == :timer

        calls.one? { |s| gate?(s) }
      end

      def split_at_gate(steps)
        idx = steps.index { |s| gate?(s) }
        return [steps, []] if idx.nil?

        [steps[..idx], steps[(idx + 1)..] || []]
      end

      # What a gate stores: the queue it's holding, plus the values collected so
      # far on the way here. `vars` travels with the queue rather than living
      # anywhere of its own, so it survives however many gates the tail crosses
      # and is thrown away with the queue when the sequence ends.
      #
      # Both keys are omitted when empty so a gate holding nothing keeps the
      # `{}` talent_input it has always had.
      def gate_input(deferred, vars)
        input = {}
        input["deferred"] = deferred if deferred.present?
        input["vars"] = stringify(vars) if vars.present?
        input
      end

      # Build the checklist onto `message` and return its ConversationAction. We
      # don't use ConversationAction.create_request! because that spawns a NEW inbound
      # "action-request" bubble — we want the rows under the message we were
      # given. Level-2 rows run their talent right here so they arrive already
      # executed (and dispellable); level-3 rows stay pending.
      #
      # Talent label procs may return a plain String (title only) or a Hash
      # `{ title:, sub: }` — the second renders `sub` as small text beneath the
      # title, so non-default details (a past completion time, an assignee that
      # isn't the person, extra function args) don't crowd the title line.
      def attach_checklist!(user, message, calls, deferred: [], vars: {})
        conversation = message.conversation
        buttons = calls.each_with_index.map { |p, i|
          base = build_button(user, p, i + 1)
          p[:talent][:level] == 2 ? run_level2_row(user, conversation, p, base) : base.merge("status" => "pending")
        }

        action = ConversationAction.create!(
          user:         user,
          conversation: conversation,
          message:      message,
          kind:         :custom,
          talent_name:  "familiar_proposals",
          multi_select: true,
          buttons:      buttons,
          # Whatever the model lined up behind this, waiting on the tap.
          talent_input: gate_input(deferred, vars),
          # A Familiar checklist is part of the conversation, not a fleeting prompt —
          # the default 10-minute TTL made a chore-confirm checkbox silently 409 on
          # tap (the check just vanished) once the person came back to it. Give it
          # a generous window so tapping later still works.
          expires_at:   PROPOSAL_TTL.from_now,
        )

        # Anything earlier in the thread that these rows replace is done with —
        # a correction shouldn't leave both versions sitting there.
        Familiar::Supersede.replace!(action: action, keys: buttons.pluck("merge_key"))

        # Mirror the action into the message metadata so the client picks it up on
        # hydrate + render. `kind: familiar_reply` opts the message into markdown
        # body rendering + attaches the checklist under the body.
        message.update!(metadata: (message.metadata || {}).merge(
          "kind"              => "familiar_reply",
          "talent_name"       => "familiar_proposals",
          "action_request_id" => action.request_id,
          "action_kind"       => "custom",
          "action_state"      => "pending",
          "action_expires_at" => action.expires_at&.iso8601, # so the client can grey out stale rows
          "multi_select"      => true,
          "buttons"           => buttons,
          # What runs once these are tapped, named so the person and the next
          # turn can both see the rest of the request is still coming.
          "then"              => queue_titles(user, deferred, vars).presence,
        ))
        action
      end

      # The bubble a queued checklist hangs under. Deliberately a bare lead-in:
      # the rows below it say what they are, and composing a real sentence here
      # would mean spending a whole model turn the person didn't ask for.
      def next_step_message(user, conversation)
        msg = conversation.messages.create!(
          user:         user,
          direction:    :inbound,
          state:        :delivered,
          body:         "Next up:",
          metadata:     { "kind" => "familiar_reply", "source" => "queued_step" },
          delivered_at: Time.current,
        )
        broadcast_message(user, msg)
        msg
      end

      # Consume steps in order until one of them lands in FRONT of the person;
      # that one takes whatever is left and the queue stops there. Level-1 steps
      # just run and the walk continues. Returns whether anything happened.
      def run_steps!(user, conversation, message, steps, vars={})
        ran = false
        while (step = steps.shift)
          calls = rehydrate_calls(step, vars, resolve: [user, conversation])
          unresolved, calls = calls.partition { |p| p[:unresolved] }
          report_unresolved(user, conversation, unresolved) if unresolved.any?
          calls, broken = calls.partition { |p| p[:missing].blank? }
          report_missing_vars(user, conversation, broken) if broken.any?
          next if calls.empty?

          # `steps` is what's LEFT, still in its stored shape, so it rides along
          # untouched onto whatever this step posts — and `vars` with it, since
          # a value captured before this step is just as needed after it.
          case step["kind"].to_s
          when "forms"
            # A form that refuses to open posts nothing, so it can't carry the
            # queue either — keep walking instead of stranding it.
            return true if post_forms(user, conversation, calls, deferred: steps, vars: vars).any?
          when "rows"
            attach_checklist!(user, next_step_message(user, conversation), calls, deferred: steps, vars: vars)
            return true
          when "relay"
            # A question put to someone else. Same rule as the two above: if it
            # didn't actually go out there's nothing to answer it, so the rest
            # runs rather than waiting forever on a reply that can't come.
            asked, holding = run_ask!(user, message, calls, deferred: steps, vars: vars)
            return true if holding

            ran = asked || ran
          when "timer"
            # Same rule as a form that won't open: a countdown that fails to
            # start can't hold anything, so the rest runs rather than stalling.
            wait_ran, holding = run_wait!(user, message, calls, deferred: steps, vars: vars)
            return true if holding

            ran = wait_ran || ran
          else
            ran = run_auto(user, message, calls) || ran
          end
        end
        ran
      end

      # Nothing has been collected yet at the head of a sequence, so a step here
      # that references a value is asking for one that cannot exist. Say so and
      # drop it, rather than dispatching the literal `{{mine}}` at something
      # that will act on it.
      #
      # Reachable from a saved ritual whose collecting step was deleted, or
      # markers built by hand. check_var_flow! stops it at save; this is the
      # backstop for everything that didn't come through there.
      def runnable_now(user, conversation, head)
        head.filter_map { |step|
          keep, broken = step[:calls].partition { |p| Familiar::StepVars.references(p[:payload], p[:talent]).empty? }
          next step if broken.empty?

          report_missing_vars(user, conversation, broken.map { |p| p.merge(missing: Familiar::StepVars.references(p[:payload], p[:talent])) })
          step.merge(calls: keep) if keep.any?
        }
      end

      # A step wanted a value nothing ever captured. Nearly always a ritual
      # whose earlier step was edited out from under it, and the person has to
      # hear about it: silence here reads as the sequence having finished.
      def report_missing_vars(user, conversation, broken)
        names = broken.flat_map { |p| p[:missing] }.uniq
        steps = broken.map { |p| p[:talent][:name].to_s.tr("_", " ") }.uniq
        Rails.logger.warn("[Familiar::ProposalBuilder] unfilled step vars #{names.inspect} on #{steps.inspect}")
        post_message(
          user, conversation,
          "I skipped #{steps.to_sentence} — it needed #{names.map { |n| "`#{n}`" }.to_sentence}, " \
          "and nothing earlier in that sequence collected it."
        )
      end

      # Start the wait and park everything after it on the countdown. Returns
      # [whether the timer ran, whether it's now holding the queue].
      def run_wait!(user, message, calls, deferred: [], vars: {})
        timer_id = nil
        attached = false
        ran = run_auto(user, message, calls) { |result|
          data = result[:data]
          next unless result[:ok] && data.is_a?(Hash) && timer_id.nil?

          timer_id = data[:timer_id]
          attached = data[:attached].present?
        }

        holding = timer_id.present? && deferred.any?
        hold_for_timer!(user, message, timer_id, deferred, vars, attached: attached) if holding
        [ran, holding]
      end

      # Put the question, then park everything after it on the ANSWER. Returns
      # [whether it went out, whether it's now holding the queue].
      #
      # The mirror of run_wait!, with one difference that matters: a countdown
      # always finishes, and a person doesn't. Everything queued behind this
      # waits on someone else deciding to reply, which is why the gate carries
      # its own expiry (see AWAIT_TTL) rather than trusting it to arrive.
      def run_ask!(user, message, calls, deferred: [], vars: {})
        relay_id  = nil
        var       = nil
        condition = nil
        asked = run_auto(user, message, calls) { |result|
          data = result[:data]
          next unless result[:ok] && data.is_a?(Hash) && relay_id.nil?

          relay_id  = data[:relay_id]
          var       = data[:var]
          condition = data[:continue_if]
        }

        # A gate goes up whenever the answer was AWAITED, not only when steps
        # are queued behind it. `await_reply` with nothing following is a
        # perfectly ordinary thing to ask for — "ask her if she wants to plunge
        # tomorrow" and then act on what she says — and the receipt
        # promises "I'll pick this back up when they answer" off the var alone.
        # Gating only on `deferred.any?` meant that promise was made and then
        # nothing existed to keep it: the answer came back as a bubble and Familiar
        # never took a turn on it. resume_after_reply! handles the empty queue.
        holding = relay_id.present? && (deferred.any? || var.present?)
        hold_for_reply!(user, message, relay_id, var, condition, deferred, vars) if holding
        [asked, holding]
      end

      def hold_for_reply!(user, message, relay_id, var, condition, deferred, vars)
        ConversationAction.create!(
          user:         user,
          conversation: message.conversation,
          message:      message,
          kind:         :custom,
          talent_name:  RELAY_GATE,
          buttons:      [],
          talent_input: gate_input(deferred, vars).merge(
            { "relay_id" => relay_id, "var" => var, "continue_if" => condition }.compact,
          ),
          # Long, but finite. Someone who hasn't answered in three days isn't
          # going to, and a sequence that fires its last step a week later is
          # worse than one that admits it gave up.
          expires_at:   AWAIT_TTL.from_now,
        )
      end

      def relay_gate(relay)
        return nil if relay.nil?

        scope = ConversationAction.where(user_id: relay.from_user_id, talent_name: RELAY_GATE, state: :pending)
        scope = scope.where("talent_input->>'relay_id' = ?", relay.id.to_s)
        scope.order(:id).last
      end

      # `attached` is a countdown that was already running - one of theirs, set
      # for its own sake. It keeps ringing like any other: the steps ride its
      # end without turning it into a wait.
      def hold_for_timer!(user, message, timer_id, deferred, vars, attached: false)
        action = ConversationAction.create!(
          user:         user,
          conversation: message.conversation,
          message:      message,
          kind:         :custom,
          talent_name:  TIMER_GATE,
          buttons:      [],
          talent_input: gate_input(deferred, vars).merge("timer_id" => timer_id),
          # Well past any countdown the familiar will set (Timers caps at 24h), so the
          # gate can never expire out from under a wait that's still running.
          expires_at:   PROPOSAL_TTL.from_now,
        )
        # From here the chip is a WAIT rather than a countdown they set, and it
        # stops ringing. Marked after the gate exists, so a flag can never end
        # up on a timer with nothing behind it.
        Familiar::Timers.mark_wait!(user.timers.find_by(id: timer_id)) unless attached
        action
      end

      def timer_gate(timer)
        timer_gates(timer).last
      end

      def timer_gates(timer)
        return [] if timer.nil?

        scope = ConversationAction.where(user_id: timer.user_id, talent_name: TIMER_GATE, state: :pending)
        scope = scope.where("talent_input->>'timer_id' = ?", timer.id.to_s)
        scope.order(:id).to_a
      end

      def post_forms(user, conversation, forms, deferred: [], vars: {})
        return [] if forms.empty?

        # Only ONE form carries the queue. Splitting it across a batch would mean
        # the follow-up fires when any of them is sent, which is the opposite of
        # waiting for the step to be finished. It goes to the first form that
        # actually lands, since a form whose target is gone posts nothing.
        queue = deferred
        forms.filter_map { |p|
          action = Familiar::FormAction.post!(
            user:         user,
            conversation: conversation,
            talent:       p[:talent],
            payload:      p[:payload],
            merge_key:    (p[:merge_key] if Familiar::Talents.supersedes?(p[:talent])),
            deferred:     queue,
            vars:         vars,
          )
          next nil if action.nil?

          queue = []
          action
        }
      end

      def serialize_steps(steps)
        steps.map { |step|
          {
            "kind"  => step[:kind].to_s,
            "calls" => step[:calls].map { |p|
              {
                "talent_name" => p[:talent][:name].to_s,
                "payload"     => stringify(p[:payload]),
                "count"       => p[:count] || 1,
                # Carried through so a step that posts later still replaces
                # whatever it's a corrected version of.
                "merge_key"   => p[:merge_key],
                "resolve"     => (true if p[:resolve_after_tap]),
              }.compact
            },
          }
        }
      end

      def rehydrate_steps(queue)
        rows = Array(queue)
        return [] if rows.empty?
        # Actions posted before the queue understood steps stored a flat list of
        # level-1 calls. Read that shape as one autos step, so a checklist still
        # sitting in someone's thread keeps working.
        return [{ "kind" => "autos", "calls" => rows }] if rows.first.key?("talent_name")

        rows
      end

      # The one place a queued step's arguments are turned back into something
      # dispatchable, and so the one place `{{name}}` is filled in. A call whose
      # references can't be satisfied comes back carrying `missing` rather than
      # being dropped, because the caller has to SAY so - passing a literal
      # `{{hers}}` to a spell, or quietly skipping the step, are the two
      # failures worth more than the step itself.
      #
      # With `resolve`, a call that was lined up behind a tap because what it
      # names didn't exist yet is looked up now, against whatever the tap made.
      # One that still finds nothing comes back carrying `unresolved`, for the
      # same reason: the person hears what didn't follow.
      def rehydrate_calls(step, vars={}, resolve: nil)
        Array(step["calls"]).filter_map { |row|
          talent = Familiar::Talents[row["talent_name"].to_s.to_sym]
          next nil if talent.nil?

          payload, missing = Familiar::StepVars.fill((row["payload"] || {}).symbolize_keys, vars, talent)
          call = {
            talent:    talent,
            payload:   payload,
            count:     (row["count"] || 1).to_i,
            merge_key: row["merge_key"],
            missing:   missing.presence,
          }.compact
          next call unless resolve && row["resolve"] && missing.blank?

          resolve_now(resolve, call)
        }
      end

      # `resolve` is [user, conversation]. A name that now matches several
      # things puts the choice up as buttons, whose tap runs the call, so it
      # drops out of this step rather than guessing.
      def resolve_now(resolve, call)
        user, conversation = resolve
        ctx = Familiar::TalentContext.new(user, conversation: conversation)
        confirm = call[:talent][:confirm].call(call[:payload], ctx)
        call.merge(payload: call[:payload].merge(confirm[:resolved] || {}))
      rescue Familiar::Ambiguous => e
        asked = Familiar::Disambiguation.ask!(
          user: user, conversation: conversation, talent: call[:talent], payload: call[:payload], error: e,
        )
        asked ? nil : call.merge(unresolved: e.message)
      rescue StandardError => e
        call.merge(unresolved: e.message)
      end

      def report_unresolved(user, conversation, calls)
        ctx = Familiar::TalentContext.new(user)
        lines = calls.map { |p|
          title, = extract_title_sub(safely { p[:talent][:label].call(p[:payload], ctx) })
          "#{title.presence || p[:talent][:name].to_s.tr("_", " ")}: #{p[:unresolved]}"
        }
        post_message(user, conversation, "I couldn't follow that up. #{lines.join("; ")}")
      end

      # "Message <name>", not "message partner" — the talent's own label proc
      # already renders its payload for a human, so reuse it rather than
      # humanizing a snake_case name at someone.
      def queue_summary(user, steps, vars={})
        queue_titles(user, steps, vars).to_sentence.presence || "the follow-up"
      end

      def queue_titles(user, steps, vars={})
        ctx = Familiar::TalentContext.new(user)
        titles = rehydrate_steps(steps).flat_map { |step| rehydrate_calls(step, vars) }.map { |p|
          title, = extract_title_sub(safely { p[:talent][:label].call(p[:payload], ctx) })
          title.presence || p[:talent][:name].to_s.tr("_", " ")
        }
        titles.uniq
      end

      def post_message(user, conversation, body)
        msg = conversation.messages.create!(
          user:         user,
          direction:    :inbound,
          state:        :delivered,
          body:         body,
          metadata:     { "kind" => "familiar_reply", "source" => "deferred_skipped" },
          delivered_at: Time.current,
        )
        broadcast_message(user, msg)
        msg
      end

      def broadcast_message(user, message)
        MonitorChannel.broadcast_to(user, {
          id:      :familiar,
          channel: :familiar,
          data:    { kind: :message, message: message.as_wire },
        })
      end

      # Execute each auto (no-confirm) talent now and post a distinct activity
      # receipt chip for it. Returns true if any ran. Failures degrade to a
      # short "couldn't" chip rather than blowing up the whole reply.
      #
      # Yields each raw dispatch result, for the callers that need what the talent
      # returned rather than just that it went (see run_wait! and `spoken`).
      def run_auto(user, message, autos)
        return false if autos.empty?

        conversation = message.conversation
        name = conversation.familiar_name

        autos.each do |p|
          # Feed execute the SAME payload shape the confirm path produces (top-
          # level symbol keys, values JSON-flattened so Times are ISO strings),
          # so a talent behaves identically whether it's auto or confirmed.
          payload = stringify(p[:payload]).symbolize_keys
          # A level-1 talent has no checklist row, but its receipt still reads
          # `ctx.proposal` for the resolved name. Passing the same shape
          # run_level2_row builds is what makes that work: without it every such
          # receipt raised NoMethodError on nil, got swallowed, and the chip was
          # skipped — so "turn the fan to high" ran with no visible record at all.
          proposal_shape = { "id" => nil, "payload" => stringify(p[:payload]), "talent_name" => p[:talent][:name].to_s }
          ctx = Familiar::TalentContext.new(user, proposal: proposal_shape, conversation: conversation)
          result = Familiar::Talents.dispatch(p[:talent], payload, ctx)
          yield(result) if block_given?
          text =
            if result[:ok]
              rc = receipt_for(p[:talent], result[:data], ctx)
              # nil is a deliberate opt-out: the talent puts its own result in
              # front of the person (list_reminders draws the rows), so there's
              # no chip to post. A receipt that RAISED is not an opt-out and
              # must still be seen.
              next if rc.nil?

              rc.presence || "Done"
            else
              Rails.logger.warn("[Familiar::ProposalBuilder] auto talent #{p[:talent][:name]} failed: #{result[:error]}")
              "#{name} couldn't do that one"
            end

          chip = conversation.messages.create!(
            user:         user,
            direction:    :inbound,
            state:        :delivered,
            # The chip already carries a leading ✓ from CSS, and most receipts end
            # with one of their own — together they rendered "✓ Called Great Fan ✓".
            body:         text.sub(/\s*[✓✔]\s*\z/, ""),
            metadata:     {
              "kind"        => "familiar_activity",
              "talent_name" => p[:talent][:name].to_s,
              "ok"          => result[:ok],
              # Rendered as its own quiet sub-line rather than jammed into the
              # body, so it reads as a footnote instead of competing with the
              # receipt above it.
              "detail"      => activity_detail(p[:talent], payload, ctx),
              # The exact arguments it ran with, for when the chip text isn't
              # enough to answer "what did it actually do".
              "payload"     => stringify(p[:payload]),
              # Pre-resolution arguments, for Familiar::Rituals.capture.
              "args"        => stringify(p[:args] || p[:payload]),
              # A programmed press that worked keeps its record but stays out
              # of the thread (see run_markers!).
              "hidden"      => (true if result[:ok] && Familiar::ActivityChip.quiet?),
            }.compact,
            delivered_at: Time.current,
          )
          next if chip.metadata["hidden"]

          MonitorChannel.broadcast_to(user, {
            id:      :familiar,
            channel: :familiar,
            data:    { kind: :message, message: chip.as_wire },
          })
        end
        true
      end

      # What a talent reported back in words. A Spell is the one that has any:
      # `Toggle Garage` answers "Closing the garage now", and that sentence is
      # the entire difference between a receipt someone can act on and one they
      # can't. Everything else returns bookkeeping, so this is empty for it.
      def spoken(result)
        return [] unless result.is_a?(Hash) && result[:ok]

        answer = result[:data].is_a?(Hash) ? result[:data][:answer] : nil
        [answer.to_s.strip].compact_blank
      end

      # A receipt that returns nil OPTED OUT; a receipt that raises did not, and
      # swallowing the difference is how a talent ran with nothing to show for it.
      # A crash falls back to the talent's own name so the chip still posts.
      def receipt_for(talent, data, ctx)
        talent[:receipt].call(data, ctx)
      rescue StandardError => e
        Rails.logger.warn("[Familiar::ProposalBuilder] #{talent[:name]} receipt raised: #{e.class}: #{e.message}")
        "Ran #{talent[:name].to_s.tr("_", " ")}"
      end

      # The second line of an activity chip: the arguments the action ran with. A
      # level-1 action leaves no checklist row behind, so without this the only
      # trace is prose the model wrote — and prose is exactly what we can't take
      # at face value. Reuses the talent's own label proc, which already formats
      # its params for the checklist.
      #
      # The internal talent name used to lead this line, but `cast_sigil`
      # means nothing to someone reading a receipt, and the line above already
      # says WHAT ran. It stays on the message metadata, where debugging can
      # reach it without putting snake_case in front of a person. Argument keys
      # get their underscores turned back into spaces for the same reason.
      # A label is words and underscores and nothing else: no digits, so a clock
      # time can't be mistaken for one.
      BARE_LABEL_RX = /\A\s*[a-z_ ]+\s*\z/i

      def activity_detail(talent, payload, ctx)
        raw = safely { talent[:label].call(payload, ctx) }
        sub = raw.is_a?(Hash) ? (raw[:sub] || raw["sub"]).to_s.presence : nil
        return nil if sub.blank?

        sub.split("\n").map { |line|
          key, value = line.split(":", 2)
          # Only where the part in front of the colon is a bare LABEL. Every
          # line was being read as `key: value`, and a clock time has a colon in
          # it - so "Thu 12:30pm" came apart at it and was put back together as
          # "Thu 12: 30pm" on every timed reminder chip for a fortnight.
          if value && key.match?(BARE_LABEL_RX)
            "#{key.to_s.strip.tr("_", " ")}: #{value.strip}"
          else
            line.strip
          end
        }.join(" · ")
      end

      # The shared "row shell" both level-2 and level-3 rows start from: id,
      # label/sublabel (from the talent's label or merge_label proc), talent name,
      # payload, and count. Status/result get layered on after.
      def build_button(user, p, id)
        ctx = Familiar::TalentContext.new(user)
        raw = safely {
          if p[:count] > 1 && p[:talent][:merge_label]
            p[:talent][:merge_label].call(p[:payload], p[:count])
          else
            p[:talent][:label].call(p[:payload], ctx)
          end
        } || p[:talent][:name].to_s

        title, sub = extract_title_sub(raw)
        # A label proc can return a blank title (e.g. a name resolved to ""),
        # which renders as an unreadable empty checkbox row. Never allow that —
        # fall back to a humanized talent name so every row says SOMETHING.
        title = p[:talent][:name].to_s.tr("_", " ") if title.to_s.strip.empty?
        {
          "id"          => id,
          "label"       => title,
          "sublabel"    => sub,
          "talent_name" => p[:talent][:name].to_s,
          "payload"     => stringify(p[:payload]),
          # Pre-resolution arguments, for Familiar::Rituals.capture.
          "args"        => stringify(p[:args] || p[:payload]),
          "count"       => p[:count],
          # What makes two calls "the same thing", but ONLY for the talents where
          # asking again means correcting. A repeatable action (a second glass of
          # water) carries no key, so nothing can ever retire it.
          "merge_key"   => (p[:merge_key] if Familiar::Talents.supersedes?(p[:talent])),
          # `{tap:, done:}`, and the only slot on a row that renders markdown -
          # so the only one that can carry a link. Absent for almost every talent;
          # a nil here leaves the row exactly as it was.
          "hint"        => safely { p[:talent][:hint]&.call(p[:payload], ctx) },
        }
      end

      # Execute a level-2 row immediately (count times) and return its button
      # already resolved: `executed` + an interaction holding something to put
      # back makes it `dispellable`, so the client renders it pre-checked and
      # unchecking it walks the action back. Mirrors the per-row execution in ProposalExecutor, minus the
      # separate receipt bubble (the pre-checked row IS the receipt).
      def run_level2_row(user, conversation, p, base)
        talent = p[:talent]
        proposal_shape = { "id" => base["id"], "payload" => base["payload"], "talent_name" => base["talent_name"] }
        ctx = Familiar::TalentContext.new(user, proposal: proposal_shape, conversation: conversation)
        payload = base["payload"].symbolize_keys
        count = (base["count"] || 1).to_i

        outcomes = p[:ran]&.dig(:outcomes) || Array.new(count) { Familiar::Talents.dispatch(talent, payload, ctx) }
        base = base.merge("activity_ids" => outcomes.filter_map { |o| o[:activity_id] })

        if outcomes.all? { |o| o[:ok] }
          data = outcomes.first[:data].is_a?(Hash) ? outcomes.first[:data] : {}
          base.merge(
            "status"      => "executed",
            "result"      => stringify(data),
            "receipt"     => safely { talent[:receipt].call(outcomes.first[:data], ctx) }.to_s,
            "dispellable" => outcomes.any? { |o| o[:dispellable] },
          )
        elsif outcomes.any? { |o| o[:ok] }
          base.merge("status" => "partial", "error_message" => outcomes.reject { |o| o[:ok] }.pick(:error))
        else
          base.merge("status" => "failed", "error_message" => outcomes.first[:error])
        end
      end

      def extract_title_sub(raw)
        if raw.is_a?(Hash)
          title = (raw[:title] || raw["title"]).to_s
          sub   = (raw[:sub] || raw["sub"]).to_s.presence
          [title, sub]
        else
          [raw.to_s, nil]
        end
      end

      def stringify(hash)
        hash.each_with_object({}) { |(k, v), out|
          out[k.to_s] = v.is_a?(Time) ? v.iso8601 : v
        }
      end

      def safely
        yield
      rescue StandardError => e
        Rails.logger.warn("[Familiar::ProposalBuilder] proc raised: #{e.class}: #{e.message}")
        nil
      end
    end
  end
end

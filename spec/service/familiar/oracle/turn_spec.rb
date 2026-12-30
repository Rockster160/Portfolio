require "rails_helper"
require_relative "turn_helpers"

RSpec.describe Familiar::Oracle::Turn do
  include_context "a Familiar turn"

  # A standing reminder has one small job, and a held idea in front of the turn
  # gets read out beside it.
  describe "a turn told to leave the held ideas out", :request do
    before {
      user.lore.create!(kind: :stash, content: "Cut the pantry clutter", category: :home, status: :active)
    }

    def asked_with(**metadata)
      answer(
        seed_says("Tell them how many days are left.", source: "reminder", **metadata),
        [
          { tool_calls: [{ name: :get_context, arguments: { "sections" => ["stashed_ideas"], "list" => nil } }] },
          { text: "158 days!" },
        ],
      ).calls
    end

    it "has them in neither the prompt nor the lookup" do
      requests = asked_with(leave_out: %w[stashed_ideas])

      expect(requests.length).to eq(2)
      expect(requests.map { |sent| [sent.instructions, sent.input].to_s }.join).not_to include("pantry clutter")
    end

    it "still has them on any other turn it starts itself, like What now" do
      requests = asked_with

      expect(requests.first.instructions).to include("pantry clutter")
      expect(requests.last.input.to_s).to include("pantry clutter")
    end
  end

  # The reminder a reply answers rides on the prompt with its id, so moving or
  # snoozing "it" never has to guess between reminders named in the transcript.
  describe "the reminder they are answering", :request do
    def rang!(body, id: 76, at: 2.minutes.ago)
      convo.messages.create!(
        user: user, direction: :inbound, state: :delivered, body: "Reminder: #{body}",
        metadata: { "kind" => "familiar", "source" => "reminder", "reminder_id" => id }, created_at: at,
      )
    end

    def instructions_for(text)
      run([{ text: "Sure!" }], text: text).calls.first.instructions
    end

    it "rides on every turn with its id, so nothing has to be looked up or fuzzy-matched" do
      rang!("Steak will be dinner.")
      instructions = instructions_for("let's try in about 90 minutes")

      expect(instructions).to include("Steak will be dinner")
      expect(instructions).to match(/answering_reminder.*76/)
    end

    it "says nothing when the last thing said was not a reminder" do
      convo.messages.create!(
        user: user, direction: :inbound, state: :delivered, body: "How's it going?",
        metadata: { "kind" => "familiar" }, created_at: 2.minutes.ago,
      )

      expect(instructions_for("fine")).not_to include("answering_reminder")
    end

    # Two reminders ringing in the same second: the second one's turn was told
    # it was answering the first, and read that one back instead of its own.
    it "is left off a turn another reminder started, which answers nothing" do
      rang!("Check your tasks for the day.")
      seed = seed_says("Tell them how many days are left until Memorial Day.", source: "reminder")

      instructions = answer(seed, [{ text: "Sure!" }]).calls.first.instructions

      expect(instructions).not_to include("Check your tasks")
    end

    # The same window the talent searches, so the two agree about what counts as
    # "the one they're looking at".
    it "lets go once it is well outside the snooze window" do
      rang!("Steak will be dinner.", at: (Familiar::Talents::SNOOZE_WINDOW + 1.hour).ago)

      expect(instructions_for("push it an hour")).not_to include("answering_reminder")
    end

    # A receipt posted under the reminder must not hide it.
    it "looks past a chip sitting on top of it" do
      rang!("Steak will be dinner.", at: 5.minutes.ago)
      convo.messages.create!(
        user: user, direction: :inbound, state: :delivered, body: "Familiar set a reminder",
        metadata: { "kind" => "familiar_activity" }, created_at: 1.minute.ago,
      )

      expect(instructions_for("push it an hour")).to include("Steak will be dinner")
    end
  end

  describe "the reply bubble" do
    it "streams into one bubble and settles it to delivered" do
      run([{ text: "Hey there, good to hear from you." }])

      expect(reply.body).to eq("Hey there, good to hear from you.")
      expect(reply.state).to eq("delivered")
      expect(reply.delivered_at).to be_present
      expect(reply.metadata["kind"]).to eq("familiar")
    end

    it "marks the bubble failed with the error rather than leaving it streaming" do
      run([{ error: "upstream exploded" }])

      expect(reply.state).to eq("failed")
      expect(reply.body).to eq(described_class::FAILURE_BODY)
      expect(reply.metadata["error"]).to include("upstream exploded")
    end

    # A check-in's seed asks for silence when nothing is left worth asking, so
    # an empty turn there is the right answer rather than a failure - and for
    # a check-in the reply is the notification.
    describe "a check-in with nothing left to ask" do
      def check_in(rounds)
        answer(seed_says("Check in on it.", source: :check_in), rounds)
      end

      # Hidden is what keeps it out of the thread, out of the unread count and
      # out of the notifier — and what takes the pulsing "…" off a screen that
      # was already watching, since the client removes a node that arrives
      # marked hidden.
      it "delivers an empty, hidden reply and never pushes it" do
        expect(MessageNotifier).not_to receive(:notify)

        check_in([{ error: Familiar::Oracle::Client::EMPTY_TURN }])

        expect(reply.body).to eq("")
        expect(reply.state).to eq("delivered")
        expect(reply.metadata["hidden"]).to be(true)
      end

      # A turn that went wrong is still a turn that went wrong.
      it "still says so when the failure is a real one" do
        check_in([{ error: "upstream exploded" }])

        expect(reply.state).to eq("failed")
        expect(reply.body).to eq(described_class::FAILURE_BODY)
      end
    end

    # Nobody saw a seed arrive, so a failed one can't be asked for again by the
    # person. The apology names what it was reading, and the turn has one more
    # go of its own.
    describe "a seed nobody asked for" do
      # Queued, not run: Sidekiq is inline here, and a retry that actually runs
      # posts a second reply that every assertion below would then read instead.
      before { allow(FamiliarDeliverWorker).to receive(:perform_in) }

      def seed(rounds, **extra)
        message = seed_says(
          "Job mail arrived.",
          source:     :job_mail_watcher,
          seed_label: "the email from ApartmentIQ",
          **extra,
        )
        answer(message, rounds)
        message
      end

      # The mail is not theirs to ask for again — they never saw it arrive.
      it "names what it was reading and queues one more go at the same seed" do
        expect(FamiliarDeliverWorker).to receive(:perform_in).once

        original = seed([{ error: "timed out" }])
        copy = convo.messages.where(direction: :outbound).order(:id).last

        expect(reply.body).to include("the email from ApartmentIQ")
        expect(copy.id).not_to eq(original.id)
        expect(copy.body).to eq(original.body)
        expect(copy.metadata["retry_of"]).to eq(original.id)
      end

      # Once. A copy that fails again is a provider that is down, not a stall.
      it "does not have a third go" do
        expect(FamiliarDeliverWorker).not_to receive(:perform_in)

        seed([{ error: "timed out" }], retry_of: 1)
      end

      # The guard start_over? carries, for the same reason: re-running a seed
      # whose first attempt already logged something logs it twice.
      it "leaves it alone when something already ran" do
        allow(Familiar::Talents).to receive(:acts?).and_return(true)
        expect(FamiliarDeliverWorker).not_to receive(:perform_in)

        seed([
          { tool_calls: [{ name: :log_event, arguments: { "name" => "Coffee" } }] },
          { error: "timed out" },
        ])
      end

      # The next sixty seconds are no likelier to work, and Familiar::Outage is
      # already the thing tracking it.
      it "does not retry into an outage" do
        expect(FamiliarDeliverWorker).not_to receive(:perform_in)

        seed([{ error: "insufficient_quota", error_kind: :outage }])
      end

      # A turn the person started needs none of this: they can see what they
      # sent, and the words for asking again are their own.
      it "leaves a typed message with the plain apology" do
        run([{ error: "timed out" }])

        expect(reply.body).to eq(described_class::FAILURE_BODY)
      end
    end

    # A job-mail seed is two instructions - say what the mail says, then call
    # the talent - and a reply that only does the first is true, well said and
    # claims nothing, so no guard that reads words can catch it. The seed names
    # the call it wants (`seed_call`), and that is what the turn checks.
    describe "a seed whose call never came" do
      # Sidekiq runs inline here, so without this the queued retry re-enters the
      # turn on the spot with a fake client that has no rounds left.
      before { allow(FamiliarDeliverWorker).to receive(:perform_in) }

      def job_seed(rounds, call: "add_job_note", **extra)
        message = seed_says(
          "Job mail arrived.",
          source:     :job_mail_watcher,
          seed_label: "the email from CentralReach",
          seed_call:  call,
          **extra,
        )
        answer(message, rounds)
      end

      # `converse` says so in the log when it starts over, which is the one
      # signal that separates a second ATTEMPT from the ordinary second round a
      # tool call already costs.
      def started_over?
        allow(Rails.logger).to receive(:warn)
        yield
        have_received(:warn).with(/nothing landed on attempt/)
      end

      it "goes again rather than letting the prose stand for the call" do
        matcher = started_over? {
          job_seed([
            { text: "CentralReach confirmed they got your application." },
            { text: "Logged it.", tool_calls: [{ name: :log_event, arguments: { "name" => "Coffee" } }] },
          ])
        }

        expect(Rails.logger).to matcher
        expect(reply.body).to eq("Logged it.")
      end

      # The second attempt is the last one INSIDE the turn. Words are better
      # than an error bubble when the model simply will not reach for it.
      it "keeps the second attempt's words even when it still calls nothing" do
        job_seed([
          { text: "CentralReach confirmed they got your application." },
          { text: "CentralReach acknowledged your application." },
        ])

        expect(reply.body).to eq("CentralReach acknowledged your application.")
        expect(reply.state).to eq("delivered")
      end

      # ...and then the whole seed goes round once more from a clean build.
      describe "when both attempts inside the turn wrote only words" do
        let(:copy) { convo.messages.where(direction: :outbound).order(:id).last }

        before {
          job_seed([
            { text: "CentralReach confirmed they got your application." },
            { text: "CentralReach acknowledged your application." },
          ])
        }

        # The first attempt's words are already in the thread and were fine, so
        # the copy is told to make the call rather than say it again.
        it "queues a hidden copy of the seed that asks for the call" do
          expect(FamiliarDeliverWorker).to have_received(:perform_in).with(
            described_class::SEED_RETRY_DELAY, copy.id
          )
          expect(copy.metadata).to include("hidden" => true, "seed_call" => "add_job_note")
          expect(copy.metadata["retry_of"]).to be_present
          expect(copy.body).to start_with(described_class::SEED_CALL_RETRY)
          expect(copy.body).to end_with("Job mail arrived.")
        end
      end

      # A dropped proposal leaves FALLBACK_BODY, a question about a mail they
      # never wrote. On a seed that would go out as a push, so the reply goes
      # quiet instead and the seed goes round again.
      describe "when the one call it had was discarded" do
        before {
          allow(Familiar::ProposalBuilder).to receive(:create).and_return(action: nil, auto_ran: false)
          allow(MessageNotifier).to receive(:notify)
          job_seed([{
            tool_calls: [
              { name: :add_job_note, arguments: { "company" => "Koala Health", "note" => "they replied", "reply" => "Filed it." } },
            ],
          }])
        }

        it "goes quiet, pushes nothing, and still sends the seed round again" do
          expect(reply.body).to eq("")
          expect(reply.metadata).to include("hidden" => true, "silent" => true)
          expect(MessageNotifier).not_to have_received(:notify)
          expect(FamiliarDeliverWorker).to have_received(:perform_in)
        end
      end

      # Once. The copy carries `retry_of`, and a copy never makes another.
      it "does not send a retry round again" do
        job_seed(
          [
            { text: "CentralReach confirmed they got your application." },
            { text: "CentralReach acknowledged your application." },
          ],
          retry_of: 1,
        )

        expect(FamiliarDeliverWorker).not_to have_received(:perform_in)
      end

      # A card IS the call landing. Going again would propose the same beat
      # twice.
      it "neither starts over nor queues a retry when a card went up" do
        allow(Familiar::ProposalBuilder).to receive(:create).and_return(
          action:   instance_double(ConversationAction, buttons: [{ "status" => "pending" }]),
          auto_ran: false,
        )

        matcher = started_over? {
          job_seed([
            {
              text:       "CentralReach got it.",
              tool_calls: [{ name: :log_event, arguments: { "name" => "Coffee" } }],
            },
            { text: "CentralReach got it." },
          ])
        }

        expect(Rails.logger).not_to matcher
        expect(FamiliarDeliverWorker).not_to have_received(:perform_in)
      end

      # A check-in or a briefing is asked for WORDS. Neither names a call, and
      # neither may be sent round again for want of one.
      it "neither starts over nor queues a retry for a seed that named no call" do
        matcher = started_over? {
          job_seed([{ text: "Morning! Nothing on today." }], call: nil)
        }

        expect(Rails.logger).not_to matcher
        expect(FamiliarDeliverWorker).not_to have_received(:perform_in)
      end
    end

    # Only a check-in is asked for silence. A briefing that comes back with
    # nothing has failed, and has to say so.
    it "still reports an empty turn nobody asked to be silent" do
      run([{ error: Familiar::Oracle::Client::EMPTY_TURN }])

      expect(reply.state).to eq("failed")
      expect(reply.body).to eq(described_class::FAILURE_BODY)
    end

    it "never leaves a bubble in streaming state after an unexpected crash" do
      client = FakeFamiliarClient.new([
        { text: "whatever", tool_calls: [{ name: :log_event, arguments: { "name" => "Coffee" } }] },
      ])
      allow(Familiar::ProposalBuilder).to receive(:create).and_raise("kaboom")

      described_class.run!(user_says("hi"), client: client)

      expect(reply.state).to eq("failed")
    end
  end

  describe "expression handling" do
    # The turn never sets the face itself. It hands Familiar::Sentiment two facts
    # about the errand - whether something ran and whether it worked - and the
    # reading decides the rest.
    it "leaves the persistent mood exactly where it was" do
      run([{ text: "Nice." }])

      expect(convo.reload.familiar_expression).to eq("happy")
    end

    # Nothing asks for a [[mood:]] marker, so one that turns up is stray output:
    # stripped like any other leaked marker, and logged, because it means some
    # prompt section still teaches it.
    it "treats a leading [[mood:]] as stray output rather than an instruction" do
      run([{ text: "[[mood:sad]] Oh no, that's rough." }])

      expect(convo.reload.familiar_expression).to eq("happy") # unchanged
      expect(reply.body).to eq("Oh no, that's rough.")
    end

    it "strips one from the middle of a line too" do
      run([{ text: "Right. [[mood:happy]] Sorted." }])

      expect(reply.body).not_to include("[[mood:")
      expect(reply.body).to include("Right.", "Sorted.")
    end

    it "settles the expression even on a failed turn so thinking cannot stick" do
      expect(Familiar::ExpressionState).to receive(:settle!).with(convo)

      run([{ error: "nope" }])
    end

    # A talent can run to completion and still report a miss ("couldn't get a
    # frame"), which the tool layer can't tell from a success. Only the words
    # know, so the words decide `landed`; which face that becomes is
    # Familiar::Sentiment's job.
    context "when the pet has no face of its own and something ran" do
      before do
        convo.update_columns(familiar_expression: "neutral")
        allow(Familiar::ProposalBuilder).to receive(:create).and_return(action: nil, auto_ran: true)
      end

      def acts_then_says(text)
        run([
          { tool_calls: [{ name: :log_event, arguments: { "name" => "Coffee" } }] },
          { text: text },
        ])
      end

      it "says it didn't land when the reply reports a miss" do
        expect(Familiar::Sentiment).to receive(:later).with(
          convo,
          acted:        true,
          landed:       false,
          unprompted:   false,
          mood_session: nil,
        )

        acts_then_says("Hmm. I couldn't get a frame from the backyard camera, and it didn't say why.")
      end

      it "says it landed when the reply says it worked" do
        expect(Familiar::Sentiment).to receive(:later).with(
          convo,
          acted:        true,
          landed:       true,
          unprompted:   false,
          mood_session: nil,
        )

        acts_then_says("Kitchen lights are on now.")
      end

      # The one cheerful phrase that would otherwise read as a setback.
      it "does not read looking forward to something as a miss" do
        expect(Familiar::Sentiment).to receive(:later).with(
          convo,
          acted:        true,
          landed:       true,
          unprompted:   false,
          mood_session: nil,
        )

        acts_then_says("Timer's set. I can't wait to hear how it goes!")
      end

      # The reading is the only thing that sets the face, so it is asked for
      # whatever face is already on.
      it "asks whatever face the pet is already wearing" do
        convo.update_columns(familiar_expression: "loving")

        expect(Familiar::Sentiment).to receive(:later).with(
          convo,
          acted:        true,
          landed:       true,
          unprompted:   false,
          mood_session: nil,
        )

        acts_then_says("Kitchen lights are on now.")
      end
    end
  end

  # A lead-in written before a call and the answer written after it are two
  # drafts of one reply that share almost no words, so no text comparison can
  # pair them. Only the round that had the outcome gets to speak.
  describe "when the model writes a lead-in before it acts" do
    it "shows only the round that spoke last" do
      run([
        {
          text:       "Yesss, counting three more waters. Let me match that up.",
          tool_calls: [{ name: :get_context, arguments: { "sections" => ["chores_all"] } }],
        },
        { text: "Yessss, three waters counted." },
      ])

      expect(reply.body).to eq("Yessss, three waters counted.")
    end

    it "does not feed the discarded lead-in back, so the answer stands alone" do
      client = run([
        { text: "One sec.", tool_calls: [{ name: :get_context, arguments: { "sections" => ["chores_all"] } }] },
        { text: "Nothing left on your list." },
      ])

      carried = client.calls.last.input.select { |i| i[:role] == :assistant }
      expect(carried.pluck(:content)).not_to include("One sec.")
      expect(reply.body).to eq("Nothing left on your list.")
    end

    it "keeps the earlier line when the final round says nothing at all" do
      # Ran the budget out mid-chain. A stale lead-in still beats a blank bubble.
      run([
        {
          text:       "Let me take a look.",
          tool_calls: [{ name: :get_context, arguments: { "sections" => ["chores_all"] } }],
        },
        { tool_calls: [{ name: :get_context, arguments: { "sections" => ["lists"] } }] },
      ])

      expect(reply.body).to eq("Let me take a look.")
    end
  end

  # A reply ending on "If you want, I can also..." buys a round trip and nothing
  # else when the answer is nearly always yes, so the offer is sent back to be
  # done instead.
  describe ".trailing_offer?" do
    def offer?(text) = described_class.trailing_offer?(text)

    it "catches an offer trailing a reply, in either order and as a question" do
      [
        "Here's the chart. If you want, I can also add a column for the date.",
        "That's the lot. I can tidy up the next bit too if you want.",
        "That looks right. Want me to turn that into a checklist?",
        "All set. Would you like me to print it out?",
        "Done. Let me know if you'd like a copy.",
      ].each { |said| expect(offer?(said)).to be(true), "not caught: #{said}" }
    end

    it "leaves a bare question, a mid-reply offer, look-alike advice and plain replies alone" do
      [
        # A turn that is ONLY a question asked one, which is sometimes right.
        "Would you like me to send that to Chelsea?",
        # Position is the whole test. In the middle it is part of the reply.
        "If you want, I can add a column. Here's the chart as it stands.",
        "Start with the pH. If you want a stable tank, that's the one that moves everything else.",
        "I've added it to the list. The bins go out tonight.",
      ].each { |said| expect(offer?(said)).to be(false), "false positive: #{said}" }
    end
  end

  describe "the trailing offer round" do
    def nudged?(client)
      nudge = described_class::TRAILING_OFFER_NUDGE
      client.calls.any? { |call| call.input.pluck(:content).include?(nudge) }
    end

    it "sends the offer back to be done" do
      offer  = "Sunscreen, towels and snacks are the big three. Want me to make a checklist?"
      client = run(
        [
          { text: offer },
          { text: "Here's the checklist." },
        ],
        text: "Thinking about packing for the beach.",
      )

      expect(nudged?(client)).to be(true)
    end

    # Doing the offer on an answer to a question would change what they only
    # asked about.
    it "leaves an offer alone on an answer to a question" do
      offer  = "Yep, it fires at 5:45 every day, not 6. Want me to move it to 6?"
      client = run([{ text: offer }], text: "Do we still have the good morning ritual at 6?")

      expect(nudged?(client)).to be(false)
      expect(reply.body).to eq(offer)
    end
  end

  # A fired reminder is `deliver_plain`'s own message, carrying
  # `source: reminder` metadata, and it is never part of a reply. So the wire
  # format inside one is always written rather than delivered.
  # Loose reminder text in a reply also lands in the transcript, where a later
  # turn can mistake it for the real one.
  describe "when a reply writes out a reminder it never fired" do
    it "drops the line and keeps what was actually said" do
      said = "Aww, thank you!!\n\nReminder: Take Costco returns back to Costco."
      run([{ text: said }], text: "You are a genius!")

      expect(reply.body).to eq("Aww, thank you!!")
    end

    it "takes one sitting mid-reply" do
      run([{ text: "Sure thing.\nReminder: bins go out tonight.\nAnything else?" }], text: "thanks")

      expect(reply.body).to eq("Sure thing.\nAnything else?")
    end

    # Nothing survives, so there is nothing honest left to send. It goes down
    # the same road as any other turn with nothing to say.
    it "goes silent when the reminder was the whole reply" do
      run([{ text: "Reminder: Take Costco returns back to Costco." }], text: "You are a genius!")

      expect(reply.body).to eq("")
      expect(reply.reload.metadata).to include("hidden" => true, "silent" => true)
    end

    it "leaves the word alone in an ordinary sentence" do
      run([{ text: "I'll set a reminder: want it at 5 or 6?" }], text: "remind me later")

      expect(reply.body).to eq("I'll set a reminder: want it at 5 or 6?")
    end
  end

  # `PLACEHOLDER` is the bubble minted at turn start and the client draws it as
  # a live pulse, so a finished reply of exactly that is a typing indicator that
  # never resolves. A turn with nothing to say goes silent instead: the bubble
  # is withdrawn, hidden, and the pulse comes off the screens waiting on it.
  describe "when the model answers with nothing but the typing indicator" do
    it "withdraws the bubble rather than delivering a reply that reads as still thinking" do
      run([{ text: described_class::PLACEHOLDER }], text: "Dealeo!")

      expect(reply.body).to eq("")
      expect(reply.reload).to be_delivered
      expect(reply.metadata).to include("hidden" => true, "silent" => true)
    end

    it "counts it as empty however it is spaced" do
      run([{ text: " #{described_class::PLACEHOLDER}\n" }], text: "Excellent!")

      expect(reply.body).to eq("")
    end

    it "leaves a reply that merely ENDS in one alone" do
      run([{ text: "Getting to that now…" }], text: "and the bins?")

      expect(reply.body).to eq("Getting to that now…")
    end
  end

  # The same sentence twice in one bubble is said once.
  describe "a reply that repeats itself" do
    # A mood marker is stripped before the comparison, so copies that differ
    # only by one are still one. A second copy that is the TAIL of the first is
    # contained in it, which catches short repeats under the word floor.
    it "says it once when the copies match, differ by a marker, or one contains the other" do
      [
        ["Kk! TV’s off.\n\nKk! TV’s off.", "Kk! TV’s off."],
        ["[[mood:uwu]]Kk! TV’s off.\n\nKk! TV’s off.", "Kk! TV’s off."],
        ["Sure thing, what time later?\n\nWhat time later?", "Sure thing, what time later?"],
      ].each do |said, shown|
        run([{ text: said }], text: "what's up")

        expect(reply.body).to eq(shown)
      end
    end

    # A paragraph ADDING to the one above it is not a repeat, and two short
    # acknowledgements are the pair the word floor exists to protect.
    it "keeps paragraphs that say different things, say more, or are too short to judge" do
      [
        "First thing.\n\nSecond thing.",
        "Water the plants.\n\nWater the plants at five, before you go.",
        "Okie!\n\nOk!",
      ].each do |said|
        run([{ text: said }], text: "what's up")

        expect(reply.body).to eq(said)
      end
    end
  end

  describe "malformed and unknown tool calls" do
    it "discards an unknown talent without losing the prose" do
      run([{
        text:       "Sure thing.",
        tool_calls: [{ name: :not_a_real_talent, arguments: { "x" => 1 } }],
      }])

      expect(reply.body).to eq("Sure thing.")
      expect(reply.state).to eq("delivered")
      expect(ConversationAction.find_by(message_id: reply.id)).to be_nil
    end

    # The question is on screen right under the bubble, so "I don't quite
    # follow" over it says the opposite of what happened.
    it "points at the choice it put up rather than saying it didn't follow", :request do
      household = user.reload.chore_household || ChoreHousehold.create!(name: "Home", owner_user: user)
      ["Light Load Dishes", "Medium~Normal Load Dishes", "Unload Dishwasher"].each { |name|
        create(:chore, created_by_user: user, chore_household: household, name: name)
      }
      run([
        { text: "", tool_calls: [{ name: :complete_chore, arguments: { "chore" => "load dishwasher" } }] },
        { text: "" },
      ])
      turn_reply = convo.messages.where(direction: :inbound).where("metadata ->> 'kind' = 'familiar'").last

      expect(turn_reply.body).to eq(described_class::ASKED_BODY)
    end

    it "falls back to an honest body when there is no prose and nothing survived" do
      run([{ text: "", tool_calls: [{ name: :not_a_real_talent, arguments: {} }] }])

      expect(reply.body).to eq(described_class::FALLBACK_BODY)
    end
  end

  describe "the request it builds", :request do
    it "sends the conversation history as roles, oldest first" do
      convo.messages.create!(user: user, direction: :outbound, state: :delivered, body: "morning")
      convo.messages.create!(
        user: user, direction: :inbound, state: :delivered, body: "Morning!", metadata: { "kind" => "familiar" },
      )

      client = run([{ text: "ok" }], text: "what's up")

      expect(client.calls.first.input).to eq([
        { role: :user, content: "morning" },
        { role: :assistant, content: "Morning!" },
        { role: :user, content: "what's up" },
      ])
    end

    # The face is Familiar::Sentiment's, so none of it is offered: no talent to
    # set one, no marker protocol, and not even which face is currently on.
    it "offers get_context, the silent and read talents, and the proposal registry, and nothing about the face" do
      client = run([{ text: "ok" }])

      names = client.calls.first.tools.pluck(:name)
      expect(names).to include(:get_context, :add_note, :remember, :complete_chore, :log_event, :view_image)
      expect(names).not_to include(:set_mood)
      expect(client.calls.first.instructions).not_to include("[[mood:", "pet_expression", "[[propose:")
    end

    # A seed that names its talents (`seed_talents`) is offered exactly those,
    # so a job-mail seed can't reach for a chore it was never sent about.
    describe "a seed that names the talents it came for" do
      def seeded(rounds, talents)
        message = seed_says(
          "Job mail just arrived.",
          source:       :job_mail_watcher,
          seed_call:    :add_job_note,
          seed_talents: talents,
        )
        answer(message, rounds)
      end

      # The job talents themselves are owner-only, so the pair here stands in for
      # them: what is under test is that the seed's list is the whole list.
      it "is offered those and nothing else" do
        client = seeded([{ text: "Aura got your application." }], %w[log_event add_list_item])

        expect(client.calls.first.tools.pluck(:name)).to contain_exactly(:log_event, :add_list_item)
      end

      # `complete_chore` is the one it must not have been able to reach.
      it "cannot reach a talent the seed never asked for" do
        client = seeded([{ text: "Aura got your application." }], %w[log_event])

        expect(client.calls.first.tools.pluck(:name)).not_to include(:complete_chore, :get_context)
      end

      # A seed naming a talent this person may not use is left with nothing rather
      # than with the run of the house.
      it "never adds one back" do
        user.update!(familiar_features: Familiar::Features::DEFAULT)
        client = seeded([{ text: "Aura got your application." }], %w[add_job_note])

        expect(client.calls.first.tools).to be_empty
      end

      # The round after the call answers the call's result, and the last round
      # is the reply - so the push can come back as a receipt for the filing.
      describe "answered with a receipt for the filing" do
        let(:filing) {
          {
            name:      :add_job_note,
            arguments: {
              "company" => "iCapital",
              "note"    => "The PCIIA terms are standard and not negotiable.",
              "summary" => "HR clarified offer terms around the PCIIA and non-compete.",
            },
          }
        }

        before {
          user.grant_familiar_features!(:job_search)
          JobApplication.create!(user: user, company: "iCapital", status: :offer)
        }

        it "says what was filed instead" do
          seeded(
            [
              { text: "iCapital says the PCIIA is standard.", tool_calls: [filing] },
              { text: "Done. iCapital’s note is on the row now." },
            ],
            %w[add_job_note add_job_application],
          )

          expect(reply.body).to eq("iCapital: HR clarified offer terms around the PCIIA and non-compete.")
        end

        it "leaves a sentence about the mail alone" do
          seeded(
            [
              { tool_calls: [filing] },
              { text: "Set for Tuesday at 11:30am with iCapital." },
            ],
            %w[add_job_note add_job_application],
          )

          expect(reply.body).to eq("Set for Tuesday at 11:30am with iCapital.")
        end
      end

      # Every other self-initiated seed - a check-in, a lookout, a reminder - is
      # asked for WORDS, and whatever they say back can go anywhere.
      it "leaves a seed that names none of them with the full set" do
        seed = seed_says("Check in on it.", source: :check_in)
        client = answer(seed, [{ text: "How's the eye?" }])

        expect(client.calls.first.tools.pluck(:name)).to include(:complete_chore, :get_context)
      end
    end
  end

  # The Mini's client opens every talent up front, and runs the mood reading in
  # the same session as the turn.
  describe "a client that sends every talent up front", :request do
    let(:everything_client) {
      Class.new(FakeFamiliarClient) {
        attr_reader :finished

        def opens_everything?
          true
        end

        def finish
          @finished = true
        end
      }
    }
    let(:indexed) { Familiar::TalentIndex.indexed(user: user, conversation: convo).first }

    it "gives the client the mood reading to start, and the face its session" do
      client = Class.new(everything_client) {
        attr_accessor :mood

        def mood_session
          "s1"
        end
      }.new([{ text: "Hey!" }])
      allow(Familiar::Sentiment).to receive(:later)

      described_class.run!(user_says("hi"), client: client)

      expect(client.mood).to include(system: Familiar::Sentiment::PROMPT)
      expect(Familiar::Sentiment).to have_received(:later).with(
        convo, hash_including(mood_session: "s1"),
      )
    end

    it "offers each talent in full, runs a bare call, and ends the client's session" do
      client = everything_client.new([
        { tool_calls: [{ name: indexed[:name], call_id: "c1", arguments: {} }] },
        { text: "Done." },
      ])
      described_class.run!(user_says("go"), client: client)

      offered = client.calls.first.tools.find { |schema| schema[:name].to_s == indexed[:name].to_s }
      full = Familiar::Talents.function_schema(indexed, user: user)
      expect(offered[:parameters]).to eq(full[:parameters])
      output = client.calls.second.input.find { |item| item[:type] == :function_call_output }
      expect(output[:output]).not_to include("only opened it")
      expect(client.finished).to be(true)
    end
  end

  # An image's pixels are sent once, on the turn it arrives, and every replay
  # after that is just its filename - so view_image is the only way back to a
  # picture. A function_call_output is a string and can't carry one, which is
  # why the talent stages a user item for Turn to splice in behind the output.
  describe "re-opening an image the person sent earlier" do
    before { ActiveStorage::Current.url_options = { host: "example.com", protocol: "https" } }
    after  { ActiveStorage::Current.url_options = nil }

    it "puts the pixels back on the input for the round that follows the call" do
      old = convo.messages.create!(user: user, direction: :outbound, state: :sent, body: "look")
      old.files.attach(io: StringIO.new("png-bytes"), filename: "chart.png", content_type: "image/png")

      client = run(
        [
          { tool_calls: [{ name: :view_image, arguments: { "message_id" => old.id } }] },
          { text: "Top left says 42." },
        ],
        text: "what was the number again?",
      )

      # Round one only names it; round two is where it can actually be seen.
      expect(client.calls.first.input.to_s).not_to include("input_image")
      reopened = client.calls.last.input.last
      expect(reopened[:role]).to eq(:user)
      expect(reopened[:content].pluck(:type)).to eq([:input_text, :input_image])
      expect(reply.body).to eq("Top left says 42.")
    end
  end

  describe "stray marker defense" do
    # Deliberately not a completion claim - "Done." on its own is retracted,
    # which would mask what this is actually testing.
    it "strips a marker the model emitted anyway rather than showing brackets" do
      run([{ text: "Good to hear. [[mood: happy]]" }])

      expect(reply.body).to eq("Good to hear.")
    end
  end

  describe "cost accounting" do
    it "records one usage row per API call and stamps the total onto the reply" do
      run([{ text: "Nice." }])

      rows   = FamiliarUsage.where(message_id: reply.id)
      rollup = reply.metadata["usage"]
      expect(rows.count).to eq(1)
      expect(rows.first).to have_attributes(kind: "turn", model: "gpt-5.4-mini", user_id: user.id)
      expect(rows.first.cost_micros).to be > 0
      expect(rollup).to include(
        "calls" => 1, "input_tokens" => 1_000, "cached_input_tokens" => 800, "output_tokens" => 100,
      )
      expect(rollup["cost_micros"]).to eq(rows.sum(:cost_micros))
    end

    it "records a row per round when the turn round-trips through get_context" do
      run([
        { text: "One sec.", tool_calls: [{ name: :get_context, arguments: { "sections" => ["chores_all"] } }] },
        { text: "Nothing left." },
      ])

      expect(FamiliarUsage.where(message_id: reply.id).count).to eq(2)
    end

    it "still records and stamps cost when the turn fails" do
      # A failed or truncated response consumed tokens and bills for them.
      run([{ error: "context length exceeded" }])

      expect(reply.state).to eq("failed")
      expect(FamiliarUsage.where(message_id: reply.id).count).to eq(1)
      expect(reply.metadata["usage"]["cost_micros"]).to be > 0
    end

    it "records nothing when the request was rejected outright and billed nothing" do
      run([{ error: "invalid schema", usage: nil }])

      expect(FamiliarUsage.where(message_id: reply.id)).to be_empty
    end

    it "does not fail a turn just because usage could not be recorded" do
      allow(FamiliarUsage).to receive(:record!).and_raise("accounting is down")

      run([{ text: "Still fine." }])

      expect(reply.body).to eq("Still fine.")
      expect(reply.state).to eq("delivered")
    end
  end

  # A function call ENDS the model's turn — it writes no text alongside one and
  # expects the tool output back before saying anything. So every call has to be
  # answered, or an action turn produces an empty bubble.
  describe "giving the model a turn to speak after it calls a tool" do
    it "answers a silent tool call so a housekeeping-only turn still says something" do
      # A turn whose only call is housekeeping still owes the person a reply.
      run([
        { text: "", tool_calls: [{ name: :add_note, arguments: { "fact" => "today was rough" } }] },
        { text: "Oof. I'm sorry, that sounds like a lot." },
      ])

      expect(reply.body).to eq("Oof. I'm sorry, that sounds like a lot.")
    end

    it "returns an output for every call in a round, not just the readable ones" do
      client = run([
        {
          text:       "",
          tool_calls: [
            { name: :get_context, call_id: "c1", arguments: { "sections" => ["chores_all"] } },
            { name: :add_note,    call_id: "c2", arguments: { "fact" => "likes it warm" } },
            { name: :log_event,   call_id: "c3", arguments: { "name" => "Coffee" } },
          ],
        },
        { text: "All set." },
      ])

      outputs = client.calls.last.input.select { |i| i[:type] == :function_call_output }
      expect(outputs.map { |o| o[:call_id] }).to contain_exactly("c1", "c2", "c3")
    end

    it "tells the model a pending proposal has NOT happened yet" do
      ActionEvent.create!(user: user, name: "Mow", timestamp: Time.current)
      client = run([
        { text: "", tool_calls: [{ name: :edit_event, arguments: { "event" => "Mow", "notes" => "front yard" } }] },
        { text: "Want me to set that up?" },
      ])

      output = client.calls.last.input.find { |i| i[:type] == :function_call_output }
      expect(JSON.parse(output[:output])).to include("status" => "proposed")
    end

    it "tells the model an immediate action already happened" do
      client = run([
        { text: "", tool_calls: [{ name: :log_event, arguments: { "name" => "Coffee" } }] },
        { text: "Nice, knocked out." },
      ])

      output = client.calls.last.input.find { |i| i[:type] == :function_call_output }
      # log_event is level 2: fires now, dispellable.
      expect(JSON.parse(output[:output])).to include("status" => "done_dispellable")
    end

    it "tells the model when it named a talent that does not exist" do
      client = run([
        { text: "", tool_calls: [{ name: :not_a_real_talent, arguments: {} }] },
        { text: "Sorry, I can't do that one." },
      ])

      output = client.calls.last.input.find { |i| i[:type] == :function_call_output }
      expect(JSON.parse(output[:output])).to include("ok" => false)
      expect(reply.body).to eq("Sorry, I can't do that one.")
    end

    it "only builds one checklist even when proposals arrive across rounds" do
      run([
        { text: "", tool_calls: [{ name: :get_context, arguments: { "sections" => ["chores_all"] } }] },
        { text: "", tool_calls: [{ name: :log_event, arguments: { "name" => "Coffee" } }] },
        { text: "Done and done." },
      ])

      expect(ConversationAction.where(message_id: reply.id).count).to be <= 1
      expect(reply.body).to eq("Done and done.")
    end
  end

  # Call, then speak. The model stays quiet while it's calling something, we
  # resolve the call, and it writes its reply on the round after with the outcome
  # in hand, rather than writing words alongside the call before knowing
  # whether it resolved.
  describe "the call-then-speak flow" do
    it "spends a second call to speak after an action" do
      client = run([
        { tool_calls: [{ name: :log_event, arguments: { "name" => "Sandwich" } }] },
        { text: "Nice, sandwich fuel." },
      ])

      expect(client.calls.length).to eq(2)
      expect(reply.body).to eq("Nice, sandwich fuel.")
      expect(reply.state).to eq("delivered")
    end

    it "still builds the checklist off the round that called the tool" do
      run([
        { tool_calls: [{ name: :create_chore, arguments: { "name" => "Mow the lawn" } }] },
        { text: "Sure, here you go:" },
      ])

      expect(ConversationAction.find_by(message_id: reply.id)).to be_present
      expect(reply.body).to eq("Sure, here you go:")
    end

    it "runs a silent talent as its call arrives and speaks on the round after" do
      run([
        { tool_calls: [{ name: :remember, arguments: { "fact" => "Takes it black." } }] },
        { text: "Oof, I'm sorry." },
      ])

      expect(reply.body).to eq("Oof, I'm sorry.")
      expect(Lore.where(user: user).pluck(:content)).to include("Takes it black.")
    end
  end

  # An answering talent settles inside the turn, so the model has its findings
  # in front of it before it writes a word instead of guessing and correcting
  # itself a turn later.
  describe "a talent that answers in-turn" do
    def print!(name, at: 2.hours.ago)
      start = ActionEvent.create!(
        user: user, name: "PrintStart", notes: name, timestamp: at,
        data: { estimated_seconds: 2400 }
      )
      ActionEvent.create!(
        user: user, name: "PrintFinish", notes: name, timestamp: at + 40.minutes,
        data: { start_event_id: start.id, actual_seconds: 2400 }
      )
    end

    def output_of(client)
      JSON.parse(client.calls.last.input.find { |i| i[:type] == :function_call_output }[:output])
    end

    it "puts the findings in front of the model before it writes a word" do
      print!("game_tray-vase")

      client = run([
        { tool_calls: [{ name: :print_history, arguments: { "query" => "game tray" } }] },
        { text: "That's `game_tray-vase`, finished this morning." },
      ])

      output = output_of(client)
      expect(output["status"]).to eq("answered")
      expect(output["prints"].join).to include("game_tray-vase")
      expect(reply.body).to include("game_tray-vase")
    end

    it "says plainly that it found nothing rather than implying it ran" do
      client = run([
        { tool_calls: [{ name: :print_history, arguments: { "query" => "nothing like this" } }] },
        { text: "No print on record for that one." },
      ])

      expect(output_of(client)["prints"]).to be_empty
    end

    # The results were the whole point; nothing about a lookup belongs in a
    # checklist or an activity chip, running it twice would double the query,
    # and a second copy of the reply arriving as a push is what the relay used
    # to produce.
    it "leaves no proposal behind and starts no second turn of its own" do
      print!("game_tray-vase")
      allow(Familiar::ProposalBuilder).to receive(:create).and_call_original
      allow(Familiar::CompanionDelivery).to receive(:deliver_prompt)

      run([
        { tool_calls: [{ name: :print_history, arguments: { "query" => "game tray" } }] },
        { text: "Found it." },
      ])

      expect(Familiar::ProposalBuilder).not_to have_received(:create)
      expect(convo.messages.where("metadata->>'kind' = 'familiar_activity'")).to be_empty
      expect(Familiar::CompanionDelivery).not_to have_received(:deliver_prompt)
      expect(convo.messages.where(direction: :inbound).count).to eq(1)
    end
  end

  # A turn can spend several rounds on tools before a word of the reply exists,
  # and the person would otherwise see nothing but "…" for all of it.
  describe "saying what it's doing while it does it" do
    def broadcasts
      captured = []
      allow(MonitorChannel).to receive(:broadcast_to) { |_user, payload| captured << payload }
      yield
      captured.filter_map { |p| p.dig(:data, :message, :metadata, "steps") }
    end

    # `fake!` because the suite runs Sidekiq inline and a real five-minute
    # countdown has TimerFireWorker reschedule itself forever.
    it "pushes a line for each tool call, in the order they happen" do
      steps = Sidekiq::Testing.fake! {
        broadcasts {
          run([
            { tool_calls: [{ name: :get_context, arguments: { "sections" => ["chores_all"] } }] },
            { tool_calls: [{ name: :set_timer, arguments: { "minutes" => 5 } }] },
            { text: "Timer's going." },
          ])
        }
      }

      expect(steps.last).to eq(["Going through your chores", "Starting the timer"])
    end

    # The line has to be up BEFORE the tool runs, or the slowest part of the
    # turn is exactly the part that looks like nothing is happening.
    it "announces a step before running it, not after" do
      user.spells.create!(
        name: "Print Again", attunement: 'sigil("File" TAB String(""))::String',
        code: "a = String.new(\"ok\")::String", familiar_enabled: true
      )
      ran = []
      allow(MonitorChannel).to receive(:broadcast_to) { |_u, p|
        ran << [:said, p.dig(:data, :message, :metadata, "steps")&.last]
      }
      allow(Familiar::Reprint).to receive(:call) {
        ran << [:did, "print"]
        { file: "x", sigil: "Print Again", outcome: :started, printer_said: "ok" }
      }

      run([
        { tool_calls: [{ name: :print_again, arguments: { "file" => "x" } }] },
        { text: "Printing." },
      ])

      expect(ran).to include([:said, "Asking the printer"])
      expect(ran.index([:said, "Asking the printer"])).to be < ran.index([:did, "print"])
    end

    it "doesn't stutter when the model repeats itself" do
      steps = broadcasts {
        run([
          { tool_calls: [{ name: :get_context, arguments: { "sections" => ["lists"] } }] },
          { tool_calls: [{ name: :get_context, arguments: { "sections" => ["lists"] } }] },
          { text: "Here." },
        ])
      }

      expect(steps.last).to eq(["Checking your lists"])
    end

    # They describe a turn in flight and mean nothing once it lands, so the row
    # never holds them and the finished reply is just the reply.
    it "leaves nothing behind on the message" do
      run([
        { tool_calls: [{ name: :get_context, arguments: { "sections" => ["chores_all"] } }] },
        { text: "All good." },
      ])

      expect(reply.metadata).not_to have_key("steps")
      expect(reply.body).to eq("All good.")
    end

    # A line reading "Adding a note" every time it keeps something is the noise
    # this whole thing exists to replace.
    it "says nothing for the housekeeping it does alongside the real work" do
      steps = broadcasts {
        run([
          { tool_calls: [{ name: :add_note, arguments: { "fact" => "keep this thread work" } }] },
          { tool_calls: [{ name: :get_context, arguments: { "sections" => ["lists"] } }] },
          { text: "Here." },
        ])
      }

      expect(steps.last).to eq(["Checking your lists"])
    end
  end

  describe "resolving the call before the model speaks" do
    it "hands back the resolved summary when the talent lines up" do
      ActionEvent.create!(user: user, name: "Dust shelves", timestamp: Time.current)
      client = run([
        { tool_calls: [{ name: :edit_event, arguments: { "event" => "Dust shelves", "notes" => "hallway" } }] },
        { text: "Here you go:" },
      ])

      output = client.calls.last.input.find { |i| i[:type] == :function_call_output }
      expect(JSON.parse(output[:output])).to include("status" => "proposed")
      expect(output[:output]).to include("Dust shelves")
    end

    it "reports a failure when the named thing resolves to nothing" do
      client = run([
        { tool_calls: [{ name: :complete_chore, arguments: { "chore" => "a chore that does not exist" } }] },
        { text: "I couldn't find a chore by that name - which one did you mean?" },
      ])

      output = JSON.parse(client.calls.last.input.find { |i| i[:type] == :function_call_output }[:output])
      expect(output["status"]).to eq("failed")
    end

    it "reports a failure when a required argument is missing" do
      client = run([
        { tool_calls: [{ name: :log_event, arguments: {} }] },
        { text: "What should I call it?" },
      ])

      output = JSON.parse(client.calls.last.input.find { |i| i[:type] == :function_call_output }[:output])
      expect(output["status"]).to eq("failed")
    end

    # A call repeated a round later with slightly different arguments resolves
    # to the same thing, and a level-2 talent would execute both on arrival.
    it "ignores a call the model repeats in a later round" do
      captured = nil
      allow(Familiar::ProposalBuilder).to receive(:create) { |args|
        captured = args[:markers]
        { action: nil, auto_ran: true }
      }

      run([
        { tool_calls: [{ name: :log_event, arguments: { "name" => "Coffee", "at" => "now" } }] },
        { tool_calls: [{ name: :log_event, arguments: { "name" => "Coffee" } }] },
        { text: "Got it." },
      ])

      expect(captured.length).to eq(1)
    end

    it "tells the model its repeat was ignored rather than silently dropping it" do
      client = run([
        { tool_calls: [{ name: :log_event, arguments: { "name" => "Coffee" } }] },
        { tool_calls: [{ name: :log_event, arguments: { "name" => "Coffee" } }] },
        { text: "Got it." },
      ])

      output = JSON.parse(client.calls.last.input.select { |i| i[:type] == :function_call_output }.last[:output])
      expect(output["status"]).to eq("duplicate")
    end

    # The same call twice in ONE round is the model asking for two of something,
    # which ProposalBuilder collapses into a single row with count 2.
    it "keeps two identical calls made in the same round" do
      captured = nil
      allow(Familiar::ProposalBuilder).to receive(:create) { |args|
        captured = args[:markers]
        { action: nil, auto_ran: true }
      }

      run([
        {
          tool_calls: [
            { name: :log_event, call_id: "a", arguments: { "name" => "Coffee" } },
            { name: :log_event, call_id: "b", arguments: { "name" => "Coffee" } },
          ],
        },
        { text: "Two coffees, noted." },
      ])

      expect(captured.length).to eq(2)
    end

    it "resolves without executing, so nothing lands until the checklist runs" do
      logged = ActionEvent.create!(user: user, name: "Untouched", timestamp: Time.current)

      run([
        { tool_calls: [{ name: :edit_event, arguments: { "event" => "Untouched", "name" => "Renamed" } }] },
        { text: "Tap when you're ready." },
      ])

      expect(logged.reload.name).to eq("Untouched")
    end
  end

  # A reminder firing, a lookout tripping, the morning briefing: all arrive as a
  # hidden familiar_invocation seed, and the reply to one must not be silenced by
  # presence the way ordinary back-and-forth is. MessageNotifier can't see the seed
  # by then, so the flag has to ride on the reply.
  describe "replies to something Familiar started itself" do
    def fires(text, rounds)
      answer(seed_says(text, source: :lookout), rounds)
    end

    it "marks the reply self-initiated" do
      fires("[nothing was said to you] put your Loops away", [{ text: "Loops away, friend." }])

      expect(reply.metadata["self_initiated"]).to be(true)
    end

    it "leaves the flag off an ordinary reply rather than stamping every one" do
      run([{ text: "Not much on my end." }])

      expect(reply.metadata).not_to have_key("self_initiated")
    end

    # A lookout that trips twice looks like a repeat of its own earlier
    # announcement, but the reply is the notification: waving it off means
    # nobody hears the news.
    it "gives the model a round when it waves off news nobody has heard yet" do
      client = fires("[nothing was said to you] The deploy just finished successfully.", [
        { text: "Already handled that one just now. Nothing new is waiting on my side." },
        { text: "Deploy's through clean." },
      ])

      expect(client.calls.length).to eq(2)
      expect(client.calls[1].input.pluck(:content)).to include(described_class::NOTIFY_NUDGE)
      expect(reply.body).to eq("Deploy's through clean.")
    end

    it "leaves the same sentence alone when a person actually asked" do
      client = run([{ text: "Already handled that one just now." }], text: "did you get the trash out?")

      expect(client.calls.length).to eq(1)
      expect(reply.body).to eq("Already handled that one just now.")
    end

    it "spends no round when the seed got the announcement it fired for" do
      client = fires("[nothing was said to you] The deploy just finished successfully.", [
        { text: "Deploy landed clean a second ago." },
      ])

      expect(client.calls.length).to eq(1)
    end
  end

  describe "the turn budget" do
    it "hands every round the same deadline, so round-trips can't multiply it" do
      # Deliberately not a completion claim - that would earn a corrective round
      # and a third call, which isn't what this is measuring.
      client = run([
        { text: "", tool_calls: [{ name: :get_context, arguments: { "sections" => ["chores_all"] } }] },
        { text: "You've got three left." },
      ])

      deadlines = client.calls.map(&:deadline)
      expect(deadlines.compact.length).to eq(2)
      expect(deadlines.uniq.length).to eq(1)
    end

    it "sets the deadline inside the dispatcher's lock wait, so a slow turn can't outlast it" do
      expect(described_class::TURN_BUDGET_SECONDS).to be < Familiar::TurnDispatcher::LOCK_WAIT_SECONDS
    end
  end

  describe "round limit" do
    it "stops after the cap instead of looping forever" do
      rounds = Array.new(8) {
        { text: "checking", tool_calls: [{ name: :get_context, arguments: { "sections" => ["chores_all"] } }] }
      }
      client = run(rounds)

      expect(client.calls.length).to eq(described_class::MAX_ROUNDS + 1)
      expect(reply.state).to eq("delivered")
    end

    it "says what it didn't get to when the cap stops it mid-request", :aggregate_failures do
      markers = []
      allow(Familiar::ProposalBuilder).to receive(:create) { |**args|
        markers.concat(args[:markers])
        { action: nil, auto_ran: true }
      }
      rooms = ["Yoga Room", "Master", "Bathroom", "Game Room", "Laundry Room", "Kitchen"]
      # The read beside each one keeps the rounds from counting as a list being
      # worked down, which the cap leaves alone.
      look = { name: :get_context, arguments: { "sections" => ["chores_all"] } }
      acting = rooms.map { |room|
        { text: "", tool_calls: [{ name: :log_event, arguments: { "name" => room } }, look] }
      }
      wrapped = "Added six rooms. I didn't get to the closets, so ask again for those."
      ignored = { name: :log_event, arguments: { "name" => "Closet" } }
      client = run(acting + [{ text: wrapped, tool_calls: [ignored] }])

      closing = client.calls.last
      expect(client.calls.length).to eq(described_class::MAX_ROUNDS + 1)
      expect(closing.tools).to eq([])
      note = { role: :developer, content: described_class::OUT_OF_ROUNDS_NOTE }
      expect(closing.input.last).to eq(note)
      named = markers.map { |marker| marker[:payload].to_h.with_indifferent_access[:name] }
      expect(named).to eq(rooms)
      expect(reply.body).to eq(wrapped)
    end

    it "works down a list one call per round past the cap", :aggregate_failures do
      markers = []
      allow(Familiar::ProposalBuilder).to receive(:create) { |**args|
        markers.concat(args[:markers])
        { action: nil, auto_ran: true }
      }
      boxes = Array.new(described_class::MAX_ROUNDS + 2) { |i| "Box #{i + 1}" }
      one_each = boxes.map { |box|
        { text: "", tool_calls: [{ name: :log_event, arguments: { "name" => box } }] }
      }
      client = run(one_each + [{ text: "All eight are in." }])

      named = markers.map { |marker| marker[:payload].to_h.with_indifferent_access[:name] }
      expect(named).to eq(boxes)
      expect(client.calls.length).to eq(boxes.length + 1)
      expect(reply.body).to eq("All eight are in.")
    end

    it "still stops a list that runs past what one reply can file" do
      allow(Familiar::ProposalBuilder).to receive(:create).and_return(action: nil, auto_ran: true)
      limit = described_class::MAX_STEADY_ROUNDS + described_class::MAX_ROUNDS
      one_each = Array.new(limit + 5) { |i|
        { text: "", tool_calls: [{ name: :log_event, arguments: { "name" => "Box #{i + 1}" } }] }
      }
      client = run(one_each)

      expect(client.calls.length).to eq(limit + 1)
    end

    it "says it ran out rather than handing over a partial card as the whole job" do
      allow(Familiar::ProposalBuilder).to receive(:create).and_return(action: nil, auto_ran: true)
      look = { name: :get_context, arguments: { "sections" => ["chores_all"] } }
      acting = Array.new(described_class::MAX_ROUNDS) { |i|
        { text: "", tool_calls: [{ name: :log_event, arguments: { "name" => "Box #{i + 1}" } }, look] }
      }
      ignored = { name: :log_event, arguments: { "name" => "Box 7" } }
      run(acting + [{ text: "", tool_calls: [ignored] }])

      expect(reply.body).to eq(described_class::RAN_OUT_BODY)
    end

    it "takes no extra round when the turn ends on its own", :request do
      allow(Familiar::ProposalBuilder).to receive(:create).and_return(action: nil, auto_ran: true)
      client = run([
        { text: "", tool_calls: [{ name: :complete_chore, arguments: { "chore" => "dishes" } }] },
        { text: "That's the dishes done." },
      ])

      expect(client.calls.map(&:tools)).to all(be_present)
      expect(client.calls.length).to eq(2)
    end

    it "allows look-up, then act, then speak within the cap" do
      # Subject here is the round cap, so let the proposal resolve.
      allow(Familiar::ProposalBuilder).to receive(:create).and_return(action: nil, auto_ran: true)

      client = run([
        { text: "", tool_calls: [{ name: :get_context, arguments: { "sections" => ["chores_all"] } }] },
        { text: "", tool_calls: [{ name: :complete_chore, arguments: { "chore" => "dishes" } }] },
        { text: "That's the dishes done." },
      ])

      expect(client.calls.length).to eq(3)
      expect(reply.body).to eq("That's the dishes done.")
    end
  end

  describe "an ask_me with nothing behind it" do
    def asked(text)
      run([
        {
          text:       text,
          tool_calls: [{ name: :ask_me, arguments: { "question" => "What should I add?", "var" => "item" } }],
        },
        { text: text },
      ])
    end

    it "posts no form when the reply already asks in words" do
      expect { asked("What should I add?") }.not_to change(ConversationAction, :count)
    end

    it "keeps the form when it is the only question" do
      expect { asked("On it.") }.to change(ConversationAction, :count).by(1)
    end
  end

  describe ".next_day_directive" do
    def directive(text, on:)
      travel_to(Time.find_zone(user.timezone).local(*on, 12)) { described_class.next_day_directive(text, user: user) }
    end

    it "skips a day still ahead this week, and takes the coming one once it's in the next" do
      # A Thursday.
      expect(directive("hang out next Saturday at 6:30", on: [2026, 11, 5])).to include("2026-11-14")
      # A Friday: Monday is already next week.
      expect(directive("dentist next Monday", on: [2026, 11, 6])).to include("2026-11-09")
    end

    it "says nothing without a next weekday in it" do
      expect(directive("dinner on Saturday", on: [2026, 11, 5])).to be_nil
    end
  end

  describe ".own_spell_directive" do
    let(:owner) { create(:user) }

    def spell!(name, attunement, familiar: true)
      owner.spells.create!(name: name, attunement: attunement, enabled: true, familiar_enabled: familiar, code: "")
    end

    before {
      allow(Familiar::Features).to receive(:allows_talent?).and_return(true)
      spell!("Whisper Skip Nap", "sigil()::String")
      spell!("Check-in: Ask", "morning_check_in:ask")
      spell!("Garage Lights", "garage-lights", familiar: false)
    }

    it "names the automation a request says the words of, however they're spelled" do
      {
        "skip nap"                                             => "Whisper Skip Nap",
        "Skip Whisper's nap"                                   => "Whisper Skip Nap",
        "I want to do a check in for yesterday since I forgot" => "Check-in: Ask",
        "send me a checkin"                                    => nil,
      }.each { |text, name|
        directive = described_class.own_spell_directive(text, user: owner)
        name ? expect(directive).to(include("\"#{name}\""), text) : expect(directive).to(be_nil, text)
      }
    end

    it "says nothing for one shared word, or a spell Familiar can't run" do
      expect(described_class.own_spell_directive("skip the dishes chore today", user: owner)).to be_nil
      expect(described_class.own_spell_directive("turn on the garage lights", user: owner)).to be_nil
    end
  end

  describe ".screen_directive" do
    it "points a question about a piece of the app at the screen" do
      [
        "It looks like you have a lot of notifications how do I go through those so they stop alerting me",
        "the little number next to your picture has nine but there's only seven what's up with that?",
        "something can stay on your shelf - where does that show?",
      ].each { |text| expect(described_class.screen_directive(text)).to be_present, text }
    end

    it "leaves questions about anything else alone" do
      ["how do I make soup", "where is the dentist", "how do I see my agenda?"].each { |text|
        expect(described_class.screen_directive(text)).to be_nil, text
      }
    end
  end

  describe ".go_directive" do
    it "sends a go with nowhere named to the sigils" do
      ["Take me", "Let's go", "lets go!", "Okay, take me to"].each { |text|
        expect(described_class.go_directive(text)).to be_present, text
      }
    end

    it "sends a go with a place named to the call that goes there" do
      [
        "Take me to Lucky One's",
        "navigate to Costco",
        "directions to the park",
        "Can you navigate me there?",
        "could you please take me to 5121 W Black Twig Drive",
      ].each { |text|
        expect(described_class.go_directive(text)).to eq(described_class::GO_TO_DIRECTIVE), text
      }
    end

    it "leaves anything else alone" do
      [
        "let's go to the park later?",
        "take me home",
        "how far is Costco",
        "can you get there by bike?",
        "Can you take me back to the pick up Julie address from this morning?",
      ].each { |text|
        expect(described_class.go_directive(text)).to be_nil, text
      }
    end
  end

  describe ".picture_directive" do
    def said(body, picture: false)
      message = convo.messages.create!(user: user, direction: :outbound, state: :sent, body: body)
      return message unless picture

      message.files.attach(
        io:           Rails.root.join("lib/familiar_eval_fixtures/yuletide_flyer.jpg").open,
        filename:     "flyer.jpg",
        content_type: "image/jpeg",
      )
      message
    end

    it "points \"this\" at a picture sent with it, or on its own just before it", :aggregate_failures do
      directive = described_class::PICTURE_DIRECTIVE
      expect(described_class.picture_directive(said("Put this on Our agenda", picture: true))).to eq(directive)

      photo = said("", picture: true)
      expect(described_class.picture_directive(said("add that please"), before: photo)).to eq(directive)
    end

    it "leaves a message with no picture, or no pointer, alone", :aggregate_failures do
      expect(described_class.picture_directive(said("Put this on Our agenda"))).to be_nil
      expect(described_class.picture_directive(said("Lovely colors", picture: true))).to be_nil

      captioned = said("the market flyer", picture: true)
      expect(described_class.picture_directive(said("add this"), before: captioned)).to be_nil
    end
  end

  describe ".repeat_directive" do
    it "points a schedule at a call that repeats" do
      [
        "every night at 9 add bins out to the groceries list",
        "added to the Before Bed list every day at 9pm",
        "check on my period every 4 weeks",
        "play the nap sound nightly",
        "every other Sunday",
      ].each { |text|
        expect(described_class.repeat_directive(text)).to eq(described_class::REPEAT_DIRECTIVE),
          text
      }
    end

    it "leaves one-offs, rotations and lookouts alone" do
      [
        "add milk at 9 tonight",
        "rotate the laundry every 75 minutes",
        "every time my phone arrives somewhere",
        "everyday stuff",
      ].each { |text|
        expect(described_class.repeat_directive(text)).to be_nil, text
      }
    end

    it "never nudges a seed, which nobody asked for" do
      seed = "[nothing was said to you - this fired on its own at 9pm, and your reply is the " \
             "notification] Look up the forecast and tell them each day's weather."

      expect(described_class.repeat_directive(seed)).to be_nil
    end
  end

  describe ".asked_done_directive" do
    it "points a question about something already done at what happened" do
      [
        "Did you connect that to the interview?",
        "did you turn the lights off",
        "So have you set the reminder yet?",
      ].each { |text|
        expected = described_class::ASKED_DONE_DIRECTIVE
        expect(described_class.asked_done_directive(text)).to eq(expected), text
      }
    end

    it "leaves requests and other questions alone" do
      [
        "connect that to the interview",
        "can you set a reminder for 8",
        "what did you think of the movie plan",
      ].each { |text|
        expect(described_class.asked_done_directive(text)).to be_nil, text
      }
    end
  end

  # The arm that stops "show me the backyard" being answered from lore. It
  # hangs entirely off a lookahead for a camera noun, so a noun it can't see is
  # the whole arm not firing.
  describe "CAMERA_LOOK_RX on the nouns people actually type" do
    it "sees a camera however the noun is spelled, and stays out of other lookups" do
      seen = [
        "Show me the back yard",
        "can you show me the back yard?",
        "Show me the backyard",
        "show me the drive way",
        "Show me the driveway",
        "show me the front door",
        "pull up the door bell",
        "who was at the doorbell",
        "let me see the porch",
        "show me the printer",
        "can I get a screenshot of the printer?",
        "pull up the print bed",
      ]

      expect(seen).to all(match(described_class::CAMERA_LOOK_RX))
      [
        "show me the shopping list",
        "what's on the calendar",
        "show me how much I spent",
        "show me the print queue",
      ].each { |asked|
        expect(asked).not_to match(described_class::CAMERA_LOOK_RX)
      }
    end

    it "sends a question about how the printer or a print looks to the camera", :aggregate_failures do
      Spell.create!(
        user:             user,
        name:             "Camera Snapshot",
        attunement:       "sigil(camera:String)",
        code:             "// noop",
        enabled:          true,
        familiar_enabled: true,
      )
      looks = ->(text) {
        described_class.new(user_says(text), client: FakeFamiliarClient.new([])).send(:camera_look_unanswered?)
      }

      expect(looks.call("How\u2019s the printer looking?")).to be(true)
      expect(looks.call("how's my print looking")).to be(true)
      expect(looks.call("how does the print bed look?")).to be(true)
      expect(looks.call("how's the print queue looking?")).to be(false)
      expect(looks.call("how's the garage door looking?")).to be(false)
      expect(looks.call("how hot is the printer?")).to be(false)
    end

    # Still a lookup about a camera, not a request to watch for one later.
    it "steps aside for a forward-looking lookout" do
      asked = "let me know the next time somebody comes to the back yard"
      expect(asked).to match(described_class::CAMERA_WATCH_RX)
    end
  end

  describe "a reply to Familiar's own question" do
    def familiar_asked(text, metadata={})
      convo.messages.create!(
        user:      user,
        direction: :inbound,
        state:     :delivered,
        body:      text,
        metadata:  { "kind" => "familiar" }.merge(metadata),
      )
    end

    describe "a standing reminder ringing" do
      def offered(**metadata)
        seed = seed_says("Look up the forecast and tell them each day's weather.", source: "reminder", **metadata)
        described_class.new(seed, client: FakeFamiliarClient.new([])).send(:tools).map { |tool| tool[:name].to_s }
      end

      let(:setting_up) { %w[stash_idea remember schedule_reminder remind_when set_timer add_agenda_item] }

      it "isn't offered anything that saves or sets something up", :aggregate_failures, :request do
        standing = offered(reminder_id: 114, standing: true)

        expect(standing & setting_up).to be_empty
        expect(standing).to include("get_context")
      end

      it "leaves a one-off reminder everything it might have been asked to do", :request do
        expect(offered(reminder_id: 114)).to include(*setting_up)
      end
    end

    it "opens the talents the question was asked over", :request do
      familiar_asked("Where should the interview go on the calendar?", "opened_talents" => ["add_agenda_item"])
      turn = described_class.new(user_says("Tuesday at 11"), client: FakeFamiliarClient.new([]))

      schema = turn.send(:tools).find { |tool| tool[:name].to_s == "add_agenda_item" }

      expect(schema.dig(:parameters, :properties)).to be_present
    end

    it "remembers what was open when a reply asks something" do
      run([
        { tool_calls: [{ name: :add_agenda_item, arguments: {} }] },
        { text: "What time is it at?" },
      ])

      expect(reply.metadata["opened_talents"]).to eq(["add_agenda_item"])
    end

    it "gives the model a round when an answer is acknowledged and nothing is done with it" do
      familiar_asked("What message should the hearth yell?")

      client = run([{ text: "Dishes. Got it." }, { text: "Couldn't reach the hearth." }], text: "Dishes")

      expect(client.calls.length).to eq(2)
      expect(client.calls[1].input.pluck(:content)).to include(described_class::ANSWER_UNHEEDED_NUDGE)
      expect(reply.body).not_to eq("Dishes. Got it.")
    end

    it "lets a short acknowledgment stand when the answer declines" do
      familiar_asked("Want me to set a reminder for that?")

      client = run([{ text: "Okay, leaving it." }], text: "No thanks")

      expect(client.calls.length).to eq(1)
    end

    it "leaves an ordinary exchange alone when Familiar hadn't asked anything" do
      familiar_asked("Dinner's in the oven.")

      client = run([{ text: "Nice." }], text: "Dishes")

      expect(client.calls.length).to eq(1)
    end
  end

  # "Add a chore for Cleaning Vacuum, then mark it done": the second call names
  # what the first one makes.
  describe "a request that makes something and then acts on it" do
    def rows
      Array(reply.metadata["buttons"])
    end

    it "runs each step as it's called, so the next one finds what the last one made", :aggregate_failures do
      client = run([
        {
          tool_calls: [
            { name: :create_chore,   call_id: "c1", arguments: { "name" => "Cleaning Vacuum", "one_off" => "true" } },
            { name: :complete_chore, call_id: "c2", arguments: { "chore" => "Cleaning Vacuum" } },
          ],
        },
        { text: "Added it and marked it done." },
      ])

      outputs = client.calls.last.input.select { |i| i[:type] == :function_call_output }
      statuses = outputs.map { |o| JSON.parse(o[:output])["status"] }
      chore = Chore.find_by(name: "Cleaning Vacuum")

      expect(statuses).to eq(%w[done_dispellable done_dispellable])
      expect(chore.chore_completions.count).to eq(1)
      expect(rows.pluck("status")).to eq(%w[executed executed])
    end

    it "takes back what already ran when the turn then fails" do
      run([
        { tool_calls: [{ name: :create_chore, arguments: { "name" => "Cleaning Vacuum", "one_off" => "true" } }] },
        { error: "boom" },
      ])

      expect(Chore.where(name: "Cleaning Vacuum", archived_at: nil)).to be_empty
    end

    describe "behind a checkbox" do
      before do
        Familiar::Talents.register(
          name:        :spec_make_tea,
          summary:     "spec-only",
          description: "makes a thing once tapped",
          args:        { name: { type: :string, required: true } },
          confirm:     ->(payload, _ctx) { { summary: "Make #{payload[:name]}?", resolved: {} } },
          label:       ->(payload, _ctx) { "Make #{payload[:name]}" },
          execute:     ->(payload, ctx) {
            event = ActionEvent.create!(user: ctx.user, name: payload[:name], timestamp: Time.current)
            { id: event.id }
          },
          receipt:     ->(_result, _ctx) { "Made it" },
        )
        Familiar::Talents.register(
          name:        :spec_note_tea,
          summary:     "spec-only",
          description: "acts on a thing that has to exist",
          args:        { name: { type: :string, required: true } },
          level:       2,
          confirm:     ->(payload, ctx) {
            event = ActionEvent.where(user: ctx.user).find_by(name: payload[:name])
            raise "nothing called #{payload[:name]}" if event.nil?

            { summary: "Note #{payload[:name]}?", resolved: { event_id: event.id } }
          },
          label:       ->(payload, _ctx) { "Note #{payload[:name]}" },
          execute:     ->(payload, _ctx) {
            ActionEvent.find(payload[:event_id]).update!(notes: "noted")
            {}
          },
          receipt:     ->(_result, _ctx) { "Noted it" },
        )
      end

      after {
        %i[spec_make_tea spec_note_tea].each { |name| Familiar::Talents.registry.delete(name) }
      }

      it "lines the next step up behind the tap and runs it on what the tap made", :aggregate_failures do
        client = run([
          {
            tool_calls: [
              { name: :spec_make_tea, call_id: "c1", arguments: { "name" => "Tea" } },
              { name: :spec_note_tea, call_id: "c2", arguments: { "name" => "Tea" } },
            ],
          },
          { text: "Tap to make it, and I'll note it after." },
        ])

        output = client.calls.last.input.find { |i| i[:type] == :function_call_output && i[:call_id] == "c2" }
        expect(JSON.parse(output[:output])["status"]).to eq("queued")
        expect(rows.pluck("status")).to eq(["pending"])
        expect(reply.metadata["then"]).to eq(["Note Tea"])

        action = ConversationAction.find_by(request_id: reply.metadata["action_request_id"])
        Familiar::ProposalExecutor.perform(action.id, [1])

        expect(ActionEvent.find_by(user: user, name: "Tea").notes).to eq("noted")
      end
    end
  end
end

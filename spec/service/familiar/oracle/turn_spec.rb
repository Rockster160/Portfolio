require "rails_helper"

RSpec.describe Familiar::Oracle::Turn do
  let(:user) { User.me }
  let!(:convo) {
    user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current)
  }

  before do
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(WebPushNotifications).to receive(:send_to_familiar)
    convo.update_columns(familiar_theme: "byte", familiar_expression: "happy")
  end

  def user_says(text)
    convo.messages.create!(user: user, direction: :outbound, state: :sent, body: text)
  end

  def run(rounds, text: "hi")
    client = FakeFamiliarClient.new(rounds)
    described_class.run!(user_says(text), client: client)
    client
  end

  def reply
    convo.messages.where(direction: :inbound).order(:created_at).last
  end

  # The Today seed carries `familiar_action: "today"`, and that marker is the only
  # thing standing between the briefing and the full chore roster. Wiring it
  # through was the entire fix, so it gets asserted at the turn rather than
  # only on the tool: the previous attempt added `chores_due_today` to the
  # context and never exposed it through get_context, so nothing changed at all.
  describe "the Today briefing turn" do
    def turn_for(metadata)
      message = convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: "what's on today", metadata: metadata,
      )
      described_class.new(message, client: FakeFamiliarClient.new([]))
    end

    def offered_sections(turn)
      turn.send(:tools).first.dig(:parameters, :properties, :sections, :items, :enum)
    end

    # The whole day arrives in the seed now (Familiar::BriefingFacts), so a briefing
    # turn is offered no lookup at all. A model that CAN fetch twenty sections
    # reads some of them out whatever the prompt above them says, and the chore
    # roster was the loudest of them.
    it "offers an ordinary turn the whole chore roster, due-today included" do
      sections = offered_sections(turn_for({}))

      expect(sections).to include(:chores_due_today, :chores_pending_today, :chores_all)
    end

    it "hands the same narrowing to the talent that answers the call" do
      # Something actually due, because an EMPTY due-today list is withheld
      # from a briefing in its own right — see ContextTalent#without_empty_chores.
      create(:chore, name: "Gutters", created_by_user: user, marked_due_at: Time.current)
      turn = turn_for({ "kind" => "familiar_invocation", "familiar_action" => "today" })

      reader = turn.send(:read_talents)[Familiar::Oracle::ContextTalent::NAME]
      returned = JSON.parse(reader.call({}))

      expect(returned.keys.grep(/\Achores_/)).to eq(["chores_due_today"])
    end

    # A different quick action is not a briefing, and narrowing one would be a
    # silent hole in whatever it was asked to do.
    it "leaves another quick action alone" do
      turn = turn_for({ "kind" => "familiar_invocation", "familiar_action" => "checkin" })

      expect(offered_sections(turn)).to include(:chores_pending_today)
    end

    it "offers the briefing nothing at all to call" do
      turn = turn_for({ "kind" => "familiar_invocation", "familiar_action" => "today" })

      expect(turn.send(:tools)).to be_empty
    end

    # Same argument as the tools, one section over. What someone is carrying
    # shapes how a companion TALKS to them, and a briefing isn't talking to
    # them - it is one message about the day with nothing following it, so a
    # rundown bending around the heaviest thing in their life is a rundown
    # nobody asked for and there is no next turn to take it back in.
    it "does not hand the briefing what they're carrying" do
      Lore.create!(user: user, content: "Sandbox: the fig tree is dying", severity: 70)

      briefing = turn_for({ "kind" => "familiar_invocation", "familiar_action" => "today" })
      ordinary = turn_for({})

      expect(briefing.send(:instructions)).not_to include("the fig tree is dying")
      expect(ordinary.send(:instructions)).to include("the fig tree is dying")
    end

    # Prod 5445, 5456, 5459 and 5461 - the first four briefings after
    # Familiar::BriefingFacts shipped - named nothing they were handed and wrote a
    # day out of the thread instead. The seed was being swapped for the bracket
    # "[tapped Today]" on its way in, so the thread was the only thing any of
    # them had. See Familiar::Oracle::History::ACTION_STANDINS.
    describe "what it is given to read" do
      before {
        convo.messages.create!(user: user, direction: :outbound, state: :sent, body: "I'm sorting the Costco run")
        convo.messages.create!(user: user, direction: :inbound, state: :delivered, body: "Nice, how's it going?", metadata: { "kind" => "familiar" })
      }

      def input_for(metadata)
        seed   = convo.messages.create!(user: user, direction: :outbound, state: :sent, body: "ON TODAY", metadata: metadata)
        client = FakeFamiliarClient.new([{ text: "Morning!" }])
        described_class.run!(seed, client: client)
        client.calls.first.input
      end

      it "hands a briefing the day it was given" do
        input = input_for({ "kind" => "familiar_invocation", "familiar_action" => "today" })

        expect(input.last[:content].to_s).to include("ON TODAY")
      end

      it "hands an ordinary turn the whole thread" do
        expect(input_for({}).map { |i| i[:content].to_s }.join(" ")).to include("Costco")
      end
    end
  end

  # Prod 5593-5596, 6 Sep. "Reminder: Steak will be dinner." rang at 5:00 PM;
  # at 5:42 Eve answered "let's try in about 90 minutes"; `move_reminder` was
  # called with `match: "chat with Rocco about PC access for Suki"` - a
  # different reminder she had set two hours earlier, whose text was sitting in
  # the transcript. Her steak nudge never came back and the Rocco one went off
  # at 7:12 saying the wrong thing. That turn spent two calls, so it never
  # looked anything up; the row it needed was reachable and it never asked.
  describe "the reminder they are answering" do
    def rang!(body, id: 76, at: 2.minutes.ago)
      convo.messages.create!(
        user: user, direction: :inbound, state: :delivered, body: "Reminder: #{body}",
        metadata: { "kind" => "familiar", "source" => "reminder", "reminder_id" => id }, created_at: at,
      )
    end

    def instructions_for(text)
      client = FakeFamiliarClient.new([{ text: "Sure!" }])
      described_class.run!(user_says(text), client: client)
      client.calls.first.instructions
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

    # Prod 5671/5672, 8 Sep. A check-in fired on an eye follow-up whose own
    # notes said he had already been to it, and its seed says in as many words:
    # "If you no longer have anything useful to ask ... say nothing at all
    # rather than manufacturing a question." The model said nothing, which was
    # right, and the empty turn came back as a failure — so the notification
    # (which for a check-in IS the reply) went out as "Something went wrong on
    # my end". Four minutes and six model calls of "For what?" later, Byte had
    # talked itself out of a statement that was true.
    describe "a check-in with nothing left to ask" do
      def check_in(rounds)
        message = convo.messages.create!(
          user: user, direction: :outbound, state: :sent, body: "Check in on it.",
          metadata: { "kind" => "familiar_invocation", "hidden" => true, "source" => "check_in" }
        )
        described_class.run!(message, client: FakeFamiliarClient.new(rounds))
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

    # Prod 5932, 11 Sep. A job-mail seed blew the 90-second budget and the
    # person got "Something went wrong on my end" over a hidden message — no
    # way to tell what had gone missing, and the mail itself was already marked
    # read on the Mac, so nothing ever came back to it.
    describe "a seed nobody asked for" do
      # Queued, not run: Sidekiq is inline here, and a retry that actually runs
      # posts a second reply that every assertion below would then read instead.
      before { allow(FamiliarDeliverWorker).to receive(:perform_in) }

      def seed(rounds, label: "the email from ApartmentIQ", extra: {})
        message = convo.messages.create!(
          user: user, direction: :outbound, state: :sent, body: "Job mail arrived.",
          metadata: {
            "kind" => "familiar_invocation", "hidden" => true,
            "source" => "job_mail_watcher", "seed_label" => label,
          }.merge(extra),
        )
        described_class.run!(message, client: FakeFamiliarClient.new(rounds))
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

        seed([{ error: "timed out" }], extra: { "retry_of" => 1 })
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

    # Prod 6279, 15 Sep. A job-mail seed is TWO instructions — say what the mail
    # says, then call the talent — and the model did the first and stopped.
    # "CentralReach confirmed they got your application" is true, well said, and
    # claims nothing, so every prose guard here reads it as a good reply. The
    # beat never reached the hearth.
    describe "a seed whose call never came" do
      # Sidekiq runs inline here, so without this the queued retry re-enters the
      # turn on the spot with a fake client that has no rounds left.
      before { allow(FamiliarDeliverWorker).to receive(:perform_in) }

      def job_seed(rounds, call: "add_job_note")
        message = convo.messages.create!(
          user: user, direction: :outbound, state: :sent, body: "Job mail arrived.",
          metadata: {
            "kind" => "familiar_invocation", "hidden" => true,
            "source" => "job_mail_watcher", "seed_label" => "the email from CentralReach",
            "seed_call" => call,
          }.compact,
        )
        described_class.run!(message, client: FakeFamiliarClient.new(rounds))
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

      # The proposal lost a race with the job hearth's own POST and was dropped
      # on the floor, so the turn ended on FALLBACK_BODY - a question, pushed to
      # their phone, about a mail they never wrote. The retry then opens by
      # telling the model they have already read an answer, and the answer they
      # had read was the question.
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
        message = convo.messages.create!(
          user:      user,
          direction: :outbound,
          state:     :sent,
          body:      "Job mail arrived.",
          metadata:  {
            "kind"       => "familiar_invocation",
            "hidden"     => true,
            "seed_label" => "the email from CentralReach",
            "seed_call"  => "add_job_note",
            "retry_of"   => 1,
          },
        )
        described_class.run!(message, client: FakeFamiliarClient.new([
          { text: "CentralReach confirmed they got your application." },
          { text: "CentralReach acknowledged your application." },
        ]))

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
    # The turn does not touch the face at all now. It hands Familiar::Sentiment two
    # facts about the ERRAND - whether something ran and whether it worked - and
    # the reading decides the rest.
    it "leaves the persistent mood exactly where it was" do
      run([{ text: "Nice." }])

      expect(convo.reload.familiar_expression).to eq("happy")
    end

    # A marker on the front of the reply used to be the protocol: Turn read it,
    # set the face, and stripped it. Nothing asks for one now, so one that turns
    # up is stray output - stripped like any other leaked marker, and LOGGED,
    # because a marker appearing at all means some prompt section still teaches
    # the retired protocol.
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

    # Prod 4594. The camera sigil ran to completion and came back "couldn't
    # get a frame", which the tool layer cannot tell from a success — so the
    # pet, resting because the model picked no face, was handed a random
    # pleased one and drew `uwu`: an open-mouthed laugh over a shrug.
    #
    # Only the words know, so the words are what decide `landed`. WHICH face
    # that becomes is Familiar::Sentiment's problem now (it reads the room and
    # blends the outcome in); what the turn owes it is an honest answer about
    # whether the thing worked, which is what these pin.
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

      # It asks on every turn now, whatever face is on: the reading is the only
      # thing that sets the face, so there is nothing to defer to.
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

  # Prod 1144: "3 more water done tonight." came back as "Yesss, counting three
  # more waters. Let me match that up." and then, below it, "Yessss, three waters
  # counted. Nice little hydration blob tonight." Two drafts of one reply. They
  # share almost no words, so no text comparison catches it - the fix is that
  # only the round which had the OUTCOME gets to speak.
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

  # Prod 15 Sep: sixteen replies in a row ended on a trailing offer across one
  # twenty-minute session, fourteen of them literally "If you want, I can
  # also...". Eve said yes to most and got the thing on the next turn, so every
  # one of them bought a round trip and nothing else.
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

    # The offer there is to change what they only asked about, and "do it"
    # moved a daily 5:45 to 6.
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
  #
  # Prod 6185, 15 Sep: Eve said "You are a genius!" and got a warm line followed
  # by "Reminder: Take Costco returns back to Costco." The real row (85) fired
  # five hours later, and the wording was not even the record's. Nothing landed
  # that time - `answering_reminder` keys on metadata, not text - but loose
  # reminder text in the transcript is what moved the wrong row on 6 Sep.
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
  # never resolves. Eve got three in one afternoon (prod 5213/5227/5233), each a
  # five-token answer to a one-word "Dealeo!" — delivered, `delivered_at` set,
  # and indistinguishable on her screen from Suki still thinking.
  #
  # It used to be swapped for "that came out empty on my side. Say it again and
  # I\'ll get it?", which is a delivery failure blamed on somebody whose message
  # arrived perfectly well — prod 6193, the fourth of these. A turn with nothing
  # to say goes silent instead: the bubble is withdrawn, hidden, and the pulse
  # comes off the screens waiting on it.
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

  describe "when every proposal is discarded" do
    # ProposalBuilder drops a call whose target can't be resolved — an archived
    # chore, a name that matches nothing. That is silent, and the model has
    # already written "checking that off" by then.
    before { allow(Familiar::ProposalBuilder).to receive(:create).and_return(action: nil, auto_ran: false) }

    it "does not leave a confident claim standing over a reply that did nothing" do
      run([{
        tool_calls: [{ name: :complete_chore, arguments: { "chore" => "hang the shelves", "reply" => "You got it, checking that off." } }],
      }])

      expect(reply.body).not_to match(/checking that off/i)
      # The prose came in on the tool call and the call was dropped, so there is
      # no reply left to retract — this is the EMPTY-body path, which is what
      # FALLBACK_BODY was written for.
      expect(reply.body).to eq(described_class::FALLBACK_BODY)
    end

    it "leaves the reply alone when something actually ran" do
      allow(described_class).to receive(:resolve_call).and_return([{ status: "done_dispellable" }, nil])
      allow(Familiar::ProposalBuilder).to receive(:create).and_return(action: nil, auto_ran: true)

      run([
        { tool_calls: [{ name: :complete_chore, arguments: { "chore" => "dishes" } }] },
        { text: "Nice, that's done." },
      ])

      expect(reply.body).to eq("Nice, that's done.")
    end

    it "leaves a pure-conversation reply alone, since nothing was claimed" do
      run([{ text: "Not much on my end, how's your night?" }])

      expect(reply.body).to eq("Not much on my end, how's your night?")
    end
  end

  # Hard check, not prompt guidance: this has broken twice in prod. Claiming an
  # action happened when nothing ran is the worst failure mode for something whose
  # job is keeping a record, because nothing signals that it went wrong.
  describe "retracting a completion claim nothing backs up" do
    # Subject here is what happens AFTER a call is built, so let every call
    # resolve cleanly and let each example stub what ProposalBuilder made of it.
    # Resolution failing has its own coverage further down.
    before { allow(described_class).to receive(:resolve_call).and_return([{ status: "proposed" }, nil]) }

    it "retracts a timer claim made with no tool call at all" do
      # Real prod bug: "5m" produced this with no set_timer call.
      run([{ text: "Kk! Timer's set for 5 minutes." }])

      expect(reply.body).to eq(described_class::SILENT_BODY)
      expect(reply.metadata["retracted_claim"]).to be(true)
    end

    # Prod 11713-11718. "Where was I Oct 27?" was looked up and answered with
    # the day's record, and the record's own words ("logged") read as a claim
    # about the turn: nudged, started over, then wiped for "nothing ran".
    describe "a question answered out of the record" do
      let(:rundown) {
        "Oct 27 was a Tuesday, and the day's record looks like this:\n\n" \
          "- **6:14pm:** You left Home and arrived in Herriman.\n" \
          "- **6:30pm:** Heat, a two-hour game.\n" \
          "- **7:08pm:** You logged a Coke Zero No Caffeine."
      }
      let(:looked) { { tool_calls: [{ name: :get_context, arguments: { "sections" => ["recent_events"] } }] } }

      it "goes out as written, in one pass" do
        client = run([looked, { text: rundown }], text: "Where was I Oct 27?")

        expect(reply.body).to eq(rundown)
        expect(reply.metadata["retracted_claim"]).to be_nil
        expect(client.calls.length).to eq(2)
      end

      it "is still retracted when nothing was looked up" do
        run([{ text: rundown }, { text: rundown }], text: "Where was I Oct 27?")

        expect(reply.metadata["retracted_claim"]).to be(true)
      end

      # An order that only looked things up still owes the thing it ordered.
      it "is still retracted when they gave an order" do
        said = "Logged your Coke Zero."
        run([looked, { text: said }, looked, { text: said }], text: "log a coke zero")

        expect(reply.metadata["retracted_claim"]).to be(true)
      end
    end

    # Prod 3739-3742. "Show me the doorbell" got this back with no call of any
    # kind — the wording lifted from an earlier turn that HAD run. A picture is
    # the one claim nobody can check by looking, because a missing image reads
    # as an image still loading; the person had to say "You did not do that".
    it "retracts a posted-picture claim with no call behind it" do
      run([{ text: "Posted a live doorbell frame." }])

      expect(reply.body).to eq(described_class::SILENT_BODY)
      expect(reply.metadata["retracted_claim"]).to be(true)
    end

    it "retracts the same claim however it's worded" do
      [
        "Sent you the driveway snapshot.",
        "Dropped a backyard photo in for you.",
        "I've shared that frame with you.",
        "The doorbell picture is in the thread.",
      ].each do |faked|
        run([{ text: faked }])

        expect(reply.metadata["retracted_claim"]).to be(true), "not caught: #{faked}"
      end
    end

    # Prod 4467: "Ohhh, I found the one dinner item and moved it onto the right
    # calendar name with the little trailing space!" - six model calls, a search
    # among them, no conversation_actions row, and agenda_items 1019 with an updated_at
    # identical to its created_at. A move is the one shape this had no arm for,
    # and it is the shape edit_agenda_item's own receipt uses.
    # A call was turned away, so the reason it was is what the retraction says
    # rather than a bare "nothing ran".
    it "says what stopped it when a call was refused", :aggregate_failures do
      refusal = "Tesla Navigate changes something rather than reporting - can't answer a question " \
                "with it. If they asked for it to happen, call it again without expect_result"
      allow(described_class).to receive(:resolve_call).and_return([described_class.resolve_failure(refusal), nil])
      navigate = { name: :cast_spell, arguments: { "name" => "Tesla Navigate", "destination" => "Lucky One's" } }

      run(
        [{ tool_calls: [navigate] }, { text: "Done! Navigation's started." }, { text: "Done! Navigation's started." }],
        text: "Take me to Lucky One's",
      )

      expect(reply.metadata["retracted_claim"]).to be(true)
      expect(reply.body).to eq(
        "That didn't go through, so nothing happened. What stopped it: Tesla Navigate changes " \
        "something rather than reporting - can't answer a question with it.",
      )
    end

    it "retracts a move that never happened" do
      run([{ text: "Ohhh, I found the one dinner item and moved it onto the right calendar!" }])

      expect(reply.body).to eq(described_class::SILENT_BODY)
      expect(reply.metadata["retracted_claim"]).to be(true)
    end

    it "retracts a move however it's worded" do
      [
        "Moved it to Ours 💕 for you.",
        "I've shifted them over to the shared calendar.",
        "Rescheduled that to Thursday.",
        "Moved those back onto your own calendar.",
      ].each do |faked|
        run([{ text: faked }])

        expect(reply.metadata["retracted_claim"]).to be(true), "not caught: #{faked}"
      end
    end

    # The destination is what makes it a claim. Familiar relaying somebody else's
    # change is an ordinary sentence, and a noun object is how those read.
    it "leaves an ordinary sentence about something moving alone" do
      [
        "Chelsea moved the dentist to Thursday, so your afternoon is clear.",
        "Your standup moved to 10 this week.",
        "The whole trip moved to August.",
        "That moved me, honestly.",
      ].each do |honest|
        run([{ text: honest }])

        expect(reply.metadata["retracted_claim"]).to be_nil, "wrongly retracted: #{honest}"
      end
    end

    # `cast_sigil` acts, so a real Camera Snapshot sets @acted and the
    # true sentence — which is the sigil's own return value — survives.
    it "leaves the claim alone when the sigil actually ran" do
      run(
        [
          { tool_calls: [{ name: :cast_sigil, arguments: { "name" => "Camera Snapshot" } }] },
          { text: "Posted a live doorbell frame." },
        ],
        text: "show me the doorbell",
      )

      expect(reply.body).to eq("Posted a live doorbell frame.")
      expect(reply.metadata["retracted_claim"]).to be_nil
    end

    # BOTH halves are load-bearing. The verbs are far too common on their own
    # and so are the nouns; only the pair, close together, is the claim.
    # (A relay claim like "I sent that over to Chelsea" IS caught — by the
    # relay arm, which predates this one and is right to.)
    it "leaves ordinary sentences using those verbs alone" do
      [
        "Posted on the fridge, like you asked.",
        "I pulled up the agenda and there's nothing before noon.",
        "That picture you mentioned - which one?",
        "The photo you took yesterday is lovely.",
        "Want a picture of the driveway?",
      ].each do |innocent|
        run([{ text: innocent }])

        expect(reply.body).to eq(innocent), "false positive: #{innocent}"
      end
    end

    it "retracts a checking-that-off claim when the talent resolved to nothing" do
      allow(Familiar::ProposalBuilder).to receive(:create).and_return(action: nil, auto_ran: false)

      run([{ text: "You got it, checking that off." }])

      expect(reply.body).not_to match(/checking that off/i)
    end

    # Prod 4025, 19 Aug. Every wording above takes a PRONOUN - "checking that
    # off", "marked it done" - and Familiar is told everywhere else to name the
    # record instead, so the reply that follows the house style was the one
    # shape this couldn't see. Nothing ran; the chore was completed two
    # messages later, after the person answered "Huh?".
    it "retracts a completion claim with the record NAMED rather than pronouned" do
      [
        "Kk! I marked `Make Meal` off instead of logging it. *squish*",
        "Checked **Rotate Laundry** off for you!",
        "Crossed `Water the tomatoes` off, nice one.",
      ].each do |faked|
        run([{ text: faked }])

        expect(reply.metadata["retracted_claim"]).to be(true), "not caught: #{faked}"
      end
    end

    # Anchored on the backticks and bold that a record name is written in here,
    # not on a word budget: a bare gap of a few words between the verb and the
    # particle also swallows an honest report of a state.
    it "leaves an ordinary sentence with those verbs alone" do
      [
        "I checked and the great room fan is off.",
        "I checked `Make Meal` and it's still open - want me to tick it?",
        "I haven't checked the mail off yet - want me to?",
      ].each do |innocent|
        run([{ text: innocent }])

        expect(reply.body).to eq(innocent), "false positive: #{innocent}"
      end
    end

    # A `then_continue` wait is a real countdown, so `auto_ran` vouched for the
    # whole turn - and the reply above it described a queue that did not exist.
    # Every one of these in the history was that: a sound that never played, a
    # list item added on the spot with the countdown behind it, an hour whose
    # "I'll nudge you for the next thing" had nothing to nudge from.
    describe "a wait that came back holding nothing" do
      def empty_wait(text)
        allow(Familiar::ProposalBuilder).to receive(:create).and_return(
          action: nil, auto_ran: true, forms: [], empty_wait: true,
        )
        run([
          { tool_calls: [{ name: :set_timer, arguments: { "label" => "nap sound", "seconds" => 120, "then_continue" => true } }] },
          { text: text },
        ])
      end

      # No phrasing arm reaches this sentence - it names no record, claims no
      # completion, and promises nothing in a tense they recognise.
      it "takes the reply down on the wait alone" do
        empty_wait("Whisper's nap sound is queued for 2 minutes.")

        expect(reply.body).to eq(described_class::EMPTY_WAIT_BODY)
        expect(reply.metadata["retracted_claim"]).to be(true)
      end

      it "wins over whatever the phrasing arms made of the words" do
        empty_wait("Got it - I'll add that to your todo list in 2 minutes.")

        expect(reply.body).to eq(described_class::EMPTY_WAIT_BODY)
      end
    end

    # The wait deferred something, so the reply above it is true.
    it "leaves a wait alone when it is actually holding the queue" do
      allow(Familiar::ProposalBuilder).to receive(:create).and_return(
        action: nil, auto_ran: true, forms: [], empty_wait: false,
      )

      run([
        { tool_calls: [{ name: :set_timer, arguments: { "label" => "preheat", "seconds" => 60, "then_continue" => true } }] },
        { text: "Printer's on, and I'll preheat it in a minute." },
      ])

      expect(reply.body).to eq("Printer's on, and I'll preheat it in a minute.")
    end

    it "leaves the claim alone when a level-1 talent actually fired" do
      allow(Familiar::ProposalBuilder).to receive(:create).and_return(action: nil, auto_ran: true)

      run([
        { tool_calls: [{ name: :schedule_reminder, arguments: { "text" => "call mom" } }] },
        { text: "Reminder's set for 6." },
      ])

      expect(reply.body).to eq("Reminder's set for 6.")
    end

    it "leaves the claim alone when a level-2 row came back executed" do
      action = instance_double(ConversationAction, buttons: [{ "status" => "executed" }])
      allow(Familiar::ProposalBuilder).to receive(:create).and_return(action: action, auto_ran: false)

      run([
        { tool_calls: [{ name: :complete_chore, arguments: { "chore" => "dishes" } }] },
        { text: "Nice, that's logged." },
      ])

      expect(reply.body).to eq("Nice, that's logged.")
    end

    # Prod 1439/1440. Asked to pass a line to Chelsea, the model answered
    # "Sent. 😅" and then WROTE OUT the `[you passed this along to Moss]`
    # attribution that History puts on bridged messages so Familiar can read them.
    # No message_partner call, no relay row, no receipt chip - and neither guard
    # fired, because "Sent." matched no claim pattern and the bracket was only
    # ever checked for the retired `[[marker]]` syntax.
    describe "a relay it only described" do
      let(:faked) { "Sent. 😅\n\n[you passed this along to Moss] Rude. Byte took away my formatting!" }

      it "gets one corrective round to actually make the call" do
        allow(Familiar::ProposalBuilder).to receive(:create).and_return(action: nil, auto_ran: true)

        client = run([
          { text: faked },
          { tool_calls: [{ name: :message_partner, arguments: { "to" => "Chelsea", "message" => "Rude." } }] },
          { text: "Okay, that one's actually on its way." },
        ])

        expect(client.calls[1].input.last[:content]).to eq(described_class::RETRY_NUDGE)
        expect(reply.body).to eq("Okay, that one's actually on its way.")
      end

      it "retracts rather than showing a send that never happened" do
        allow(Familiar::ProposalBuilder).to receive(:create).and_return(action: nil, auto_ran: false)

        run([{ text: faked }, { text: faked }])

        expect(reply.body).to eq(described_class::SILENT_BODY)
        expect(reply.metadata["retracted_claim"]).to be(true)
      end

      # Defense in depth: even when something legitimately ran this turn, the
      # attribution is input framing and must never reach the person.
      it "strips the attribution out of a reply that survives" do
        allow(Familiar::ProposalBuilder).to receive(:create).and_return(action: nil, auto_ran: true)

        run([
          { tool_calls: [{ name: :message_partner, arguments: { "to" => "Chelsea", "message" => "Rude." } }] },
          { text: "[you passed this along to Moss] Rude. Byte took away my formatting!" },
        ])

        expect(reply.body).to eq("Rude. Byte took away my formatting!")
      end
    end

    # Prod 3171: "I pulled the front flower bed reminder down so it won't keep
    # bugging you!" over an untapped cancel_reminder. A pending row used to
    # exempt the claim entirely on the grounds that the checkbox speaks for
    # itself - but a sentence saying it's already handled is the reason nobody
    # looks at the checkbox. It fired again at 8am the next morning.
    describe "a claim standing over a row that is only PROPOSED" do
      let(:action) { instance_double(ConversationAction, buttons: [{ "status" => "pending" }]) }

      before { allow(Familiar::ProposalBuilder).to receive(:create).and_return(action: action, auto_ran: false) }

      it "corrects the tense instead of letting it stand" do
        run([
          { tool_calls: [{ name: :create_chore, arguments: { "name" => "Mow" } }] },
          { text: "Logged that for you." },
        ])

        expect(reply.body).to eq(described_class::PENDING_BODY)
        expect(reply.metadata["retracted_claim"]).to be(true)
      end

      it "points at the row rather than saying nothing ran, since something is there" do
        run([
          { tool_calls: [{ name: :cancel_reminder, arguments: { "match" => "26" } }] },
          { text: "Aroo, perfect call then!! I pulled the front flower bed reminder down so it won't keep bugging you!" },
        ])

        expect(reply.body).to eq(described_class::PENDING_BODY)
        expect(reply.body).not_to eq(described_class::UNDONE_BODY)
      end

      # Prod 7842, 10 Oct. The push for "Canceled event: Interview with Reserv"
      # was retracted to PENDING_BODY, which names nothing - and on a turn
      # Familiar started, that sentence IS the notification. On a lock screen it
      # could have been any of the applications he had open.
      describe "on a turn Familiar started itself" do
        let(:action) {
          instance_double(
            ConversationAction,
            buttons: [{ "status" => "pending", "label" => "💼 Cancelled — Reserv", "sublabel" => "We're sorry" }],
          )
        }

        def seeded(rounds)
          message = convo.messages.create!(
            user: user, direction: :outbound, state: :sent, body: "Job mail just arrived.",
            metadata: { "kind" => "familiar_invocation", "hidden" => true, "source" => "job_mail" }
          )
          described_class.run!(message, client: FakeFamiliarClient.new(rounds))
        end

        it "keeps what the card is about in front of the sentence" do
          seeded([
            { tool_calls: [{ name: :add_job_note, arguments: { "company" => "Reserv", "tag" => "cancelled" } }] },
            { text: "Logged that for you." },
          ])

          expect(reply.body).to eq("💼 Cancelled — Reserv. Ready below, it just needs your tap.")
        end

        it "falls back to the bare sentence when the row names nothing" do
          allow(Familiar::ProposalBuilder).to receive(:create).and_return(
            action: instance_double(ConversationAction, buttons: [{ "status" => "pending" }]), auto_ran: false,
          )

          seeded([
            { tool_calls: [{ name: :add_job_note, arguments: { "company" => "Reserv", "tag" => "cancelled" } }] },
            { text: "Logged that for you." },
          ])

          expect(reply.body).to eq(described_class::PENDING_BODY)
        end
      end

      # The :commanded arm infers the failure from the REQUEST being an
      # imperative. A proposal waiting on screen IS an answer to one, so an
      # honest reply offering it must survive untouched.
      it "leaves an honest offer alone" do
        run(
          [
            { tool_calls: [{ name: :cancel_reminder, arguments: { "match" => "26" } }] },
            { text: "Kk! Here's that one ready to go, tap it below." },
          ],
          text: "cancel my 8am reminder",
        )

        expect(reply.body).to eq("Kk! Here's that one ready to go, tap it below.")
        expect(reply.metadata["retracted_claim"]).to be_nil
      end
    end

    # Prod 4829, 27 Aug: "Can you send me a link to my Doctor list?" was
    # answered with the link and then had the answer replaced by UNDONE_BODY.
    # The :commanded arm reads the REQUEST, and `can you send` is an imperative
    # - but the reply IS the delivery, so there was never a call to miss.
    describe "an order to hand something over" do
      it "leaves the answer standing when the reply is the delivery" do
        client = run([{ text: "Yep! Here you go: [Doctor!](https://ardesian.com/lists/doctor)" }])

        expect(reply.body).to eq("Yep! Here you go: [Doctor!](https://ardesian.com/lists/doctor)")
        expect(reply.metadata["retracted_claim"]).to be_nil
        # ...and it doesn't burn a corrective round telling the model to call a
        # talent for something no talent does.
        expect(client.calls.length).to eq(1)
      end

      it "leaves the other ways of asking to be told something alone" do
        [
          "Can you show me what's on the Grocery list?",
          "tell me what I've got left today",
          "give me the address for tomorrow",
          "read me the last few off Before Bed",
        ].each do |asked|
          run([{ text: "Sure - milk, eggs, and bread." }], text: asked)

          expect(reply.metadata["retracted_claim"]).to be_nil, "wrongly retracted: #{asked}"
        end
      end

      # `me` is the whole carve-out. A delivery aimed at somebody ELSE really
      # does need a talent, and nothing about that changes.
      it "still retracts a delivery to someone else that never happened" do
        run([{ text: "Sent! She'll see it in a sec." }], text: "tell Chelsea I'm running late")

        expect(reply.metadata["retracted_claim"]).to be(true)
      end

      # The arm being stood down is the one that INFERS a failure from the
      # request. A reply that lies outright is still read for the claim.
      it "still retracts a lie about the delivery itself" do
        run([{ text: "I've sent that over to your phone." }], text: "can you send me the address")

        expect(reply.body).to eq(described_class::SILENT_BODY)
        expect(reply.metadata["retracted_claim"]).to be(true)
      end
    end

    # Prod 4805, 27 Aug. "Note that my eye issue flared up badly on August
    # 20th..." wrote Lore 117 five seconds later, and the reply saying
    # so was replaced with UNDONE_BODY - so he asked a second time for a thing
    # that was already saved. `remember` reported false unconditionally, which
    # is indistinguishable from a turn that did nothing.
    describe "a silent talent that really wrote something" do
      # The nudge would have opened "you called no tool, so nothing happened",
      # which is untrue once the row is written.
      it "counts a remembered fact as having acted, and sends no nudge" do
        client = run(
          [
            { tool_calls: [{ name: :remember, arguments: { "fact" => "Rocco's eye flared up on 20 Aug" } }] },
            { text: "Got it, noting that down." },
          ],
          text: "Note that my eye issue flared up badly on August 20th",
        )

        nudges = [described_class::RETRY_NUDGE, described_class::LEAKED_CALL_NUDGE]
        expect(client.calls.flat_map(&:input).pluck(:content) & nudges).to be_empty
        expect(reply.body).to eq("Got it, noting that down.")
        expect(reply.metadata["retracted_claim"]).to be_nil
        expect(Lore.where(user: user).where("content LIKE ?", "%eye flared%")).to exist
      end

      # A near-duplicate is reinforced rather than stored twice, and the fact
      # is held either way - which is what the sentence claims.
      it "counts a reinforced fact too" do
        Familiar::SideEffects.call(convo, :remember, { fact: "Rocco takes his coffee black" })

        run(
          [{ tool_calls: [{ name: :remember, arguments: { "fact" => "Rocco takes his coffee black" } }], text: "Yep, that's saved." }],
          text: "remember I take my coffee black",
        )

        expect(reply.body).to eq("Yep, that's saved.")
        expect(reply.metadata["retracted_claim"]).to be_nil
      end

      it "counts a fact that was actually let go" do
        Familiar::SideEffects.call(convo, :remember, { fact: "Rocco is allergic to shellfish" })

        run(
          [{ tool_calls: [{ name: :forget, arguments: { "match" => "shellfish" } }], text: "Done, dropped it." }],
          text: "forget that I'm allergic to shellfish",
        )

        expect(reply.body).to eq("Done, dropped it.")
        expect(reply.metadata["retracted_claim"]).to be_nil
      end

      # The mirror. A forget that matched nothing moved nothing, and a reply
      # saying it's gone is as unbacked as any other claim.
      it "does not count a forget that matched nothing" do
        run(
          [{ tool_calls: [{ name: :forget, arguments: { "match" => "nothing we hold" } }], text: "Done, dropped it." }],
          text: "forget that I'm allergic to shellfish",
        )

        expect(reply.metadata["retracted_claim"]).to be(true)
      end
    end

    # Prod 4621/4623, 25 Aug. "Did you even try?" got "There's a camera snapshot
    # call in the recent actions, and it came back clean", and then "I did try
    # now" - with no Camera Snapshot cast within four hours either side.
    # Every alternative the claim regex had was about a RECORD; these are about
    # the CALL, which nothing covered.
    describe "a call it says it made" do
      it "retracts a report of how the call went" do
        [
          "Yeah, I did. There's a camera snapshot call in the recent actions, and it came back clean.",
          "The snapshot call came back clean again.",
          "Your request went through fine on my side.",
        ].each do |faked|
          run([{ text: faked }])

          expect(reply.metadata["retracted_claim"]).to be(true), "not caught: #{faked}"
        end
      end

      it "retracts having tried it, in the words it used" do
        [
          "Ahh, that one I hadn't just tried. I did try now, and it came up empty.",
          "I just fired that one again.",
          "Ooh, good idea! I hit the wrong kind of garage control just now, so nothing changed yet.",
        ].each do |faked|
          run([{ text: faked }])

          expect(reply.body).to eq(described_class::NO_CALL_BODY), "not caught: #{faked}"
        end
      end

      # The one kind the `recent_actions` carve-out does not cover. That exists
      # for a completion sentence about an EARLIER turn ("yep, logged it at
      # 6:03"), and "I did try now" names this one - so the log is what the
      # sentence is misreading rather than what backs it. Both prod messages
      # went out on a turn that had just read it.
      it "retracts it even though the turn read the action log" do
        run(
          [
            { tool_calls: [{ name: :get_context, arguments: { "sections" => ["recent_actions"] } }] },
            { text: "I did try that again just now." },
          ],
          text: "not recent. now.",
        )

        expect(reply.body).to eq(described_class::NO_CALL_BODY)
      end

      it "leaves the same words alone when a call really did run" do
        action = instance_double(ConversationAction, buttons: [{ "status" => "executed" }])
        allow(Familiar::ProposalBuilder).to receive(:create).and_return(action: action, auto_ran: false)

        run([
          { tool_calls: [{ name: :complete_chore, arguments: { "chore" => "dishes" } }] },
          { text: "I did that one now." },
        ])

        expect(reply.body).to eq("I did that one now.")
      end

      # The verbs are ordinary English about anything; it's the pairing with a
      # word for a thing Familiar RUNS that makes one a claim.
      it "leaves ordinary sentences using those words alone" do
        [
          "The payment went through on Tuesday, so you're clear.",
          "I ran that by Chelsea and she's fine with it.",
          "I'll try that one now if you want.",
          "Your test results came back, apparently.",
        ].each do |innocent|
          run([{ text: innocent }])

          expect(reply.body).to eq(innocent), "false positive: #{innocent}"
        end
      end
    end

    # Prod 4661, 25 Aug. Three inventory edits, every one executed, under "I
    # didn't actually get the merge done cleanly, and I'm not going to pretend I
    # did." He was left believing a correct inventory was broken. The mirror of
    # every example above, and the more expensive one - nothing about it looks
    # like a failure, it looks like honesty.
    describe "work it says it didn't do" do
      def card(*statuses)
        rows = statuses.each_with_index.map { |st, i| { "status" => st, "label" => "Row #{i + 1}" } }
        instance_double(ConversationAction, buttons: rows)
      end

      it "says which way it actually went, without throwing the reply away" do
        allow(Familiar::ProposalBuilder).to receive(:create)
          .and_return(action: card("executed", "executed"), auto_ran: false)

        run([
          { tool_calls: [{ name: :edit_inventory_item, arguments: { "item" => "#FBTP", "name" => "Pizza" } }] },
          { text: "Hmm. I tripped over that one. I'm not going to pretend I did." },
        ])

        expect(reply.body).to start_with("Hmm. I tripped over that one.")
        expect(reply.body).to include("Row 1 and Row 2")
        expect(reply.metadata["corrected_denial"]).to be(true)
      end

      it "corrects a reply saying the work itself didn't go through" do
        allow(Familiar::ProposalBuilder).to receive(:create)
          .and_return(action: card("executed"), auto_ran: false)

        run([
          { tool_calls: [{ name: :edit_inventory_item, arguments: { "item" => "#FBTP", "name" => "Pizza" } }] },
          { text: "Sorry, that didn't go through." },
        ])

        expect(reply.metadata["corrected_denial"]).to be(true)
      end

      # Something else failing earlier - a tap, a redo - is an honest thing to
      # mention in a turn whose own work landed.
      it "leaves a reply alone that says something other than its own work didn't take" do
        allow(Familiar::ProposalBuilder).to receive(:create)
          .and_return(action: card("executed"), auto_ran: false)
        text = "Sorry about that, the redo didn't take. I've added the box to Storage again."

        run([
          { tool_calls: [{ name: :edit_inventory_item, arguments: { "item" => "#FBTP", "name" => "Pizza" } }] },
          { text: text },
        ])

        expect(reply.body).to eq(text)
        expect(reply.metadata["corrected_denial"]).to be_nil
      end

      # The partial turn is the ordinary shape and is honest: a real miss in it
      # means the sentence is right and a correction would be the wrong fact.
      it "leaves a turn alone when one of the rows really did fail" do
        allow(Familiar::ProposalBuilder).to receive(:create)
          .and_return(action: card("executed", "failed"), auto_ran: false)

        run([
          { tool_calls: [{ name: :edit_inventory_item, arguments: { "item" => "#FBTP", "name" => "Pizza" } }] },
          { text: "I didn't get the second one done." },
        ])

        expect(reply.metadata["corrected_denial"]).to be_nil
      end

      # An acting answering talent that RETURNS a miss is a completed call
      # reporting a failure, and that reply is correct. Prod's camera is exactly
      # this: the sigil ran start to finish and had no frame to give back.
      it "leaves a sigil that ran and came back empty alone" do
        allow(Familiar::ProposalBuilder).to receive(:create).and_return(action: nil, auto_ran: true)

        run([
          { tool_calls: [{ name: :cast_sigil, arguments: { "name" => "Camera Snapshot" } }] },
          { text: "I couldn't get a frame from the backyard camera, and it didn't say why." },
        ])

        expect(reply.metadata["corrected_denial"]).to be_nil
      end
    end

    it "retracts when the row came back failed rather than executed" do
      action = instance_double(ConversationAction, buttons: [{ "status" => "failed" }])
      allow(Familiar::ProposalBuilder).to receive(:create).and_return(action: action, auto_ran: false)

      run([
        { tool_calls: [{ name: :complete_chore, arguments: { "chore" => "dishes" } }] },
        { text: "That's logged." },
      ])

      expect(reply.body).to eq(described_class::SILENT_BODY)
    end

    # Prod 1146: "Turn the fan to low" came back "Done. Fan's on low now." off a
    # single API call - no talent use, no execution, nothing. The old pattern had
    # no notion of a bare "Done" or a device reported in its new state.
    # Prod 1151: "Set the fan to high" got a finished-sounding line off a single
    # call with no tool use. Retracting is honest but leaves the person with a
    # shrug where they asked for something, so the claim now buys one corrective
    # round first - the model is likelier to have skipped the call than to have
    # meant the claim.
    # `input` IS the model's whole context - `store: false`, no
    # `previous_response_id` - so the corrective round has to be handed the
    # draft it is critiquing, as a developer note rather than an assistant turn
    # (which would read as already delivered).
    it "gives the model one more round, with its unsent draft, to actually make the call" do
      # Claim with nothing behind it, then the nudge, then the call it skipped,
      # then the round it speaks in.
      client = run([
        { text: "Done. Fan's on high now." },
        { tool_calls: [{ name: :log_event, arguments: { "name" => "Fan high" } }] },
        { text: "Yep, fan's on high." },
      ])

      corrective = client.calls[1].input
      carrying   = corrective.detect { |i| i[:content].to_s.include?("Done. Fan's on high now.") }

      expect(client.calls.length).to eq(3)
      expect(corrective.pluck(:content)).to include(described_class::RETRY_NUDGE)
      expect(carrying[:role]).to eq(:developer)
      expect(corrective.none? { |i| i[:role] == :assistant }).to be(true)
      expect(reply.body).to eq("Yep, fan's on high.")
    end

    # Prod 7761: "Send me a reminder at 12:50" came back "Mooooorning" and then
    # "Done. Your 12:50 reminder will read..." off one call with no tool use.
    # The claim was anchored to the start of the MESSAGE, so a paragraph of
    # greeting in front of it was the whole of how it got past the check, and
    # the person covered it himself with a 40m timer nineteen seconds later.
    it "catches the bare claim behind a paragraph of something else" do
      client = run([
        { text: "Mooooorning!\n\nDone. Your 12:50 reminder will read: Bluestaq interview at 1pm." },
        { tool_calls: [{ name: :log_event, arguments: { "name" => "Fan high" } }] },
        { text: "Set for 12:50." },
      ])

      expect(client.calls.length).to eq(3)
      expect(client.calls[1].input.pluck(:content)).to include(described_class::RETRY_NUDGE)
    end

    describe "what the corrective round can see" do
      # A percent sign in the draft would blow up `format` if the draft were
      # the template rather than the argument.
      it "survives a draft full of format tokens" do
        client = run([
          { text: "Battery's at 80%, and I've set %<it>s going." },
          { text: "Sorted." },
        ])

        expect(client.calls[1].input.any? { |i| i[:content].to_s.include?("80%") }).to be(true)
      end

      it "sends no draft item when the round said nothing at all" do
        client = run([
          { text: "Here's what you've got." },
          { text: "" },
          { tool_calls: [{ name: :list_reminders, arguments: {} }] },
          { text: "Two on the books." },
        ])

        expect(client.calls[1].input.count { |i| i[:content].to_s.include?("draft, not sent") }).to eq(1)
      end
    end

    it "retracts when neither the corrective round nor the second attempt calls anything" do
      client = run([
        { text: "Done. Fan's on high now." },
        { text: "Done. Really this time." },
        { text: "Done. Promise." },
        { text: "Done. Promise." },
      ])

      expect(client.calls.length).to eq(4)
      expect(reply.body).to eq(described_class::SILENT_BODY)
      expect(reply.metadata["retracted_claim"]).to be(true)
    end

    # One corrective round inside an attempt, and one attempt after that.
    # Everything past those two is the same model reading the same wreckage.
    it "spends one corrective round per attempt and stops at two attempts" do
      client = run(Array.new(8) { { text: "Done. Fan's on high now." } })

      expect(client.calls.length).to eq(4)
    end

    # Prod 5333, 3 Sep. "Move the plunge with Wil to the 14th." came back
    # "Nothing actually ran. Want me to have another go at it?", he typed
    # "Yes", and the very next turn moved it first time. Rocco: *"I thought we
    # had fixed that issue where the internal retry wasn't working but the
    # external/manual 'yes' to retry worked."*
    #
    # It never was the words. The nudge APPENDS, so the corrective round reads
    # the failed call and the error under it and reasons on from there; a turn
    # the person starts is built fresh from the thread and never sees any of
    # it. So the second attempt is now a fresh build too, and it happens
    # without asking.
    describe "going again from a clean slate" do
      before { allow(described_class).to receive(:resolve_call).and_return([{ status: "proposed" }, nil]) }

      def second_attempt?(client)
        client.calls.any? { |c| c.input.any? { |i| i[:content] == described_class::SECOND_ATTEMPT_NUDGE } }
      end

      it "makes the call itself instead of asking whether to try again" do
        allow(Familiar::ProposalBuilder).to receive(:create).and_return(action: nil, auto_ran: true)

        run(
          [
            { text: "Moved. Plunge with Wil is on the 14th now." },
            { text: "Moved, honest." },
            { tool_calls: [{ name: :edit_agenda_item, arguments: { "item" => "Plunge with Wil" } }] },
            { text: "Moved - Plunge with Wil is on the 14th." },
          ],
          text: "Move the plunge with Wil to the 14th.",
        )

        expect(reply.body).to eq("Moved - Plunge with Wil is on the 14th.")
        expect(reply.metadata["retracted_claim"]).to be_nil
      end

      # The whole point. Appending the wreckage is what the corrective round
      # already does, and it is the thing that doesn't work.
      it "rebuilds the input rather than appending to the round trips that failed" do
        allow(described_class).to receive(:resolve_call).and_return([{ status: "failed" }, nil])

        client = run([
          { tool_calls: [{ name: :edit_agenda_item, arguments: { "item" => "Plunge" } }] },
          { text: "Done. Fan's on high now." },
          { text: "Done. Really this time." },
        ])

        expect(client.calls[2].input.any? { |i| i[:type] == :function_call }).to be(true)
        expect(client.calls[3].input.none? { |i| i[:type] == :function_call }).to be(true)
        expect(client.calls[3].input.last[:content]).to eq(described_class::SECOND_ATTEMPT_NUDGE)
      end

      # The draft still rides along, labelled unsent, exactly as it does for
      # the corrective round - the last thing written replaces it in full, and
      # a draft that got three things right must not lose them.
      it "carries the draft over as something never sent" do
        client = run([
          { text: "Done. Fan's on high now." },
          { text: "Done. Fan's on high now." },
        ])

        carrying = client.calls[2].input.detect { |i| i[:content].to_s.include?("Done. Fan's on high now.") }

        expect(carrying[:role]).to eq(:developer)
      end

      it "does not go again when the turn actually did something" do
        allow(Familiar::ProposalBuilder).to receive(:create).and_return(action: nil, auto_ran: true)

        client = run([
          { tool_calls: [{ name: :log_event, arguments: { "name" => "Coffee" } }] },
          { text: "Nice, that's logged." },
        ])

        expect(second_attempt?(client)).to be(false)
      end

      it "does not go again on ordinary conversation" do
        client = run([{ text: "Not much on my end, how's your night?" }])

        expect(second_attempt?(client)).to be(false)
      end

      # The retry judged the DRAFT and the retraction judged what SHIPPED, with
      # the scrub chain in between. A question mark on a line a scrubber takes
      # out stood the retry down and then tripped the retraction, so a command
      # that would have worked on a clean second attempt came back as the undone
      # apology and got typed again by hand.
      describe "when a scrubber removes the clause the retry was reading" do
        # "That's sorted." trips no phrasing arm on its own - the only thing that
        # says this turn is lost is the request being an imperative, which is the
        # arm the question mark suppresses.
        let(:draft) { "That's sorted.\nReminder: want me to get the others too?" }

        it "goes again on the words that will actually ship, and the retry lands it" do
          allow(Familiar::ProposalBuilder).to receive(:create).and_return(action: nil, auto_ran: true)

          client = run(
            [
              { text: draft },
              { text: draft },
              { tool_calls: [{ name: :mac_command, arguments: { "command" => "dark_monitors" } }] },
              { text: "Monitors are off." },
            ],
            text: "Monitors off",
          )

          expect(second_attempt?(client)).to be(true)
          expect(reply.body).to eq("Monitors are off.")
          expect(reply.metadata["retracted_claim"]).to be_nil
        end

        it "still retracts when the second attempt calls nothing either" do
          client = run([{ text: draft }, { text: draft }, { text: draft }], text: "Monitors off")

          expect(second_attempt?(client)).to be(true)
          expect(reply.metadata["retracted_claim"]).to be(true)
        end

        # The clause is a real one when it survives, and a reply that genuinely
        # asks something back must not be thrown away and asked twice.
        it "leaves a question that is still there when the scrubbers are done" do
          client = run(
            [{ text: "Which monitors did you mean, the desk pair or all of them?" }],
            text: "Monitors off",
          )

          expect(second_attempt?(client)).to be(false)
          expect(reply.metadata["retracted_claim"]).to be_nil
        end
      end

      # Nothing ran and nothing was proposed, which is the shape of a lost turn
      # - but the question IS on screen, and going again would post it twice.
      describe "when the choice is already up as buttons" do
        before {
          allow(described_class).to receive(:resolve_call)
            .and_return([{ status: "failed", asked_choice: true }, nil])
        }

        # The marker is for start_over? and has no business in the model's
        # context, where it reads as a field of the tool result.
        it "leaves the person to tap one, without handing the marker to the model" do
          client = run([
            { tool_calls: [{ name: :edit_agenda_item, arguments: { "item" => "Plunge" } }] },
            { text: "I've put the options up for you." },
          ])

          outputs = client.calls[1].input.select { |i| i[:type] == :function_call_output }

          expect(second_attempt?(client)).to be(false)
          expect(outputs).to be_present
          expect(outputs.pluck(:output).join).not_to include("asked_choice")
        end
      end
    end

    it "does not spend a round on ordinary conversation" do
      client = run([{ text: "Not much on my end, how's your night?" }])

      expect(client.calls.length).to eq(1)
    end

    # Prod 1313: "Which reminders do I have set up?" came back as "Here's what
    # you've got." (twice over, verbatim) off a single call with no tool use. The
    # list_reminders description had handed the model that exact sentence to use
    # as a lead-in, and it wrote the lead-in instead of making the call - leaving
    # a reply that points at a list nobody ever drew.
    it "gives the model a round when its whole reply points at output that isn't there" do
      client = run([
        { text: "Here's what you've got." },
        { tool_calls: [{ name: :list_reminders, arguments: {} }] },
        { text: "Two on the books right now." },
      ])

      expect(client.calls.length).to eq(3)
      expect(client.calls[1].input.pluck(:content)).to include(described_class::POINTER_NUDGE)
      # The lead-in is gone and the talent it was pointing at actually ran.
      bodies = convo.messages.where(direction: :inbound).pluck(:body)
      expect(bodies).to include("Two on the books right now.")
      expect(bodies).not_to include("Here's what you've got.")
    end

    # The pointer has to be the WHOLE reply. A sentence that opens that way and
    # then says something real is ordinary conversation.
    it "leaves a pointer alone when a second clause follows it" do
      client = run([{ text: "Here's the thing, I can't reach the printer from here." }])

      expect(client.calls.length).to eq(1)
      expect(reply.body).to eq("Here's the thing, I can't reach the printer from here.")
    end

    it "does not spend a round when the claim is already backed by a call" do
      client = run([
        { tool_calls: [{ name: :log_event, arguments: { "name" => "Coffee" } }] },
        { text: "Done, that's logged." },
      ])

      expect(client.calls.length).to eq(2)
      expect(reply.body).to eq("Done, that's logged.")
    end

    it "retracts a bare Done, a device in its new state, and plain-prose running claims" do
      [
        "Done. Fan's on low now.",
        "Yesss, lights are off now. 😊",
        "Yep. Running the last print again.",
        "Yep, it’s running again now.",
      ].each do |faked|
        run([{ text: faked }])

        expect(reply.body).to eq(described_class::SILENT_BODY), "not caught: #{faked}"
        expect(reply.metadata["retracted_claim"]).to be(true)
      end
    end

    describe "a plain-prose claim to have run something" do
      it "leaves it alone once the talent actually fired" do
        allow(Familiar::ProposalBuilder).to receive(:create).and_return(action: nil, auto_ran: true)

        run([
          { tool_calls: [{ name: :cast_sigil, arguments: { "name" => "Print Again" } }] },
          { text: "Yep. Running the last print again." },
        ])

        expect(reply.body).to eq("Yep. Running the last print again.")
      end

      # `running` is far too ordinary a word to match loose, and a false
      # positive here replaces a perfectly good reply with the fallback. These
      # are the shapes the anchoring and the required object exist to protect.
      it "leaves ordinary uses of running, and offers, alone" do
        [
          "I can set that to low if you want.",
          "I’m running late, sorry.",
          "You’re running low on milk.",
          "The dishwasher is running.",
          "Is the print still running?",
          "Looks like the printer is running the last job.",
          "That’s still running from earlier, want me to check?",
          "Want me to run that again?",
        ].each do |text|
          run([{ text: text }])

          expect(reply.body).to eq(text), "false positive: #{text}"
        end
      end
    end

    # Everything else in the claim pattern is about a thing being added, set,
    # logged or run. Taking a thing AWAY had no coverage at all, and it's the
    # half nobody notices has failed: an unwanted reminder that keeps arriving
    # reads as the system working normally. Prod 3171 is the one that got out.
    describe "a claim to have cancelled something" do
      it "retracts every way of saying it was taken away" do
        [
          "I pulled the front flower bed reminder down so it won't keep bugging you!",
          "Cancelled that for you.",
          "Removed it from your reminders.",
          "Took that off the schedule.",
          "I pulled the 8am reminder off for you.",
          "That’s cancelled now.",
          "It won’t bug you again.",
        ].each do |text|
          run([{ text: text }])

          expect(reply.body).to eq(described_class::SILENT_BODY), "not caught: #{text}"
          expect(reply.metadata["retracted_claim"]).to be(true)
        end
      end

      it "leaves it alone once the cancel actually ran" do
        allow(Familiar::ProposalBuilder).to receive(:create).and_return(action: nil, auto_ran: true)

        run([
          { tool_calls: [{ name: :cancel_reminder, arguments: { "match" => "26" } }] },
          { text: "Cancelled that for you." },
        ])

        expect(reply.body).to eq("Cancelled that for you.")
      end

      # An offer to remove something is the normal way this conversation starts,
      # and rewriting one would replace a good reply with a shrug.
      it "leaves offers, questions, reads and other people's errands alone" do
        [
          "Want me to cancel that one?",
          "I can remove that if you'd rather.",
          "Which reminder should I delete?",
          "I pulled up your reminders, there are three.",
          "I pulled the numbers for last month.",
          # `the` plus any noun plus a particle is far too much of the language
          # to claim.
          "Eve took the puppy out - check it over and send it.",
          "Chelsea took the trash out already.",
          "I won’t remind you unless you ask me to.",
        ].each do |text|
          run([{ text: text }])

          expect(reply.body).to eq(text), "false positive: #{text}"
        end
      end
    end

    # Familiar::Claims: a reply naming one thing as done, on a turn where
    # something else ran. The arms above all stand down the moment anything
    # runs, which is exactly the turn a second nap skip answered off the first
    # one's receipt looks like.
    describe "a claim about one thing in particular" do
      let(:claimed) { "Logged your coffee. Skipped that one too, so Whisper's next nap is the one after this!" }

      before { allow(Familiar::ProposalBuilder).to receive(:create).and_return(action: nil, auto_ran: true) }

      it "gets a corrective round that names the call it's missing" do
        client = run([
          { tool_calls: [{ name: :log_event, arguments: { "name" => "Coffee" } }] },
          { text: claimed },
          { tool_calls: [{ name: :cast_spell, arguments: { "name" => "Whisper Skip Nap" } }] },
          { text: "Logged your coffee and skipped that nap too." },
        ])

        nudge = client.calls[2].input.last[:content]
        expect(nudge).to include("Whisper Skip Nap", "Skipped that one too")
        expect(reply.body).to eq("Logged your coffee and skipped that nap too.")
      end

      it "corrects the claim under the part that was true when the round doesn't fix it" do
        run([
          { tool_calls: [{ name: :log_event, arguments: { "name" => "Coffee" } }] },
          { text: claimed },
          { text: claimed },
        ])

        expect(reply.body).to start_with(claimed)
        expect(reply.body).to end_with("I didn't actually skip Whisper's nap - that part didn't happen.")
        expect(reply.metadata["unbacked_claims"]).to eq(["Whisper Skip Nap"])
      end

      it "retracts it outright when nothing ran at all" do
        allow(Familiar::ProposalBuilder).to receive(:create).and_return(action: nil, auto_ran: false)

        run([{ text: "Skipped Whisper's next nap." }, { text: "Skipped Whisper's next nap." }])

        expect(reply.metadata).to include("retracted_claim" => true, "unbacked_claims" => ["Whisper Skip Nap"])
      end

      it "still asks when the turn read the action log and found the earlier one" do
        rounds = [
          { tool_calls: [{ name: :get_context, arguments: { "sections" => ["recent_actions"] } }] },
          { text: "Skipped Whisper's next nap." },
          { text: "I haven't skipped it - want me to?" },
        ]
        client = run(rounds, text: "Please skip her 1 am nap.")

        expect(client.calls[2].input.last[:content]).to include("Whisper Skip Nap")
      end

      it "leaves it alone when the automation it names ran" do
        run([
          { tool_calls: [{ name: :cast_spell, arguments: { "name" => "Whisper Skip Nap" } }] },
          { text: "Skipped Whisper's next nap." },
        ])

        expect(reply.body).to eq("Skipped Whisper's next nap.")
      end
    end

    # Everything above is a thing being added, set, logged, run or taken away.
    # None of it covers a thing being CHANGED, which is what a correction always
    # is — and a correction is the one place a claim is most likely to be
    # written instead of made, because the person has just said what's wrong and
    # agreeing is the obvious reply. Prod 3509-3510: "the script was supposed to
    # be darkness, NOT total darkness" got "Kk! I fixed the script wording to
    # darkness." and rituals 4 still read total_darkness.
    describe "a claim to have CHANGED something" do
      it "retracts every first-person, past-tense change" do
        [
          "Kk! I fixed the script wording to darkness.",
          "I corrected that for you.",
          "I updated the list just now.",
          "I renamed that to Wrist White Hearth.",
          "I swapped the scene over.",
          "I’ve changed the wording on that one.",
        ].each do |text|
          run([{ text: text }])

          expect(reply.body).to eq(described_class::SILENT_BODY), "not caught: #{text}"
          expect(reply.metadata["retracted_claim"]).to be(true)
        end
      end

      it "leaves it alone once the edit actually ran" do
        allow(Familiar::ProposalBuilder).to receive(:create).and_return(action: nil, auto_ran: true)

        run([
          { tool_calls: [{ name: :edit_ritual, arguments: { "name" => "lockdown", "step" => 2, "set" => "{}" } }] },
          { text: "Kk! I fixed the script wording to darkness." },
        ])

        expect(reply.body).to eq("Kk! I fixed the script wording to darkness.")
      end

      # First person and past tense are both load-bearing: a bare verb is far
      # too much of the language to claim.
      it "leaves changes of mind, other people's edits, offers and observations alone" do
        [
          "I’ve changed my mind about that one.",
          "Chelsea updated the shopping list already.",
          "Want me to fix the wording?",
          "That changed everything, honestly.",
          "Did you change the scene on that?",
          "The scene changed when the blinds closed.",
        ].each do |text|
          run([{ text: text }])

          expect(reply.body).to eq(text), "false positive: #{text}"
        end
      end
    end

    # THE prod 4745 turn, and the reason the arm below it exists.
    #
    #   "Every night at 9pm, can you add these items to that list:
    #    Pickup Whisper Dinner / Kitchen & Living 90% Reset / Dish washer running/delay"
    #   → "Kk! I added those three to **Before Bed**."
    #
    # Nothing ran. He answered "I don't see any tool use. Did you actually do
    # anything?" and got "Yep. I didn't do anything for that list."
    #
    # It walked past every guard for reasons that are each, individually,
    # trivial: `added (it|that|them) to` doesn't cover THREE ITEMS, and
    # COMMAND_REQUEST_RX wanted the verb at the start of the message (it opened
    # on "Every night at 9pm,") and didn't carry `add` as a verb at all.
    describe "skipping the next one, with nothing run" do
      def answer(said, text)
        described_class.run!(user_says(said), client: FakeFamiliarClient.new([{ text: text }]))
      end

      it "retracts a skip that was only said" do
        answer("Let's skip the next nap", "Right, skipped her next nap. The timing after that one stays on the clock.")

        expect(reply.metadata["retracted_claim"]).to be(true)
      end

      it "leaves a bare \"skip that\" alone" do
        answer("skip that, what's the weather?", "Sure - it's sunny and 70.")

        expect(reply.metadata["retracted_claim"]).to be_nil
      end
    end

    describe "a multi-item add that never ran" do
      it "retracts the prod wording" do
        run([{ text: "Kk! I added those three to **Before Bed**." }])

        expect(reply.metadata["retracted_claim"]).to be(true)
      end

      it "reads the command through a leading schedule clause" do
        client = FakeFamiliarClient.new([{ text: "Sounds good, that's handled." }])
        described_class.run!(
          user_says("Every night at 9pm, can you add these items to that list:\nOne\nTwo\nThree"),
          client: client,
        )

        expect(reply.metadata["retracted_claim"]).to be(true)
      end
    end

    # The backstop, and the point of it: these are turns where NOTHING ran, so
    # there is no phrasing of "I did it" that can be true. None of these has an
    # alternative of its own in COMPLETION_CLAIM_RX and none needs one.
    describe "the silent turn" do
      it "retracts every shape of claim when nothing ran" do
        [
          "Kk! I added those three to **Before Bed**.",
          "I put all three on there for you.",
          "I've slotted those into the evening list.",
          "I stuck them on Before Bed just now.",
          "I filed that under home.",
          "I booked that in for Thursday.",
          "They're added.",
          "All three are on your list.",
          "That's scheduled.",
          "I've queued that up for you.",
          "I noted that down.",
          "*whisk* Whisper quiet is on for 2 hours.",
          "Quiet's on for 30 minutes.",
          "The fan is off for 20 minutes.",
          # The same window ending at a clock time, and hedged.
          "Got it. Quiet mode can stay on until 2:15 PM.",
          "Quiet's on until 3.",
          # The house style is to NAME the record, which is what put these outside
          # a subject list made of pronouns.
          "`Recycling` is done.",
          "**Take out the bins** is added.",
          "`Water the plants` is now scheduled.",
          # A lookout reported as fired on the person's word that they'd left.
          "The depart watch fired and Chelsea got the message: I'm on the way home.",
          "Your reminder went off.",
          # Promises to act or to watch, with no call behind them.
          "Ah, gotcha. I'll fix that. Sanitizer for hike, in Harmon's.",
          "Oh no, let me re-add that for you.",
          "You got it - I'll keep an eye on that.",
          "Yep, I'm watching for the next deploy to finish.",
          "Sure thing, I'll let you know when it lands.",
          "Logged that for you. Anything else on your mind?",
          # A refusal in one sentence is no cover for a filing claimed in the
          # next.
          "I can’t add the clock-fixing chore from this turn right now. I’ve filed that gap.",
          # The same claim with no "I" in it, opening the sentence.
          "Skipped that one too, so Whisper’s next nap is the one after this!",
          "*wobble* Skipped Whisper’s next nap.",
          "Done! Added it to Before Bed.",
        ].each do |faked|
          run([{ text: faked }])

          expect(reply.metadata["retracted_claim"]).to be(true), "not caught: #{faked}"
          expect(reply.body).to eq(described_class::SILENT_BODY)
        end
      end
    end

    # A broad verb list is only safe because of the gate in front of it. These
    # are the sentences a silent turn is genuinely allowed to contain.
    describe "what the silent turn must not eat" do
      it "leaves honest limits, questions, offers and statements about the world alone" do
        [
          "I couldn't get that one added, sorry.",
          "I can't add that chore - I haven't filed anything for it yet.",
          "I can't reach the TV. It isn't wired up, and they're not set up to be.",
          "I don't have a way to put that on a schedule.",
          "I started to look and there's nothing there yet.",
          "I made sure to check - nothing on it.",
          "Want me to add those three?",
          "Did you add those already?",
          "Chelsea added those to the list earlier.",
          "I've changed my mind about that one.",
          "That changed everything, honestly.",
          "The list is set up the way you like it.",
          # A named subject with no delimiters around it, which is why the arm
          # asks for backticks or bold rather than a word budget. These are
          # sentences about the world, not about a record.
          "Dinner is done.",
          "The laundry is done.",
          "The heater is on for another hour.",
          "Whisper quiet is something I can turn on.",
          "It'll fire when you leave Salt City Tacos.",
          "The watch is still waiting for you to leave.",
          "Is the fan on right now?",
          # Vague intent and small talk promise nothing checkable.
          "I'll keep an eye out for you.",
          "Sounds good. I'll let you know.",
          # Asking which item before fixing it is the right move on an ambiguous
          # reference.
          "Oof, my bad. Tell me which item it was and I'll fix it.",
          "Oof, that sounds like a rough one. How're you holding up?",
          "Want me to log that for you?",
          "Nice, that counts. 💙",
          # A sentence opening on a verb that is an instruction or a question,
          # and a past tense that reports the world rather than a record.
          "Set it for 5?",
          "Skipped naps make for a cranky evening.",
          "Started to rain over there?",
          "Turned out fine in the end.",
        ].each do |honest|
          run([{ text: honest }])

          expect(reply.body).to eq(honest), "false positive: #{honest}"
        end
      end

      it "leaves it alone the moment something actually ran" do
        allow(Familiar::ProposalBuilder).to receive(:create).and_return(action: nil, auto_ran: true)

        run([
          { tool_calls: [{ name: :add_list_item, arguments: { "list" => "Before Bed", "item" => "One" } }] },
          { text: "Kk! I added those three to **Before Bed**." },
        ])

        expect(reply.body).to eq("Kk! I added those three to **Before Bed**.")
      end
    end

    # Prod 6417-6418: "is that on the Stash pile?" was answered, and the answer
    # was retracted as though it claimed something had been done.
    describe "a question about how things stand" do
      # The named-subject and duration shapes stand down here for the same
      # reason the pronoun ones do: asked how things stand, reporting them is
      # the answer rather than a claim.
      it "leaves the answer alone, whether a place, a mode or a lookout" do
        [
          ["Ok perfect  is that on the Stash pile?", "Yep, it's on your Stash pile."],
          ["how long is quiet on for?", "Whisper quiet is on for 2 hours."],
          ["did the watch fire?", "Yep, the depart watch fired at 7:57."],
        ].each do |asked, said|
          run([{ text: said }], text: asked)

          expect(reply.body).to eq(said), "wrongly retracted: #{said}"
        end
      end

      it "still retracts a first-person claim, which no question makes true" do
        run([{ text: "I added it to your Stash pile." }], text: "is that on the Stash pile?")

        expect(reply.metadata["retracted_claim"]).to be(true)
      end

      it "gives an order phrased as a question no carve-out" do
        run([{ text: "It's on your list." }], text: "Can you add milk to the list?")

        expect(reply.metadata["retracted_claim"]).to be(true)
      end
    end

    it "leaves a promise alone when the call actually accompanied it" do
      allow(Familiar::ProposalBuilder).to receive(:create).and_return(action: nil, auto_ran: true)

      run([
        { tool_calls: [{ name: :add_list_item, arguments: { "list" => "Shopping", "item" => "milk" } }] },
        { text: "On it, adding that now." },
      ])

      expect(reply.body).to eq("On it, adding that now.")
    end

    it "leaves the lookout promise alone once remind_when actually fired" do
      allow(Familiar::ProposalBuilder).to receive(:create).and_return(action: nil, auto_ran: true)

      run([
        { tool_calls: [{ name: :remind_when, arguments: { "when" => "deploy", "body" => "deploy done" } }] },
        { text: "You got it - I'll keep an eye on that." },
      ])

      expect(reply.body).to eq("You got it - I'll keep an eye on that.")
    end
  end

  # The reply's own words cannot settle this one. Prod 3229: "Turn the tv off"
  # was answered "Kk! TV's off." with no tool call and nothing run, and no rule
  # above fires on that sentence — because it is ALSO the correct answer to "is
  # the TV on?", where nothing should have run. What tells them apart is the
  # request: an imperative orders a thing to happen; a question doesn't.
  describe "a command that nothing was called for" do
    before { allow(described_class).to receive(:resolve_call).and_return([{ status: "proposed" }, nil]) }

    it "gets one corrective round, so the thing might still get done" do
      client = run(
        [
          { text: "Kk! TV’s off." },
          { tool_calls: [{ name: :cast_sigil, arguments: { "name" => "HASS TV", "args" => ["off"] } }] },
          { text: "Kk! TV’s off." },
        ],
        text: "Turn the tv off",
      )

      expect(client.calls.length).to be >= 2
      expect(reply.body).to eq("Kk! TV’s off.")
    end

    # Every alternative in COMMAND_REQUEST_RX once needed a verb, and the
    # shortest way to say a house command has none: the device and the state
    # you want it in is the entire sentence. A mode and how long to hold it is
    # the same order with no device in it. A print is asserted from the REQUEST
    # side, which can't be reworded away.
    it "owns it plainly when the corrective round still calls nothing" do
      [
        ["Turn the tv off", "Kk! TV’s off."],
        ["Monitors off", "Kk! Monitors are dark. *squish*"],
        ["lights on", "Kk! all set."],
        ["Blinds down", "Kk! all set."],
        ["TV off please", "Kk! all set."],
        ["monitors dark.", "Kk! all set."],
        ["Quiet until 2:15", "Sounds good."],
        ["quiet mode for an hour", "Sounds good."],
        ["print again", "Yessss, the printer’s running the last file again. `game_tray-vase-40M.gcode`."],
        ["Print game tray", "Printing `game_tray-vase-40M.gcode` again."],
      ].each do |said, answer|
        run([{ text: answer }, { text: answer }], text: said)

        expect(reply.body).to eq(described_class::UNDONE_BODY), "not read as a command: #{said}"
        expect(reply.metadata["retracted_claim"]).to be(true)
      end
    end

    # A refusal and a clarifying question are the ways a command legitimately
    # ends with nothing run. A QUESTION about the same device reads identically
    # in the reply, and a remark about a device is not an order to change one.
    it "leaves refusals, questions, remarks and turns of phrase alone" do
      [
        ["Turn the tv off", "I can't reach the TV from here - it isn't wired up to anything I can call."],
        ["Turn the tv off", "Which one - the living room TV or the bedroom one?"],
        ["is the tv on?", "Kk! TV’s off."],
        ["the monitors are off again", "Ha, that's annoying."],
        ["my lights on the porch keep flickering", "Ha, that's annoying."],
        ["I need to start running again", "Ha, fair. Mornings are rough."],
        # What follows the verb is the difference: an order names a thing, this
        # names a preposition.
        ["start with the milk", "Sounds good, the milk first then."],
        ["the printer has been going all day", "Sounds like the printer’s been busy!"],
      ].each do |said, answer|
        run([{ text: answer }], text: said)

        expect(reply.body).to eq(answer), "read as a command: #{said}"
      end
    end

    it "does not fire when the command was actually carried out" do
      allow(Familiar::ProposalBuilder).to receive(:create).and_return(action: nil, auto_ran: true)

      run(
        [
          { tool_calls: [{ name: :cast_sigil, arguments: { "name" => "HASS TV", "args" => ["off"] } }] },
          { text: "Kk! TV’s off." },
        ],
        text: "Turn the tv off",
      )

      expect(reply.body).to eq("Kk! TV’s off.")
    end
  end

  # The mirror of the unbacked claim: this one says a thing COULD happen and
  # then drops it, with no call under it.
  describe ".unfiled_offer?" do
    it "catches an offer to file something that was never filed" do
      [
        "Psh, I can't place the order from here. If you want, I can help you pick one or jot down what kind you're craving for later.",
        "Hmm, I can't place the order itself yet. If you want, I can write down the pizza idea so it doesn't drift off.",
        "Hmm, I can't watch for Chelsea to get home yet. If you want, I can put that on the list.",
        "I can still put the request on the list so it doesn't get lost.",
      ].each { |said| expect(described_class.unfiled_offer?(said)).to be(true), "not caught: #{said}" }
    end

    # A refusal that promises nothing, and a receipt for something already
    # filed, both need no corrective round.
    it "leaves a plain refusal and a receipt alone" do
      [
        "I couldn't find a car wash logged yesterday.",
        "I can't run scripts, but I can fix the chores themselves if you tell me what's off.",
        "Nothing matched over the last 14 days.",
        "Kk! I've put that on the list as Doorbell Watch.",
      ].each { |said| expect(described_class.unfiled_offer?(said)).to be(false), "false positive: #{said}" }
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
      ]

      expect(seen).to all(match(described_class::CAMERA_LOOK_RX))
      ["show me the shopping list", "what's on the calendar", "show me how much I spent"].each { |asked|
        expect(asked).not_to match(described_class::CAMERA_LOOK_RX)
      }
    end

    # Still a lookup about a camera, not a request to watch for one later.
    it "steps aside for a forward-looking lookout" do
      asked = "let me know the next time somebody comes to the back yard"
      expect(asked).to match(described_class::CAMERA_WATCH_RX)
    end
  end

  # The sound effect is Byte's own, and it sits on a claim about a device.
  describe "the *click*" do
    before { allow(described_class).to receive(:resolve_call).and_return([{ status: "proposed" }, nil]) }

    it "gets retracted when nothing ran" do
      said = "Good night! Total darkness, and the monitors are out. *click* 💙"
      run([{ text: said }, { text: said }], text: "Good night")

      expect(reply.body).to eq(described_class::UNDONE_BODY)
      expect(reply.metadata["retracted_claim"]).to be(true)
    end

    # The same sentence, correctly, with nothing run: they asked what the state
    # was rather than telling Familiar to change it.
    it "stands when they only asked whether it was done, with or without a question mark" do
      [
        ["did you turn the lights off?", "Yep - lights are off. *click*"],
        ["are the monitors off", "Monitors are out. *click*"],
      ].each do |asked, said|
        run([{ text: said }], text: asked)

        expect(reply.body).to eq(said)
      end
    end

    it "stands when the thing actually ran" do
      allow(Familiar::ProposalBuilder).to receive(:create).and_return(action: nil, auto_ran: true)
      said = "Kk! Monitors are out. *click*"
      run(
        [
          { tool_calls: [{ name: :mac_command, arguments: { "command" => "dark_monitors" } }] },
          { text: said },
        ],
        text: "Good night",
      )

      expect(reply.body).to eq(said)
    end
  end

  # Aug 11: Suki opened "Mooooorning!" and Moss "Good morning!", and Byte, off
  # the identical seed, opened "Pretty quiet day on your side."
  #
  # Four rounds of prompt wording failed at this, then a corrective round did
  # too — prod 3398 opened "Light day on your side so far." on a seed that
  # said OPEN WITH A GREETING, because the corrective round is one shot shared
  # with five other arms and something else had already spent it. So the hello
  # is no longer requested: if the reply doesn't have one, one goes on the
  # front, in the pet's own words.
  # Prod 6927 (Fri 25 Sep 8:30am) and 6975 (Sat 26 Sep 8:30am). Both mornings,
  # the whole of what Eve received was SILENT_BODY - "This one hasn't actually
  # happened - nothing ran, so there's no receipt for it." She had no briefing for
  # two days, and in its place a sentence about a receipt for a thing she had
  # never asked for. Four model calls each, against one for the briefings that
  # worked.
  #
  # Nothing was wrong with the words. Friday carried `repairs:
  # ["unprompted_lore"]` and Saturday carried NO repairs at all and was
  # retracted just the same, which is what says the repair was a passenger.
  #
  # Two things line up to do it, and both are structural:
  #   * `retract_false_claim!`'s gate is `executed_anything?`, and a briefing
  #     executes nothing by construction - so the gate is open every morning.
  #   * `asked_about_state?` returns false on a self-initiated turn, which ARMS
  #     the passive half of SILENT_TURN_STATE_RX. "That's on your calendar" is a
  #     sentence about their day; the arm reads it as Familiar claiming to have put
  #     it there.
  # The float is spaced in Ruby now (Familiar::BriefingFacts::STASH_SPACING), and
  # the spacing is only as good as the thing that records a float happened.
  describe "recording that a stashed thought was floated" do
    let(:lore) {
      user.lore.create!(kind: :stash, content: "Kennel auto-open idea", category: :home)
    }

    def floated(text)
      message = convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: "Their day.",
        metadata: {
          "kind" => "familiar_invocation", "hidden" => true, "familiar_action" => "today",
          "briefing" => {
            "stash" => [{ "id" => lore.id, "idea" => "Kennel auto-open idea", "waiting" => "7 weeks" }],
          },
        },
      )
      described_class.run!(message, client: FakeFamiliarClient.new([{ text: text }]))
      lore.reload.surfaced_at
    end

    it "stamps the thought the briefing actually raised" do
      expect(floated("Morning! That Kennel auto-open idea is still sitting there from 7 weeks ago.")).to be_present
    end

    # Leaving it out is legal - the rule asks for the float "occasionally, and
    # not most days" - so a morning that said nothing about it has raised
    # nothing, and stamping here would take the thought away for three days
    # without him ever having heard it.
    it "stamps nothing on a morning that left it out or named something else" do
      expect(floated("Morning! Quiet one today, nothing on the calendar.")).to be_nil
      expect(floated("Morning! That front room drinks thing is still sitting there.")).to be_nil
    end

    it "leaves an ordinary turn alone" do
      run([{ text: "That Kennel auto-open idea is still sitting there." }], text: "what was that kennel thing")

      expect(lore.reload.surfaced_at).to be_nil
    end
  end

  describe "a briefing reaching back for a thought the spacing withheld" do
    let!(:warm) {
      user.lore.create!(
        kind:        :stash,
        category:    :home,
        content:     "leftover food in my fridge that needs eating",
        surfaced_at: 1.day.ago,
      )
    }

    def briefed(text)
      facts   = { "stash" => [], "weather" => { "low" => 52, "high" => 76 } }
      message = convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: "Their day.",
        metadata: { "kind" => "familiar_invocation", "hidden" => true, "familiar_action" => "today", "briefing" => facts }
      )
      described_class.run!(message, client: FakeFamiliarClient.new([{ text: text }]))
      reply.body
    end

    it "cuts the line that names it" do
      said = "Mooooorning! Hope the fridge mission is feeling a bit more tamed now."

      expect(briefed(said)).to eq("Mooooorning!")
    end

    # A thought nobody has floated yet is not being withheld, and past
    # BriefingFacts::STASH_SPACING the prompt is free to float it again.
    it "lets it through when never floated, or once the spacing has run out" do
      said = "Mooooorning! Hope the fridge mission is feeling a bit more tamed now."

      warm.update!(surfaced_at: nil)
      expect(briefed(said)).to eq(said)

      warm.update!(surfaced_at: 4.days.ago)
      expect(briefed(said)).to eq(said)
    end
  end

  describe "a briefing written in the ordinary voice of somebody's day" do
    def briefing(rounds, seed: Familiar::TodayBriefing.seed(user))
      message = convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: seed,
        metadata: { "kind" => "familiar_invocation", "hidden" => true, "familiar_action" => "today" }
      )
      client = FakeFamiliarClient.new(rounds)
      described_class.run!(message, client: client)
      client
    end

    def briefing_turn
      message = convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: Familiar::TodayBriefing.seed(user),
        metadata: { "kind" => "familiar_invocation", "hidden" => true, "familiar_action" => "today" }
      )
      turn = described_class.new(message, client: FakeFamiliarClient.new([]))
      # `converse` sets this; asking `start_over?` on its own has to stand in for
      # it, or the budget check compares against nil.
      turn.instance_variable_set(:@deadline, Time.current + described_class::TURN_BUDGET_SECONDS)
      turn
    end

    # The passive arm, which is the one that actually fired. The sentence itself
    # may still be trimmed by Familiar::DayClaim - a briefing naming a day the seed
    # said nothing about is a false fact whatever else is true of it - and that is
    # the correct scrubber doing the correct thing. What must not happen is the
    # whole briefing being replaced by a receipt.
    it "is not retracted for saying where something already is" do
      said = "Hey hey! High of 79 and low of 52, with rain coming Monday. " \
             "Trash night is Thursday, and that's on your calendar."
      briefing([{ text: said }])

      expect(reply.metadata["retracted_claim"]).to be_nil
      expect(reply.body).not_to eq(described_class::SILENT_BODY)
      expect(reply.body).to include("Hey hey!")
    end

    it "is not retracted however that sentence is turned" do
      [
        "Those are all on your list already.",
        "Hey hey! The dentist and the school run are both scheduled.",
        "Morning! Your two reminders for the afternoon are set.",
        "Hi! That one's logged from yesterday, so it's off your plate.",
      ].each do |honest|
        briefing([{ text: honest }])

        expect(reply.metadata["retracted_claim"]).to be_nil, "wrongly retracted: #{honest}"
      end
    end

    # Four model calls, not one, and two of them went on the retry: `start_over?`
    # asks the same three arms, so it fired first and the retraction then fired on
    # the second attempt's words. Asked directly, because a full run has its own
    # reasons to go round again (a dropped fact is one, and a legitimate one).
    it "does not spend a second attempt on those three arms" do
      turn = briefing_turn
      said = { text: "Hey hey! Trash night is Thursday, and that's on your calendar.", proposals: [] }

      expect(turn.send(:start_over?, said, 1)).to be(false)
    end

    # The stand-down is scoped to the three arms about Familiar having ACTED.
    # Everything that checks the briefing against its own SEED still runs, and
    # `dropped_briefing_facts` is the one that shares this method.
    it "still starts over when the briefing dropped what the seed handed it" do
      turn = briefing_turn
      dropped = { text: "Hey hey! Nothing much on.", proposals: [] }
      allow(turn).to receive(:dropped_briefing_facts).and_return([:weather])

      expect(turn.send(:start_over?, dropped, 1)).to be(true)
    end

    # And an ordinary turn is untouched: the same sentence off a typed message is
    # still a claim about Familiar, because a typed message asked for something.
    it "still retracts the same sentence on a turn somebody asked for" do
      allow(described_class).to receive(:resolve_call).and_return([{ status: "proposed" }, nil])
      run([{ text: "Those are all on your list already." }], text: "add milk and eggs")

      expect(reply.metadata["retracted_claim"]).to be(true)
    end
  end

  describe "a briefing that opens cold" do
    def briefing(rounds, seed: Familiar::TodayBriefing.seed(user))
      message = convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: seed,
        metadata: { "kind" => "familiar_invocation", "hidden" => true, "familiar_action" => "today" }
      )
      client = FakeFamiliarClient.new(rounds)
      described_class.run!(message, client: client)
      client
    end

    # Whatever went on the front has to be a hello by the same test that found
    # it missing, in the words of the pet whose thread it is.
    it "has one of the pet's own greetings put on the front, without spending another round" do
      cold   = "Pretty quiet day on your side. The only thing I see is a noon supply run."
      client = briefing([{ text: cold }])
      hellos = Familiar::VoiceLines.lines_for(convo.familiar_theme, Familiar::TodayBriefing.greeting_kind(user)).pluck(:say)

      expect(client.calls.length).to eq(1)
      expect(reply.body).to end_with(cold)
      expect(reply.body).to match(described_class::GREETING_OPENER_RX)
      expect(hellos.any? { |hello| reply.body.start_with?(hello) }).to be(true)
    end

    it "leaves a briefing that already greeted alone" do
      client = briefing([{ text: "Hey hey, Rocco! Quiet one today, just the noon run." }])

      expect(client.calls.length).to eq(1)
      expect(reply.body).to start_with("Hey hey, Rocco!")
    end

    # Mid-conversation is still a Today, and a Today opens with a hello.
    it "greets even when they were talking a moment ago" do
      convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: "what's up", created_at: 2.minutes.ago,
      )
      briefing([{ text: "Quiet one today, just the noon run." }])

      expect(reply.body).to match(described_class::GREETING_OPENER_RX)
    end

    # The seed is what says a hello was wanted. If somebody edits that directive
    # out, the fallback has to stop rather than argue with the prompt.
    it "puts nothing on a briefing whose seed never asked" do
      client = briefing([{ text: "Quiet one today." }], seed: "What's on for TODAY, forward-looking.")

      expect(client.calls.length).to eq(1)
      expect(reply.body).to eq("Quiet one today.")
    end

    it "leaves ordinary turns alone" do
      client = run([{ text: "Quiet one today." }], text: "how's the day looking")

      expect(client.calls.length).to eq(1)
    end

    # The tone profiles ask for stretched, varied openers, so the check has to
    # accept them or it would fight the instruction it's enforcing.
    it "accepts every shape of hello the personas actually write" do
      [
        "Mooooorning! ",
        "Good morning! ",
        "Morning! ",
        "Hey hey, Rocco! ",
        "Hellooooooo there. ",
        "Hiii! ",
        "Well hello! ",
        "Good evening. ",
        "Howdy! ",
        "☀️ Morning! ",
        "Happy Tuesday! ",
        # A stray marker still has to be stripped before the hello is looked
        # for, or a leaked one turns a greeting into a missing one.
        "[[mood:happy]]Hey there! ",
        # The dropped-g and comma forms still have to pass after the possessive
        # lookahead went on — they're the shapes it sits closest to.
        "Mornin', ",
        "Morning, Rocco. ",
        "Evenin'! ",
        # `happy \w+` is deliberately left without the lookahead, so the day
        # taking a possessive doesn't cost the hello.
        "Happy Friday's here! ",
      ].each { |opener|
        body = opener.sub(described_class::STRAY_MARKER_RX, "")
        expect(body).to match(described_class::GREETING_OPENER_RX), "expected #{opener.inspect} to read as a greeting"
      }
    end

    it "does not mistake the news for a hello" do
      [
        "Pretty quiet day on your side.",
        "You've got a few chores sitting up today.",
        "Good little start. The big one on deck is Cymbalta.",
        "Nothing pressing today.",
      ].each { |body|
        expect(body).not_to match(described_class::GREETING_OPENER_RX)
      }
    end

    # Prod 3650 opened "Morning's pretty light on your side" with no hello on
    # it, and the fallback didn't fire: `m+o+r+n+i+n+` took "Mornin", `g+` took
    # the "g", and the regex was satisfied with the possessive left over. The
    # noun as a sentence subject is not a greeting — and `\b` can't tell the
    # difference, because an apostrophe is already a word boundary.
    it "does not read the time of day as a hello when it's the subject" do
      [
        "Morning's pretty light on your side.",
        "Morning’s pretty light on your side.",
        "Evening's shaping up busy.",
        "Afternoon's wide open.",
        "Nights are the only time that works.",
      ].each { |body|
        expect(body).not_to match(described_class::GREETING_OPENER_RX), "#{body.inspect} read as a greeting"
      }
    end
  end

  # The punctuation of a hello belongs to whoever is saying it.
  #
  # A repair here used to rewrite "Morning." into "Morning!" on every briefing,
  # which is precisely the thing a calm companion and a bouncy one are meant to
  # differ on - and while it stood, rewriting a persona changed nothing about
  # the first line of the one message that goes out every morning. The seed
  # asks for warm rather than flat and leaves the rest to the voice files.
  describe "a briefing that opens on a flat period" do
    def briefing(rounds)
      message = convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: Familiar::TodayBriefing.seed(user),
        metadata: { "kind" => "familiar_invocation", "hidden" => true, "familiar_action" => "today" }
      )
      described_class.run!(message, client: FakeFamiliarClient.new(rounds))
    end

    it "leaves the opener's punctuation exactly where the model put it" do
      [
        "Morning. Not much on your plate today.",
        "Good morning, Rocco. Quiet one.",
        "Hey hey! Quiet one today.",
      ].each do |said|
        briefing([{ text: said }])

        expect(reply.body).to eq(said)
      end
    end

    it "leaves ordinary turns alone" do
      run([{ text: "Morning. Nothing else on." }], text: "what's up")

      expect(reply.body).to eq("Morning. Nothing else on.")
    end
  end

  # Four affirmations running came back as greeting-card lines - "You've got
  # this. 💙", "Aww, lovely!! 💛" - against a seed that spends two paragraphs
  # asking for the opposite. Every one was a one-call turn, so the checkable
  # half of "specific to ME" is whether it looked at anything at all.
  describe "an affirmation written without looking" do
    def affirmation(rounds)
      message = convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: "Give me one warm affirmation.",
        metadata: { "kind" => "familiar_invocation", "hidden" => true, "familiar_action" => "affirmation" }
      )
      client = FakeFamiliarClient.new(rounds)
      described_class.run!(message, client: client)
      client
    end

    it "sends it back to look at their day" do
      client = affirmation([{ text: "You've got this. 💙" }, { text: "Three days running on the dishes." }])

      expect(client.calls.length).to eq(2)
      expect(client.calls.last.input.last[:content]).to eq(described_class::AFFIRMATION_NUDGE)
      expect(reply.body).to eq("Three days running on the dishes.")
    end

    it "leaves one that was built on something alone" do
      client = affirmation([
        { tool_calls: [{ name: :get_context, arguments: { "sections" => ["recent_events"] } }] },
        { text: "You've got this. 💙" },
      ])

      expect(client.calls.length).to eq(2)
      expect(reply.body).to eq("You've got this. 💙")
    end

    it "leaves an ordinary turn alone" do
      client = run([{ text: "You've got this. 💙" }])

      expect(client.calls.length).to eq(1)
    end
  end

  # Prod 4529, 25 Aug: "You've got Yoga first this morning, with a pretty full
  # drive time before it", sent at 8:25 to somebody who had to walk out at 8:46,
  # and neither figure in it. The prompt says "Both are figures; say the
  # figures" and it lost anyway, three times across three companions in two
  # days. Same answer as the weather line below: compose it in Ruby.
  describe "a briefing that named the item and not the clock" do
    let(:yoga) { { id: 1, time: "9:20 AM", title: "Yoga", leave_by: "8:46 AM", drive_min: 33 } }
    let(:facts) { { name: "Rocco", today: [yoga], due: [], jobs: [], week: [], stash: [], weather: {}, alpine: {} } }

    before { allow(Familiar::BriefingFacts).to receive(:build).and_return(facts) }

    # The repair reads what the SEED handed over, off the seed message itself.
    # It used to read whatever the model had fetched, and a briefing turn is
    # offered no lookup any more.
    def briefing(rounds)
      message = convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: Familiar::TodayBriefing.seed(user),
        metadata: {
          "kind"            => "familiar_invocation",
          "hidden"          => true,
          "familiar_action" => "today",
          "briefing"        => facts.as_json,
        }
      )
      described_class.run!(message, client: FakeFamiliarClient.new(rounds))
    end

    def looked_then(text)
      [{ text: text }]
    end

    it "puts the departure time on the end, behind what it wrote" do
      briefing(looked_then("Morning! You've got Yoga first, with a pretty full drive before it."))

      expect(reply.body).to start_with("Morning! You've got Yoga first")
      expect(reply.body).to include("Yoga: leave by 8:46 AM, about 33 minutes' drive.")
    end

    it "leaves a briefing that already gave the figure alone" do
      briefing(looked_then("Morning! Yoga at 9:20 - out the door by 8:46 to make it."))

      expect(reply.body).not_to include("leave by")
    end

    # An item it chose to leave out is a judgement it's allowed to make, and a
    # clock time with nothing attached to it is worse than the omission.
    it "says nothing about an item the briefing never raised" do
      briefing(looked_then("Morning! Quiet one - nothing on the calendar until this evening."))

      expect(reply.body).not_to include("8:46")
    end

    # Prod 4860, 28 Aug: `Pick up chai from LOC` was written as "chai pickup at
    # 12:00 PM", the substring test never saw it, and a 34-minute drive with an
    # 11:21 walk-out went out with no departure time at all. The item beside it
    # got its figures only because the model happened to type that title
    # verbatim. A briefing that names an item prints its clock time.
    describe "an item the briefing called by a different name" do
      let(:chai) {
        { id: 2, time: "12:00 PM", title: "Pick up chai from LOC", leave_by: "11:21 AM", drive_min: 34 }
      }

      before { allow(Familiar::BriefingFacts).to receive(:build).and_return(facts.merge(today: [chai])) }

      # `briefing` stamps `facts` onto the seed, so this one needs the chai day
      # on the message too.
      def chai_briefing(rounds)
        message = convo.messages.create!(
          user: user, direction: :outbound, state: :sent, body: Familiar::TodayBriefing.seed(user),
          metadata: {
            "kind"            => "familiar_invocation",
            "hidden"          => true,
            "familiar_action" => "today",
            "briefing"        => facts.merge(today: [chai]).as_json,
          }
        )
        described_class.run!(message, client: FakeFamiliarClient.new(rounds))
      end

      it "counts the item's own start time as naming it" do
        chai_briefing(looked_then("Morning! You've got chai pickup at 12:00 PM, so the midday is busy."))

        expect(reply.body).to include("Pick up chai from LOC: leave by 11:21 AM, about 34 minutes' drive.")
      end

      it "counts the hour written without its minutes" do
        chai_briefing(looked_then("Morning! Chai pickup at 12 PM, then the afternoon is yours."))

        expect(reply.body).to include("leave by 11:21 AM")
      end

      # The guard is still a guard: a time that isn't this item's doesn't name
      # it, or every briefing with a clock in it would collect every departure.
      it "is not satisfied by some other item's time" do
        chai_briefing(looked_then("Morning! Swim's at 12:30 PM and that's the lot."))

        expect(reply.body).not_to include("11:21")
      end

      it "still leaves a briefing that gave the figure alone" do
        chai_briefing(looked_then("Morning! Chai at 12:00 PM - out the door by 11:21 to make it."))

        expect(reply.body).not_to include("leave by")
      end
    end

    # One call, now: the day arrives in the seed, so there is no lookup round in
    # front of the writing round.
    it "spends no extra round on it" do
      client = FakeFamiliarClient.new(looked_then("Morning! You've got Yoga first thing."))
      message = convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: Familiar::TodayBriefing.seed(user),
        metadata: { "kind" => "familiar_invocation", "hidden" => true, "familiar_action" => "today" }
      )
      described_class.run!(message, client: client)

      expect(client.calls.length).to eq(1)
    end
  end

  # Eight briefings running went out with no weather in them, across two rounds
  # of prompt wording and a pre-send readback naming this exact line. The other
  # The dropped-fact check had four subjects - the high, the week, Alpine's
  # hours, and a leave-by for an item it had ALREADY NAMED - so a draft naming
  # none of nine jobs and none of four events satisfied every one of them.
  # 5456 and 5461 retried four and five times over the weather while Chelsea's
  # 11 AM meeting and her 3:19 PM leave-by went unmentioned.
  describe "a briefing that never mentioned the day" do
    let(:facts) {
      {
        "name"  => "Rocco",
        "today" => [
          { "time" => "11:00 AM", "title" => "Care giver meeting", "mine" => false, "owner" => "Chelsea" },
          { "time" => "9:00 PM", "title" => "Drinky with Carlos & Lil!" },
        ],
        "jobs"  => [
          { "id" => 1, "name" => "Gather trash", "group" => "trash" },
          { "id" => 2, "name" => "Fold Laundry" },
        ],
      }
    }

    def briefing(rounds)
      message = convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: Familiar::TodayBriefing::GREET_DIRECTIVE,
        metadata: {
          "kind" => "familiar_invocation", "hidden" => true, "familiar_action" => "today", "briefing" => facts,
        },
      )
      client = FakeFamiliarClient.new(rounds)
      described_class.run!(message, client: client)
      client
    end

    def nudges(client)
      client.calls.last.input.select { |i| i[:role] == :developer }.pluck(:content).join("\n")
    end

    it "goes again, naming what it left out" do
      full   = "Morning! Chelsea has a care giver meeting at 11, drinks with Carlos & Lil at 9, and it's trash day."
      client = briefing([{ text: "Morning! Not much on deck from here." }, { text: full }])

      expect(client.calls.length).to eq(2)
      expect(nudges(client)).to include("Care giver meeting")
      expect(nudges(client)).to include("Drinky with Carlos & Lil!")
      expect(nudges(client)).to include("the jobs on today")
      expect(reply.body).to eq(full)
    end

    # Jobs are meant to be summarized - five bin rows becoming "it's trash day"
    # is the rule working - and reach a sentence conjugated ("laundry to fold"),
    # so the WORDS are matched rather than the row. An item's own clock time
    # counts as naming it - see named_in?.
    it "takes a summarized job, a conjugated one, or an item's time as said" do
      [
        "Morning! Chelsea's care giver meeting is at 11:00 AM, drinks at 9:00 PM, and it's trash day.",
        "Morning! Chelsea's meeting is at 11:00 AM, drinks at 9:00 PM, laundry to fold, and it's trash day.",
        "Morning! Chelsea's got something at 11:00 AM and you're out at 9:00 PM. Trash day too.",
      ].each do |said|
        client = briefing([{ text: said }])

        expect(client.calls.length).to eq(1), "went again on: #{said}"
        expect(reply.metadata["repairs"]).to be_blank
      end
    end

    it "leaves an ordinary turn out of it" do
      client = FakeFamiliarClient.new([{ text: "Not much on deck from here." }])
      described_class.run!(user_says("what's up"), client: client)

      expect(client.calls.length).to eq(1)
    end
  end

  # Both halves of a trash Wednesday are groups of their own, and one group's
  # words answered for the other: 7161 spelled out all three trash chores,
  # never said recycling, and "trash" cleared the whole check. Chelsea's 7170,
  # off the same five jobs, said both.
  describe "a briefing that dropped one group of jobs" do
    let(:facts) {
      {
        "name" => "Rocco",
        "jobs" => [
          { "id" => 15, "name" => "Gather trash", "group" => "trash" },
          { "id" => 19, "name" => "Take trash cans out", "group" => "trash", "hot" => "2x" },
          { "id" => 17, "name" => "Take out trash bags", "group" => "trash" },
          { "id" => 14, "name" => "Gather recycling", "group" => "recycling" },
          { "id" => 16, "name" => "Take out recycling", "group" => "recycling" },
        ],
      }
    }

    def briefing(rounds)
      message = convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: Familiar::TodayBriefing::GREET_DIRECTIVE,
        metadata: {
          "kind"            => "familiar_invocation",
          "hidden"          => true,
          "familiar_action" => "today",
          "briefing"        => facts,
        }
      )
      client = FakeFamiliarClient.new(rounds)
      described_class.run!(message, client: client)
      client
    end

    def nudges(client)
      client.calls.last.input.select { |i| i[:role] == :developer }.pluck(:content).join("\n")
    end

    it "names the group it lost" do
      full   = "Morning! It's trash day, and the recycling goes out too."
      client = briefing([
        { text: "Morning! Gather trash, Take trash cans out, and Take out trash bags today." },
        { text: full },
      ])

      expect(client.calls.length).to eq(2)
      expect(nudges(client)).to include("the recycling jobs")
      expect(reply.body).to eq(full)
    end

    it "takes both groups summarized as said" do
      client = briefing([{ text: "Morning! It's trash and recycling day." }])

      expect(client.calls.length).to eq(1)
    end

    # "Gather trash" and "Gather recycling" both leave "Gather", so a shared
    # word cannot tell the two groups apart.
    it "does not let a shared word answer for the group that went missing" do
      client = briefing([
        { text: "Morning! Gather trash and get the cans out today." },
        { text: "Morning! It's trash and recycling day." },
      ])

      expect(client.calls.length).to eq(2)
      expect(nudges(client)).to include("the recycling jobs")
    end

    # A day that lost every chore it had is answered by summarizing them, not
    # by a sentence each, so that stays the one blanket line.
    it "asks for the jobs as a whole when nothing at all was said" do
      client = briefing([
        { text: "Morning! Looks pretty light so far." },
        { text: "Morning! It's trash and recycling day." },
      ])

      expect(client.calls.length).to eq(2)
      expect(nudges(client)).to include("the jobs on today")
      expect(nudges(client)).not_to include("the recycling jobs")
    end
  end

  # Nothing read `facts[:week]`, so a draft that named every item on today and
  # dropped LATER THIS WEEK whole passed clean. Three mornings running the week
  # collapsed into the weather paragraph, and the only item that survived was
  # the one that was weather-adjacent: `Last Day at OCS` and `Jake 30th
  # Surprise Bday` were in every seed and in none of the briefings. 5695 is the
  # proof - `calls: 1`, no second attempt.
  #
  # The seed prose was rewritten to fix this and lost the next morning anyway.
  describe "a briefing that dropped the rest of the week" do
    let(:facts) {
      {
        "name"  => "Rocco",
        "today" => [{ "time" => "10:00 AM", "title" => "Hair trim" }],
        "week"  => [
          { "day" => "Friday", "time" => "all day", "title" => "Last Day at OCS" },
          { "day" => "Sunday", "time" => "6:00 PM", "title" => "Jake 30th Surprise Bday" },
        ],
      }
    }

    def briefing(rounds)
      message = convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: Familiar::TodayBriefing::GREET_DIRECTIVE,
        metadata: {
          "kind"            => "familiar_invocation",
          "hidden"          => true,
          "familiar_action" => "today",
          "briefing"        => facts,
        }
      )
      client = FakeFamiliarClient.new(rounds)
      described_class.run!(message, client: client)
      client
    end

    def nudges(client)
      client.calls.last.input.select { |i| i[:role] == :developer }.pluck(:content).join("\n")
    end

    it "goes again, naming the ones it left out" do
      full = "Morning! Hair trim at 10:00 AM. Friday is your last day at OCS, and Jake 30th Surprise Bday is Sunday."
      client = briefing([{ text: "Morning! Hair trim at 10:00 AM, and rain later in the week." }, { text: full }])

      expect(client.calls.length).to eq(2)
      expect(nudges(client)).to include("Last Day at OCS on Friday")
      expect(nudges(client)).to include("Jake 30th Surprise Bday on Sunday")
      expect(reply.body).to eq(full)
    end

    # Every row in the week is already `upcoming_notable`, so every one of them
    # is meant to be said - there is no second cap to pick a few.
    it "is satisfied only when all of them are there" do
      client = briefing([
        { text: "Morning! Hair trim at 10:00 AM. Friday is your Last Day at OCS." },
        { text: "Morning! Hair trim at 10:00 AM. Last Day at OCS Friday, Jake 30th Surprise Bday Sunday." },
      ])

      expect(client.calls.length).to eq(2)
      expect(nudges(client)).to include("Jake 30th Surprise Bday on Sunday")
      expect(nudges(client)).not_to include("Last Day at OCS on Friday")
    end

    # The same appointment on two days. Naming today's used to satisfy the week
    # one as well - same title, same time - and the week quietly lost a row.
    describe "an item on today with a twin later in the week" do
      let(:facts) {
        {
          "name"  => "Chelsea",
          "today" => [{ "time" => "9:00 AM", "title" => "IT" }],
          "week"  => [{ "day" => "next Saturday", "time" => "9:00 AM", "title" => "IT" }],
        }
      }

      it "still asks for the one later in the week" do
        client = briefing([
          { text: "Morning! IT at 9:00 AM today." },
          { text: "Morning! IT at 9:00 AM today, and again next Saturday." },
        ])

        expect(client.calls.length).to eq(2)
        expect(nudges(client)).to include("IT on next Saturday")
      end

      it "is satisfied once the day is named" do
        client = briefing([
          { text: "Morning! IT at 9:00 AM today, and the same again next Saturday." },
        ])

        expect(client.calls.length).to eq(1)
      end
    end

    it "goes out first try when the week is all there" do
      client = briefing([
        { text: "Morning! Hair trim at 10:00 AM. Last Day at OCS Friday, Jake 30th Surprise Bday Sunday." },
      ])

      expect(client.calls.length).to eq(1)
      expect(reply.metadata["repairs"]).to be_blank
    end

    it "says nothing about a week with nothing in it" do
      facts["week"] = []
      client = briefing([{ text: "Morning! Hair trim at 10:00 AM." }])

      expect(client.calls.length).to eq(1)
    end
  end

  # A Today whose only news is a reminder due later had nothing else to fail
  # on, so a draft that talked about the thread instead went out first try.
  describe "a briefing that dropped the reminder due today" do
    let(:facts) {
      {
        "name" => "Eve",
        "due"  => [{ "body" => "Check the front flower bed.", "kind" => "reminder", "fire_at" => "Thu 7pm" }],
      }
    }

    def briefing(rounds)
      message = convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: Familiar::TodayBriefing::GREET_DIRECTIVE,
        metadata: {
          "kind"            => "familiar_invocation",
          "hidden"          => true,
          "familiar_action" => "today",
          "briefing"        => facts,
        }
      )
      client = FakeFamiliarClient.new(rounds)
      described_class.run!(message, client: client)
      client
    end

    def nudges(client)
      client.calls.last.input.select { |i| i[:role] == :developer }.pluck(:content).join("\n")
    end

    it "goes again, naming the reminder and its time" do
      full = "Morning, Eve! Check the front flower bed at 7 tonight."
      client = briefing([{ text: "Morning, Eve! Those are already set and firing on schedule." }, { text: full }])

      expect(client.calls.length).to eq(2)
      expect(nudges(client)).to include("Check the front flower bed at 7pm")
      expect(reply.body).to eq(full)
    end

    it "takes the reminder's time as naming it" do
      client = briefing([{ text: "Morning, Eve! The flower bed wants a look at 7pm." }])

      expect(client.calls.length).to eq(1)
    end
  end

  # two checks in that readback held every time over the same run, so the model
  # is reading it - this one line is what keeps getting skipped. So the figures
  # get composed in Ruby and put on, the same way a missing hello does.
  describe "a briefing that came back with no weather in it" do
    let(:figures) { { high: 93, low: 69, rain: 56, notable: "rain" } }

    before { allow(WeatherService).to receive(:today_figures).and_return(figures) }

    def briefing(rounds, seed: Familiar::TodayBriefing.seed(user))
      message = convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: seed,
        metadata: { "kind" => "familiar_invocation", "hidden" => true, "familiar_action" => "today" }
      )
      described_class.run!(message, client: FakeFamiliarClient.new(rounds))
    end

    # The seed only carries the directive when there really were figures to
    # give, so it stands in for "was weather asked for on this turn".
    def weather_seed
      "#{Familiar::TodayBriefing::WEATHER_DIRECTIVE}\n#{Familiar::TodayBriefing::GREET_DIRECTIVE}"
    end

    it "puts the high, the low and notable odds on the end, behind the briefing" do
      briefing([{ text: "Hey! Just the noon supply run today." }], seed: weather_seed)

      expect(reply.body).to start_with("Hey! Just the noon supply run today.")
      expect(reply.body).to include("High of 93°F today, low of 69°F")
      expect(reply.body).to include("56% chance of rain")
    end

    it "leaves an ordinary day at just the figures" do
      allow(WeatherService).to receive(:today_figures).and_return(high: 78, low: 55, rain: 5, notable: nil)
      briefing([{ text: "Hey! Just the noon supply run today." }], seed: weather_seed)

      expect(reply.body).to end_with("High of 78°F today, low of 55°F.")
    end

    # Rocco, 2026-09-05, of prod 5445: "Weather still being injected rather than
    # being talked about." That reply carries `repairs: ["week_weather",
    # "greeting"]` - Byte wrote two sentences and the fallback stapled the week
    # underneath as its own paragraph, in a fixed string, last. Nothing about
    # that reads as talking.
    #
    # So a dropped fact goes back to the model with the draft and a note naming
    # it. The staple stays behind that: a briefing missing the weather is worse
    # than one wearing it awkwardly. What changed is which of the two is normal.
    it "asks for it again, naming the fact, rather than writing it on the end" do
      client = FakeFamiliarClient.new([
        { text: "Hey! Just the noon supply run today." },
        { text: "Hey! 93 out today, down to 69 tonight, and just the noon supply run." },
      ])
      message = convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: weather_seed,
        metadata: { "kind" => "familiar_invocation", "hidden" => true, "familiar_action" => "today" }
      )
      described_class.run!(message, client: client)

      nudges = client.calls.last.input.select { |i| i[:role] == :developer }.pluck(:content).join("\n")

      expect(client.calls.length).to eq(2)
      expect(nudges).to include("the day's high and low")
      expect(reply.body).to eq("Hey! 93 out today, down to 69 tonight, and just the noon supply run.")
      expect(reply.metadata["repairs"]).to be_blank
    end

    # And only then. Silence twice over is still worse than an awkward line.
    it "falls back to the end of the message when the second attempt drops it too" do
      briefing([{ text: "Hey! Just the noon supply run today." }, { text: "Hey! Just the noon supply run today." }], seed: weather_seed)

      expect(reply.body).to include("High of 93°F today")
    end

    # The whole point is that the model's own sentence is better - it can put
    # the figures where they belong instead of on the end.
    it "leaves a briefing that already said it alone, figures, degree sign or word" do
      [
        "Hey! 93 out today, down to 69 tonight. Just the noon run.",
        "Hey! Topping out around 93° later. Just the noon run.",
        "Hey! Low nineties, down to sixty-nine degrees overnight.",
      ].each do |said|
        briefing([{ text: said }], seed: weather_seed)

        expect(reply.body).to eq(said)
      end
    end

    # After ~4pm `weather_block` is empty and the directive isn't in the seed at
    # all. The repair has to stop there rather than invent a forecast the
    # briefing was deliberately not given.
    it "puts nothing on a briefing whose seed carried no forecast" do
      briefing([{ text: "Evening! Nothing left tonight." }], seed: Familiar::TodayBriefing::GREET_DIRECTIVE)

      expect(reply.body).to eq("Evening! Nothing left tonight.")
    end

    it "puts nothing on when there are no figures to put on" do
      allow(WeatherService).to receive(:today_figures).and_return(nil)
      briefing([{ text: "Hey! Just the noon supply run today." }], seed: weather_seed)

      expect(reply.body).to eq("Hey! Just the noon supply run today.")
    end

    it "leaves ordinary turns alone" do
      run([{ text: "Quiet one today." }], text: "how's the day looking")

      expect(reply.body).to eq("Quiet one today.")
    end
  end

  # The other half of the same rule, which had no fallback at all. 26 Aug: every
  # seed carried "This week to flag: rain Thu, Fri, Sat & Sun", Byte's carried an
  # Alpine block reading 99%, 100%, 100% on top of that, and all three briefings
  # went out without a word of it - on a day with three near-certain wet days
  # ahead. All three also ended on the identical composed today-line, which is
  # what says none of the models wrote weather at all.
  describe "a briefing that dropped the week's rain" do
    before { allow(WeatherService).to receive(:week_outlook).and_return("rain Thu & Fri") }

    # Stamped off the service the way Familiar::BriefingFacts builds it, because
    # the repair reads the seed and not the forecast - see seed_week_outlook.
    def briefing(rounds)
      message = convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: Familiar::TodayBriefing::GREET_DIRECTIVE,
        metadata: {
          "kind"            => "familiar_invocation",
          "hidden"          => true,
          "familiar_action" => "today",
          "briefing"        => { "weather" => { "week" => WeatherService.week_outlook(user: user) } },
        }
      )
      described_class.run!(message, client: FakeFamiliarClient.new(rounds))
    end

    it "puts the flagged days on the end, behind what the model wrote" do
      briefing([{ text: "Morning! Quiet one - just the noon run." }])

      expect(reply.body).to start_with("Morning! Quiet one - just the noon run.")
      expect(reply.body).to include("Rain Thursday & Friday this week.")
    end

    it "leaves a briefing that flagged the days itself alone" do
      briefing([{ text: "Morning! Quiet one, though Thu and Fri are looking wet." }])

      expect(reply.body).not_to include("this week.")
    end

    # Prod 6235, 15 Sep: a seed flagging three days, a briefing naming two, and
    # the third silently dropped because one day used to satisfy the check for
    # all of them. See Familiar::TodayBriefing.week_said?.
    it "is not satisfied by only some of the flagged days, or by today's own odds" do
      [
        "Morning! Quiet one, though Thu is looking wet.",
        "Morning! 20% chance of rain today, otherwise quiet.",
      ].each do |said|
        briefing([{ text: said }])

        expect(reply.body).to include("Rain Thursday & Friday this week."), "satisfied by: #{said}"
      end
    end

    it "says nothing on an unremarkable week" do
      allow(WeatherService).to receive(:week_outlook).and_return(nil)
      briefing([{ text: "Morning! Quiet one." }])

      expect(reply.body).to eq("Morning! Quiet one.")
    end

    # Same trade as the figures above: the model gets told what it left out and
    # writes it in, and the append is what happens when that fails too.
    it "asks for it again rather than writing it on the end" do
      client = FakeFamiliarClient.new([
        { text: "Morning! Quiet one." },
        { text: "Morning! Quiet one, with rain Thu and Fri." },
      ])
      message = convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: Familiar::TodayBriefing::GREET_DIRECTIVE,
        metadata: {
          "kind"            => "familiar_invocation",
          "hidden"          => true,
          "familiar_action" => "today",
          "briefing"        => { "weather" => { "week" => WeatherService.week_outlook(user: user) } },
        }
      )
      described_class.run!(message, client: client)

      expect(client.calls.length).to eq(2)
      expect(reply.metadata["repairs"]).to be_blank
    end

    # Prod 6661, 21 Sep. Weather Refresh wrote the hourly cache at 14:00:06,
    # the seed was built at 14:00:07 off the old outlook, and the repair asked
    # the service again at 14:00:16 and got the new one - so one message said
    # the week twice and disagreed with itself: "rain is in the mix Tuesday and
    # Wednesday this week", then "Rain Tue, Wed & Thu, windy Sun this week."
    # The briefing fires on the hour and the refresh runs on the hour, so the
    # two reads straddle the write by construction.
    it "holds the draft to the week the seed carried, not a fresher one" do
      message = convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: Familiar::TodayBriefing::GREET_DIRECTIVE,
        metadata: {
          "kind"            => "familiar_invocation",
          "hidden"          => true,
          "familiar_action" => "today",
          "briefing"        => { "weather" => { "week" => "rain Thu & Fri" } },
        }
      )
      # The forecast ticks between the seed and the repair.
      allow(WeatherService).to receive(:week_outlook).and_return("rain Thu, Fri & Sat, windy Sun")
      rounds = [{ text: "Morning! Rain is in the mix Thu and Fri this week." }]
      described_class.run!(message, client: FakeFamiliarClient.new(rounds))

      expect(reply.body).to eq("Morning! Rain is in the mix Thu and Fri this week.")
      expect(reply.metadata["repairs"]).to be_blank
    end

    # The other direction, and the reason there is no live fallback: a week the
    # seed found calm is a week the briefing was never handed, and a repair may
    # only ever restore something it was given.
    it "puts nothing on when the seed carried no week at all" do
      message = convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: Familiar::TodayBriefing::GREET_DIRECTIVE,
        metadata: { "kind" => "familiar_invocation", "hidden" => true, "familiar_action" => "today", "briefing" => {} }
      )
      described_class.run!(message, client: FakeFamiliarClient.new([{ text: "Morning! Quiet one." }]))

      expect(reply.body).to eq("Morning! Quiet one.")
    end

    it "leaves ordinary turns alone" do
      run([{ text: "Quiet one today." }], text: "how's the week looking")

      expect(reply.body).to eq("Quiet one today.")
    end
  end

  # Prod 6661, 21 Sep: "You've got the LOC meeting at 1pm with Chelsea, then
  # Moon wreath crafts with Mary at 6pm" - both items `mine: false, owner:
  # "Chelsea"` in the seed, and he had nothing of his own that day at all. The
  # first is hers with her demoted to a guest at it, the second drops her
  # altogether. See Familiar::Oracle::Turn#unowned_items.
  describe "a briefing that handed over somebody else's day" do
    let(:partner_facts) {
      {
        "name"  => "Rocco",
        "today" => [
          {
            "id"    => 1,
            "time"  => "1:00 PM",
            "title" => "LOC meeting",
            "mine"  => false,
            "owner" => "Chelsea",
          },
          {
            "id"    => 2,
            "time"  => "6:00 PM",
            "title" => "Moon wreath crafts with Mary",
            "mine"  => false,
            "owner" => "Chelsea",
          },
        ],
      }
    }

    def briefing(rounds, facts: partner_facts)
      client  = FakeFamiliarClient.new(rounds)
      message = convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: Familiar::TodayBriefing::GREET_DIRECTIVE,
        metadata: {
          "kind"            => "familiar_invocation",
          "hidden"          => true,
          "familiar_action" => "today",
          "briefing"        => facts,
        }
      )
      described_class.run!(message, client: client)
      client
    end

    it "sends it back, naming whose each one is, rather than telling them it is theirs" do
      client = briefing([
        { text: "Hey hey! You've got the LOC meeting at 1pm with Chelsea, then Moon wreath crafts with Mary at 6pm." },
        { text: "Hey hey! Chelsea has her LOC meeting at 1pm, and her Moon wreath crafts with Mary at 6pm." },
      ])
      nudge = client.calls.last.input.select { |i| i[:role] == :developer }.pluck(:content).join("\n")

      expect(client.calls.length).to eq(2)
      expect(nudge).to include("LOC meeting", "Moon wreath crafts with Mary", "Chelsea's")
      expect(reply.body).to include("Chelsea has her LOC meeting")
    end

    # Every way a briefing has actually said it right, and none of them is the
    # order the rule asks for twice over. A check that only passed "who, what,
    # when" would send correct drafts round again.
    it "leaves a draft that says whose they are alone, however the sentence runs" do
      [
        "Hey hey! Chelsea's LOC meeting is at 1pm, and a hair trim for Chelsea at 6pm.",
        "Hey hey! At 1pm, Chelsea has the LOC meeting. At 6pm it is her Moon wreath crafts with Mary.",
      ].each do |said|
        client = briefing([{ text: said }])

        expect(client.calls.length).to eq(1), "sent back: #{said}"
      end
    end

    # The other guard owns this case: an item nobody mentioned is `unnamed_agenda`,
    # and counting it twice would put it in the nudge twice.
    it "says nothing about an item the draft never named" do
      turn = described_class.new(
        convo.messages.create!(
          user: user, direction: :outbound, state: :sent, body: Familiar::TodayBriefing::GREET_DIRECTIVE,
          metadata: {
            "kind"            => "familiar_invocation",
            "hidden"          => true,
            "familiar_action" => "today",
            "briefing"        => partner_facts,
          }
        ),
        client: FakeFamiliarClient.new([]),
      )

      expect(turn.send(:unowned_items, "Hey hey! Nice quiet one.")).to be_empty
    end

    it "leaves their own items alone" do
      mine = {
        "name"  => "Rocco",
        "today" => [{ "id" => 3, "time" => "1:00 PM", "title" => "Standup", "mine" => true }],
      }
      client = briefing([{ text: "Hey hey! You've got Standup at 1pm." }], facts: mine)

      expect(client.calls.length).to eq(1)
    end
  end

  # The third piece of the same weather rule, and the one the seed asks for
  # most literally: "Rain windows today (give these times)". Dropped by all
  # three briefings on 27 Aug, and dropped again on 28 Aug by the briefing that
  # got both of the other fallbacks right - which is what says it isn't a
  # phrasing problem.
  describe "a briefing that dropped today's rain hours" do
    before { allow(Familiar::PlungeAdvisor).to receive(:today_rain_windows).and_return(["6pm-8pm", "11pm-12am"]) }

    # A repair may only restore what the SEED carried, so the seed carries it.
    def alpine_facts
      { "today" => ["Rain in Alpine 6pm-8pm"], "week" => [] }
    end

    def briefing(rounds, alpine: alpine_facts)
      message = convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: Familiar::TodayBriefing::GREET_DIRECTIVE,
        metadata: {
          "kind" => "familiar_invocation", "hidden" => true, "familiar_action" => "today",
          "briefing" => { "alpine" => alpine },
        },
      )
      described_class.run!(message, client: FakeFamiliarClient.new(rounds))
    end

    it "puts the hours on the end, behind what the model wrote" do
      briefing([{ text: "Morning! Quiet one - just the noon run." }])

      expect(reply.body).to start_with("Morning! Quiet one - just the noon run.")
      expect(reply.body).to include("Rain in Alpine 6pm-8pm and 11pm-12am.")
    end

    # The model's own sentence is better every time - it can put the hour in a
    # line that belongs to the rest of the message.
    it "leaves a briefing that gave an hour itself alone, however the clock is spaced" do
      ["Morning! Rain moving through Alpine from 6pm.", "Morning! Alpine gets wet around 6 PM."].each do |said|
        briefing([{ text: said }])

        expect(reply.body).not_to include("Rain in Alpine 6pm-8pm")
      end
    end

    # Only the START of a window is looked for, so an end hour on its own is
    # not the sentence the rule asked for.
    it "is not satisfied by the odds without an hour" do
      briefing([{ text: "Morning! 80% chance of rain in Alpine today." }])

      expect(reply.body).to include("Rain in Alpine 6pm-8pm and 11pm-12am.")
    end

    it "says nothing on a dry day" do
      allow(Familiar::PlungeAdvisor).to receive(:today_rain_windows).and_return([])
      briefing([{ text: "Morning! Quiet one." }])

      expect(reply.body).to eq("Morning! Quiet one.")
    end

    # Same trade as the figures above: the model gets told what it left out and
    # writes it in, and the append is what happens when that fails too.
    #
    # The retry names BOTH windows, because the check is per window now - one of
    # two is a partial answer and the missing one gets appended, which is the
    # whole point of the change.
    it "asks for it again rather than writing it on the end" do
      client = FakeFamiliarClient.new([
        { text: "Morning! Quiet one." },
        { text: "Morning! Quiet one, rain in Alpine 6pm-8pm and 11pm-12am." },
      ])
      message = convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: Familiar::TodayBriefing::GREET_DIRECTIVE,
        metadata: {
          "kind" => "familiar_invocation", "hidden" => true, "familiar_action" => "today",
          "briefing" => { "alpine" => alpine_facts },
        },
      )
      described_class.run!(message, client: client)

      expect(client.calls.length).to eq(2)
      expect(reply.metadata["repairs"]).to be_blank
    end

    # Prod 7040/7041, 28 Sep: four windows handed over, three said, and the
    # sentence ran from midnight to the following afternoon so nothing read as
    # missing.
    it "appends only the window a second attempt still left out" do
      briefing([
        { text: "Morning! Quiet one." },
        { text: "Morning! Quiet one, rain in Alpine 6pm-8pm." },
      ])

      expect(reply.body).to include("Rain in Alpine 11pm-12am.")
      expect(reply.body).not_to include("6pm-8pm and 11pm-12am")
    end

    it "leaves ordinary turns alone" do
      run([{ text: "Quiet one today." }], text: "is it raining in alpine")

      expect(reply.body).to eq("Quiet one today.")
    end

    # `BriefingFacts.alpine?` is `user.me?` - for everybody else the canyon is a
    # town half an hour away whose forecast they have no reason to hear - and
    # the facts are empty on a dry day. Reading that decision off the seed
    # covers both, and it is the only thing a repair is allowed to look at.
    #
    # Prod 5503, 6 Sep: Eve's seed carried four lines of her own weather and
    # `alpine: {}`. `rain_hours_dropped?` asked PlungeAdvisor anyway, told the
    # first attempt it had dropped "today's rain hours in Alpine", and the
    # second rewrote her whole briefing around a canyon she has nothing to do
    # with. Chelsea's 5505 got the same. Only Rocco's seed had Alpine in it, and
    # his was the one that came back with no repairs at all.
    describe "a seed with no Alpine in it" do
      it "leaves the briefing alone and spends no second attempt asking for it" do
        client  = FakeFamiliarClient.new([{ text: "Morning! Quiet one." }])
        message = convo.messages.create!(
          user: user, direction: :outbound, state: :sent, body: Familiar::TodayBriefing::GREET_DIRECTIVE,
          metadata: {
            "kind" => "familiar_invocation", "hidden" => true, "familiar_action" => "today",
            "briefing" => { "alpine" => {} },
          },
        )
        described_class.run!(message, client: client)

        expect(client.calls.length).to eq(1)
        expect(reply.body).to eq("Morning! Quiet one.")
      end
    end
  end

  # Prod 6052, 12 Sep. The seed gave four Alpine days with odds - Monday 27%,
  # Wednesday 30%, Thursday 100%, Friday 77% - and the briefing returned "the
  # rest of the week there's rain odds on Monday, Wednesday, Thursday, and
  # Friday": every day, not one number, against a seed that says "Anything
  # above an ordinary day goes in with its odds". It closed on "Monday at 3:40
  # PM is Plunge with Wil at Horsetail Falls. Nice little canyon weather for
  # that one", which is Monday's 27% read as an all-clear.
  describe "a briefing that dropped the odds on Alpine's week" do
    before { allow(Familiar::PlungeAdvisor).to receive(:today_rain_windows).and_return([]) }

    # As Familiar::PlungeAdvisor.loose_rain writes them, and read off the seed -
    # there is nothing to re-forecast, so the repair cannot invent a figure.
    def alpine_facts
      {
        "today" => [],
        "week"  => [
          "Monday, rain at 27% - the forecast has no hours that far out, so the day on its own is the whole of it",
          "Thursday, rain at 100% - the forecast has no hours that far out, so the day on its own is the whole of it",
        ],
      }
    end

    def briefing(rounds, alpine: alpine_facts, week: nil)
      facts = { "alpine" => alpine }
      facts["weather"] = { "week" => week } if week
      message = convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: Familiar::TodayBriefing::GREET_DIRECTIVE,
        metadata: {
          "kind" => "familiar_invocation", "hidden" => true, "familiar_action" => "today",
          "briefing" => facts,
        },
      )
      described_class.run!(message, client: FakeFamiliarClient.new(rounds))
    end

    # A day list with the figures taken out is a complete-looking sentence, so
    # what it wants is the missing token where the claim already is - not a
    # second weather paragraph underneath saying the same days over again.
    it "writes the figures into the sentence that gave only the days, and records the repair" do
      briefing([
        { text: "Morning! Rain odds on Monday and Thursday up the canyon." },
        { text: "Morning! Rain odds on Monday and Thursday up the canyon." },
      ])

      expect(reply.body).to eq("Morning! Rain odds on Monday (27%) and Thursday (100%) up the canyon.")
      expect(reply.metadata["repairs"]).to include("alpine_week_odds")
    end

    it "puts the figures on the end when the draft never raised the days" do
      briefing([
        { text: "Morning! Quiet one." },
        { text: "Morning! Quiet one." },
      ])

      expect(reply.body).to end_with("In Alpine, Monday rain at 27% and Thursday rain at 100%.")
    end

    # The home forecast and the canyon's flag the same storm most weeks, and a
    # canyon figure inside a sentence about home is a wrong fact where a
    # duplicated one used to be.
    it "appends rather than writing in when the home week flagged the day too" do
      said = "Morning! Rain odds on Monday and Thursday this week."
      briefing([{ text: said }, { text: said }], week: "rain Mon")

      expect(reply.body).to eq(
        "Morning! Rain odds on Monday and Thursday (100%) this week.\n\nIn Alpine, Monday rain at 27%.",
      )
    end

    it "names only the day whose figure went missing" do
      briefing([
        { text: "Morning! Alpine is 27% Monday and wet again later in the week." },
        { text: "Morning! Alpine is 27% Monday and wet again later in the week." },
      ])

      expect(reply.body).to include("In Alpine, Thursday rain at 100%.")
      expect(reply.body).not_to include("27% and Thursday")
    end

    it "leaves a briefing that gave every figure alone" do
      briefing([{ text: "Morning! Alpine sits at 27% Monday and a flat 100% Thursday." }])

      expect(reply.body).to eq("Morning! Alpine sits at 27% Monday and a flat 100% Thursday.")
    end

    it "says nothing about a week the seed never carried" do
      briefing([{ text: "Morning! Quiet one." }], alpine: { "today" => [], "week" => [] })

      expect(reply.body).to eq("Morning! Quiet one.")
    end

    # Same trade as the three weather repairs above it: the model gets told what
    # it left out and writes it in, and the append is what happens when that
    # fails too.
    it "asks for it again rather than writing it on the end" do
      client = FakeFamiliarClient.new([
        { text: "Morning! Rain odds on Monday and Thursday up the canyon." },
        { text: "Morning! Alpine is 27% Monday, and Thursday is a flat 100%." },
      ])
      message = convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: Familiar::TodayBriefing::GREET_DIRECTIVE,
        metadata: {
          "kind" => "familiar_invocation", "hidden" => true, "familiar_action" => "today",
          "briefing" => { "alpine" => alpine_facts },
        },
      )
      described_class.run!(message, client: client)

      nudges = client.calls.last.input.select { |i| i[:role] == :developer }.pluck(:content).join("\n")

      expect(client.calls.length).to eq(2)
      expect(nudges).to include("the rain odds on Alpine's week")
      expect(reply.metadata["repairs"]).to be_blank
    end

    it "leaves ordinary turns alone" do
      run([{ text: "Quiet one today." }], text: "what are the odds in alpine this week")

      expect(reply.body).to eq("Quiet one today.")
    end
  end

  # Prod 4790, 27 Aug. The seed said "currently 70°F ... today high 93°F / low
  # 69°F" and the briefing said "High of 93°F today, low of 70°F" - it printed
  # the CURRENT temperature as the low, which is the one confusion three
  # figures sitting together invite. The fallback above only fires when there
  # is no temperature in the body at all, so a right-shaped line with a wrong
  # number walked straight through it.
  describe "a briefing that gave the wrong figure" do
    let(:figures) { { high: 93, low: 69, rain: 56, notable: "rain" } }

    before { allow(WeatherService).to receive(:today_figures).and_return(figures) }

    def briefing(text)
      message = convo.messages.create!(
        user: user, direction: :outbound, state: :sent,
        body: "#{Familiar::TodayBriefing::WEATHER_DIRECTIVE}\n#{Familiar::TodayBriefing::GREET_DIRECTIVE}",
        metadata: { "kind" => "familiar_invocation", "hidden" => true, "familiar_action" => "today" }
      )
      described_class.run!(message, client: FakeFamiliarClient.new([{ text: text }]))
    end

    # In place, never a second line. Two sets of figures disagreeing with each
    # other is worse than the one that was wrong.
    it "corrects a wrong low or high in place" do
      [
        "Morning! High of 93°F today, low of 70°F.",
        "Morning! High of 88°F today, low of 69°F.",
      ].each do |said|
        briefing(said)

        expect(reply.body).to eq("Morning! High of 93°F today, low of 69°F.")
      end
    end

    it "leaves a correct line completely alone" do
      briefing("Morning! High of 93°F today, low of 69°F. Just the noon run.")

      expect(reply.body).to eq("Morning! High of 93°F today, low of 69°F. Just the noon run.")
    end

    it "handles the phrasings a person writes it in" do
      briefing("Morning! Topping out at 93, with a low around 70 tonight.")

      expect(reply.body).to eq("Morning! Topping out at 93, with a low around 69 tonight.")
    end

    # A BAND, not the day's low. Rewriting this to "low 69s" turns a true
    # sentence into a broken one, which is the one way this repair could cost
    # more than the miss it fixes.
    it "does not touch a range like the low 70s" do
      briefing("Morning! High of 93°F, sitting in the low 70s until the afternoon.")

      expect(reply.body).to include("the low 70s until the afternoon")
      expect(reply.body).not_to include("low 69s")
    end

    it "leaves a temperature that isn't a high or a low alone" do
      briefing("Morning! It's 70°F out there right now. High of 93°F today, low of 69°F.")

      expect(reply.body).to include("It's 70°F out there right now")
    end

    it "leaves ordinary turns alone" do
      run([{ text: "High of 70 today." }], text: "what's the weather")

      expect(reply.body).to eq("High of 70 today.")
    end

    # Prod 5694/5695, 9 Sep. The seed handed over "High 81°F, low 54°F", the
    # briefing faithfully wrote 54, and it went out saying 55 with
    # `repairs: ["temperatures"]` on it. The repair was reading
    # WeatherService.today_figures a SECOND time, minutes after the read the
    # seed was built from, and the forecast had ticked a degree in between.
    #
    # It is the only day that week where the seed and the briefing disagree,
    # and it is the only one that ran this repair. A repair whose job is
    # holding the draft to its seed cannot also be a fresh source of figures.
    context "when the seed carried the figures itself" do
      def seeded_briefing(text, weather:)
        message = convo.messages.create!(
          user: user, direction: :outbound, state: :sent,
          body: "#{Familiar::TodayBriefing::WEATHER_DIRECTIVE}\n#{Familiar::TodayBriefing::GREET_DIRECTIVE}",
          metadata: {
            "kind" => "familiar_invocation", "hidden" => true, "familiar_action" => "today",
            "briefing" => { "weather" => weather },
          }
        )
        described_class.run!(message, client: FakeFamiliarClient.new([{ text: text }]))
      end

      it "holds the draft to the seed, not to a fresher forecast" do
        seeded_briefing("Morning! High of 81°F, low of 54°F.", weather: { "high" => 81, "low" => 54 })

        expect(reply.body).to eq("Morning! High of 81°F, low of 54°F.")
      end

      it "still corrects a figure the seed disagrees with" do
        seeded_briefing("Morning! High of 81°F, low of 70°F.", weather: { "high" => 81, "low" => 54 })

        expect(reply.body).to eq("Morning! High of 81°F, low of 54°F.")
      end

      # Past mid-afternoon Familiar::BriefingFacts drops the figures and keeps the
      # week, so `weather` can be present with nothing in it to correct from.
      # The week it DID carry is a fact the draft dropped, and comes back on
      # the end behind the corrected figures.
      it "falls back to the forecast when the seed carried no figures" do
        seeded_briefing("Morning! High of 93°F today, low of 70°F.", weather: { "week" => "rain Fri" })

        expect(reply.body).to start_with("Morning! High of 93°F today, low of 69°F.")
        expect(reply.body).to include("Rain Friday this week.")
      end
    end

    context "when the forecast goes under it as a table" do
      # The briefing's day starts at 4am local; before then the first row is
      # still yesterday's and isn't labelled Today.
      around { |example| travel_to(Time.utc(2026, 9, 16, 18, 0)) { example.run } }

      # Their today, which is not the server's after their evening.
      let(:today) { Time.current.in_time_zone(user.timezone).to_date }
      let(:forecast) {
        [
          {
            "date"    => today.iso8601,
            "high"    => 65,
            "low"     => 41,
            "rain"    => 60,
            "sky"     => "Rain",
            "notable" => "rain",
            "alpine"  => "1-3pm",
          },
          { "date" => today.tomorrow.iso8601, "high" => 58, "low" => 40, "rain" => 0, "sky" => "Clear" },
        ]
      }

      def tabled_briefing(text)
        message = convo.messages.create!(
          user: user, direction: :outbound, state: :sent, body: Familiar::TodayBriefing::GREET_DIRECTIVE,
          metadata: {
            "kind"            => "familiar_invocation",
            "hidden"          => true,
            "familiar_action" => "today",
            "briefing"        => {
              "weather"  => { "high" => 65, "low" => 41, "notable" => "rain", "week" => "rain Wed & Fri" },
              "alpine"   => { "today" => ["Rain in Alpine 1-3pm"], "week" => ["Wednesday, rain at 80%"] },
              "forecast" => forecast,
            },
          }
        )
        described_class.run!(message, client: FakeFamiliarClient.new([{ text: text }]))
      end

      it "puts the table last and staples none of the week back on" do
        tabled_briefing("Morning! Bluestaq at 9:30.")

        expect(reply.body).to start_with("Morning! Bluestaq at 9:30.\n\n| | Home | Alpine |")
        expect(reply.body).to include("| Today | 🌧️ 65°/41° · 60% | 1-3pm |")
        expect(reply.body).not_to include("this week", "In Alpine")
        expect(Array(reply.metadata["repairs"])).not_to include("week_weather", "rain_hours", "alpine_week_odds", "weather")
      end

      it "is taken back out before the model sees the reply again" do
        tabled_briefing("Morning! Bluestaq at 9:30.")
        later    = convo.messages.create!(user: user, direction: :outbound, state: :sent, body: "thanks!")
        replayed = Familiar::Oracle::History.build(convo, upto: later).map { |item| item[:content].to_s }.join

        expect(replayed).to include("Bluestaq at 9:30")
        expect(replayed).not_to include("| Home |")
      end
    end
  end

  # Prod 4684, 08:00: "Nothing showing up as due on chores right now." The seed
  # is explicit - "If the list is empty, default to leaving the subject out
  # entirely: no count, no note that nothing is sitting there" - and the report
  # the morning before had already quoted the same sentence off the morning
  # before that. Telling them the list is empty still makes the list the subject
  # of a sentence, and an empty one has nothing in it to be worth one.
  describe "a briefing that raised chores in order to say there were none" do
    # Read off the seed, which is where the day now arrives (Familiar::BriefingFacts).
    def briefing(text, jobs: [])
      message = convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: Familiar::TodayBriefing::GREET_DIRECTIVE,
        metadata: {
          "kind"            => "familiar_invocation",
          "hidden"          => true,
          "familiar_action" => "today",
          "briefing"        => { "jobs" => jobs },
        }
      )
      described_class.run!(message, client: FakeFamiliarClient.new([{ text: text }]))
    end

    it "drops the sentence" do
      briefing("Morning! Serenity at 11:20. Nothing showing up as due on chores right now.")

      expect(reply.body).to eq("Morning! Serenity at 11:20.")
    end

    it "keeps the paragraph break after it" do
      briefing("Morning! Serenity at 11:20. Nothing on chores right now.\n\nHigh of 91°F today.")

      expect(reply.body).to eq("Morning! Serenity at 11:20.\n\nHigh of 91°F today.")
    end

    # The hello fallback then puts an opener on what's left, which is the right
    # outcome: what it dropped was the first sentence.
    it "drops it when it opens the message" do
      briefing("No chores due today. Serenity at 11:20 over in Lehi.")

      expect(reply.body).to include("Serenity at 11:20 over in Lehi.")
      expect(reply.body).not_to include("No chores due today")
    end

    # A sentence that joins the absence to something else HAS that something
    # else in it, and losing a real item is worse than leaving a note in.
    it "leaves a sentence carrying anything else alone" do
      briefing("Morning! Nothing on chores and the bins go out tonight.")

      expect(reply.body).to eq("Morning! Nothing on chores and the bins go out tonight.")
    end

    it "leaves a chore it actually named alone" do
      briefing("Morning! Refill Kitty Food is the one chore sitting there today.")

      expect(reply.body).to eq("Morning! Refill Kitty Food is the one chore sitting there today.")
    end

    # The count is only a non-fact when the list really was empty. A briefing
    # for someone with chores on it must never lose a true one.
    it "leaves it alone when the list wasn't empty" do
      briefing("Morning! Nothing showing up as due on chores right now.", jobs: [{ name: "Wipe Mirror" }])

      expect(reply.body).to include("Nothing showing up as due on chores")
    end

    it "leaves ordinary turns alone" do
      run([{ text: "Nothing on chores right now." }], text: "anything due?")

      expect(reply.body).to eq("Nothing on chores right now.")
    end
  end

  # Prod 3229 again, the other half: the same sentence twice in one bubble.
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

    it "falls back to an honest body when there is no prose and nothing survived" do
      run([{ text: "", tool_calls: [{ name: :not_a_real_talent, arguments: {} }] }])

      expect(reply.body).to eq(described_class::FALLBACK_BODY)
    end
  end

  describe "the request it builds" do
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

    # The face is Familiar::Sentiment's now, so none of it is offered: no talent to
    # set one, no marker protocol, and not even which face is currently on.
    it "offers get_context, the silent and read talents, and the proposal registry, and nothing about the face" do
      client = run([{ text: "ok" }])

      names = client.calls.first.tools.pluck(:name)
      expect(names).to include(:get_context, :add_note, :remember, :complete_chore, :log_event, :view_image)
      expect(names).not_to include(:set_mood)
      expect(client.calls.first.instructions).not_to include("[[mood:", "pet_expression", "[[propose:")
    end

    # Prod 6502, 17 Sep: an Aura Frames application-confirmation seed - say one
    # sentence, then log the beat - called `complete_chore` for "Puppy Down",
    # credited it to Chelsea, who had not done it, and never logged the beat it
    # was sent for. Nothing in that seed mentions chores; it had forty talents and
    # a "Who did: Puppy Down?" form in the transcript from an hour before.
    describe "a seed that names the talents it came for" do
      def seeded(rounds, talents)
        message = convo.messages.create!(
          user: user, direction: :outbound, state: :sent, body: "Job mail just arrived.",
          metadata: {
            "kind" => "familiar_invocation", "hidden" => true, "source" => "job_mail_watcher",
            "seed_call" => "add_job_note", "seed_talents" => talents,
          },
        )
        client = FakeFamiliarClient.new(rounds)
        described_class.run!(message, client: client)
        client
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
        message = convo.messages.create!(
          user: user, direction: :outbound, state: :sent, body: "Check in on it.",
          metadata: { "kind" => "familiar_invocation", "hidden" => true, "source" => "check_in" },
        )
        client = FakeFamiliarClient.new([{ text: "How's the eye?" }])
        described_class.run!(message, client: client)

        expect(client.calls.first.tools.pluck(:name)).to include(:complete_chore, :get_context)
      end
    end
  end

  # An image's pixels are sent once, on the turn it arrives, and every replay
  # after that is just its filename - so view_image is the only way back to a
  # picture. A function_call_output is a STRING and can't carry one, which is
  # why the talent stages a user item for Turn to splice in behind the output.
  describe "a client that sends every talent up front" do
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
    # Deliberately not a completion claim - "Done." on its own is retracted now,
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
  # answered, or an action turn produces an empty bubble. This was the bug that
  # made 13 of 16 eval scenarios come back with no prose.
  describe "giving the model a turn to speak after it calls a tool" do
    it "answers a silent tool call so a housekeeping-only turn still says something" do
      # "today was genuinely rough" used to spend its whole turn on housekeeping
      # and return an empty bubble, which is the worst possible moment for one.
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
  # in hand. Prose used to ride on the call itself to save the second request,
  # but that meant writing the words BEFORE knowing whether the thing resolved.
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

  # The whole point of paying for the second call: the model learns what the talent
  # actually resolved to BEFORE it writes a word. A chore name matching nothing
  # used to be dropped in silence under prose that had already claimed credit.
  # An answering talent settles INSIDE the turn. These used to be ordinary
  # level-1 talents, which meant they executed after the reply was already written
  # and fed their findings into a whole second turn — so on the turn that
  # mattered the model held only "Ran immediately. Speak about it as done." and
  # no data. It filled the gap with a guess. Prod 2710: "No print record for
  # `game_tray-vase` either", followed four seconds later by prod 2712: "Found
  # it."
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
  # and all of it used to sit behind one "…". These lines go in its place.
  describe "saying what it's doing while it does it" do
    def broadcasts
      captured = []
      allow(MonitorChannel).to receive(:broadcast_to) { |_user, payload| captured << payload }
      yield
      captured.filter_map { |p| p.dig(:data, :message, :metadata, "steps") }
    end

    # `fake!` because the suite runs Sidekiq inline and a real five-minute
    # countdown has TimerFireWorker reschedule itself forever. `minutes` used to
    # be an undeclared arg that fell through to a one-second timer, which is why
    # this passed before set_timer learned to read it.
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

    # "just got back from a walk with the puppy" reliably produced complete_chore
    # with `at: "now"` and then again a round later with `at: null`. Both resolve
    # to the same chore, complete_chore is level 2 so both execute on arrival,
    # and one walk quietly earned two completions.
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
    def seed_says(text)
      convo.messages.create!(
        user: user, direction: :outbound, state: :sent, body: text,
        metadata: { "kind" => "familiar_invocation", "hidden" => true, "source" => "lookout" }
      )
    end

    def fires(text, rounds)
      client = FakeFamiliarClient.new(rounds)
      described_class.run!(seed_says(text), client: client)
      client
    end

    it "marks the reply self-initiated" do
      fires("[nothing was said to you] put your Loops away", [{ text: "Loops away, friend." }])

      expect(reply.metadata["self_initiated"]).to be(true)
    end

    it "leaves the flag off an ordinary reply rather than stamping every one" do
      run([{ text: "Not much on my end." }])

      expect(reply.metadata).not_to have_key("self_initiated")
    end

    # Prod 1319. The same deploy lookout tripped twice 45 minutes apart, and the
    # model found its own announcement of the first one in history and decided
    # the second was a duplicate. That reply was the push notification, so the
    # deploy it fired for was never mentioned to anyone.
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
      acting = rooms.map { |room|
        { text: "", tool_calls: [{ name: :log_event, arguments: { "name" => room } }] }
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

    it "takes no extra round when the turn ends on its own" do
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

    it "opens the talents the question was asked over" do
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

require "rails_helper"
require_relative "turn_helpers"

RSpec.describe Familiar::Oracle::Turn do
  include_context "a Familiar turn"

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

  # A hard check rather than prompt guidance: claiming an action happened when
  # nothing ran is the worst failure for something whose job is keeping a
  # record, because nothing signals that it went wrong.
  describe "retracting a completion claim nothing backs up" do
    # Subject here is what happens AFTER a call is built, so let every call
    # resolve cleanly and let each example stub what ProposalBuilder made of it.
    # Resolution failing has its own coverage further down.
    before { allow(described_class).to receive(:resolve_call).and_return([{ status: "proposed" }, nil]) }

    it "retracts a timer claim made with no tool call at all" do
      run([{ text: "Kk! Timer's set for 5 minutes." }])

      expect(reply.body).to eq(described_class::SILENT_BODY)
      expect(reply.metadata["retracted_claim"]).to be(true)
    end

    # A day's record read back has its own words in it ("logged"), and those
    # are about the record, not about this turn.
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

    # A picture is the one claim nobody can check by looking: a missing image
    # reads as one still loading.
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
    # (A relay claim like "I sent that over to Chelsea" is caught by the relay
    # arm.)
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

    # Familiar is told to name the record rather than say "it", so a claim that
    # names one is the house style and has to be caught as well.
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

    # The `[you passed this along to ...]` attribution is how History frames a
    # bridged message for the model. Written out in a reply, it is a relay
    # described rather than made.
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

    # A sentence saying a proposed row is already handled is the reason nobody
    # looks at its checkbox, so a pending row changes the correction rather than
    # excusing the claim.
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

      # On a turn Familiar started, the correction is the notification, so it has
      # to say what the card is about.
      describe "on a turn Familiar started itself" do
        let(:action) {
          instance_double(
            ConversationAction,
            buttons: [{ "status" => "pending", "label" => "💼 Cancelled — Reserv", "sublabel" => "We're sorry" }],
          )
        }

        def seeded(rounds)
          answer(seed_says("Job mail just arrived.", source: :job_mail), rounds)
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

    # The :commanded arm reads the request, and "can you send me" is an
    # imperative - but when the reply is the delivery there was never a call to
    # miss.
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

    # `remember` and `forget` write without proposing anything, so they report
    # whether they did for the claim check to see.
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

    # Claims about the call itself ("I did try now", "it came back clean")
    # rather than about a record.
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
      # sentence is misreading rather than what backs it.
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

    # The mirror: a reply denying work that did land leaves them believing a
    # correct record is broken, and it reads as honesty rather than a failure.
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

      it "corrects a reply saying it hasn't changed anything" do
        allow(Familiar::ProposalBuilder).to receive(:create)
          .and_return(action: card("executed", "executed", "executed"), auto_ran: false)

        run([
          { tool_calls: [{ name: :edit_inventory_item, arguments: { "item" => "#FBTP", "name" => "Pizza" } }] },
          { text: "That spell won't do this one.\n\nI haven't changed anything. Should I go ahead?" },
        ])

        expect(reply.body).to include("Row 1, Row 2, and Row 3")
        expect(reply.metadata["corrected_denial"]).to be(true)
      end

      it "leaves a reply alone that says it hasn't touched one particular thing" do
        allow(Familiar::ProposalBuilder).to receive(:create)
          .and_return(action: card("executed"), auto_ran: false)
        text = "I haven't touched TODO, and the box is filed."

        run([
          { tool_calls: [{ name: :edit_inventory_item, arguments: { "item" => "#FBTP", "name" => "Pizza" } }] },
          { text: text },
        ])

        expect(reply.body).to eq(text)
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
      # reporting a failure, and that reply is correct.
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

    # A claim with nothing behind it buys one corrective round before it is
    # retracted: the model is likelier to have skipped the call than to have
    # meant the claim. `input` is the model's whole context - `store: false`, no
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

    # The claim is looked for anywhere in the reply, not only at its start.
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

    # The corrective round appends to the failed round trips and reasons on
    # from the wreckage, while a turn the person starts is built fresh from the
    # thread and never sees any of it. So the second attempt is a fresh build
    # too, and it happens without asking whether to try again.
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

      # The retry judges the words that will ship, after the scrubbers, the same
      # as the retraction does. A question mark on a line a scrubber removes must
      # not stand the retry down only for the retraction to fire anyway.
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

    # A reply that is only a lead-in ("Here's what you've got.") points at
    # output that was never drawn.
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

    # Taking a thing away is the claim nobody notices has failed: an unwanted
    # reminder that keeps arriving reads as the system working normally.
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
    # runs, so this is what catches a claim riding on another call's receipt.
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

      # The ritual's cast IS the call: nothing else is going to be made, so
      # flagging it talks the reply out of something that happened.
      it "leaves it alone when a ritual ran the automation it names" do
        user.rituals.create!(
          name:     "quiet until",
          steps:    [Ritual.step(:cast_spell, { name: "Whisper Quiet For", or_until: "{{time}}" })],
          metadata: { inputs: [:time] },
        )

        client = run([
          { tool_calls: [{ name: :run_ritual, arguments: { "name" => "quiet until", "inputs" => "2pm" } }] },
          { text: "Whisper quiet is on until 2pm." },
        ])

        expect(reply.body).to eq("Whisper quiet is on until 2pm.")
        expect(client.calls.length).to eq(2)
      end
    end

    # A correction is where a claim is most likely to be written instead of
    # made: the person has just said what's wrong, and agreeing is the obvious
    # reply.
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

    describe "skipping the next one, with nothing run" do
      it "retracts a skip that was only said" do
        said = "Right, skipped her next nap. The timing after that one stays on the clock."
        run([{ text: said }], text: "Let's skip the next nap")

        expect(reply.metadata["retracted_claim"]).to be(true)
      end

      it "leaves a bare \"skip that\" alone" do
        run([{ text: "Sure - it's sunny and 70." }], text: "skip that, what's the weather?")

        expect(reply.metadata["retracted_claim"]).to be_nil
      end
    end

    # A request that opens on a schedule clause is still an order, and "those
    # three" is still a claim.
    describe "a multi-item add that never ran" do
      it "reads the command through a leading schedule clause" do
        run(
          [{ text: "Sounds good, that's handled." }],
          text: "Every night at 9pm, can you add these items to that list:\nOne\nTwo\nThree",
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

    # A question about how things stand is answered by reporting them.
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

  # The reply's own words cannot settle this one: "Kk! TV's off." is also the
  # right answer to "is the TV on?", where nothing should run. What tells them
  # apart is the request: an imperative orders a thing to happen; a question
  # doesn't.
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

    # The shortest way to say a house command has no verb: the device and the state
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

  # Asking to SEE what a camera has, and getting told it can't be pulled up.
  #
  # The line is NOT the tense. "When was the last time somebody was at the door?"
  # is answered by the time of the last alert; what needs a camera is a request
  # for the PICTURE, or for "who" (a face only comes off a frame), or for what's
  # out there right now.
  describe "a camera question that called nothing" do
    let!(:last_seen) {
      Spell.create!(
        user:             user,
        name:             "Camera Last Seen",
        attunement:       'sigil("Camera" TAB ["doorbell" "driveway"]("doorbell") BR "Event" TAB ["person"])::String',
        code:             "// noop",
        enabled:          true,
        familiar_enabled: true,
        description:      "Reports the last thing a camera saw",
      )
    }

    # The reply, which is created up front and updated in place — so it's the
    # FIRST inbound row, not the last. A turn that calls a tool also files a
    # "Called X" receipt chip behind it.
    def reply
      convo.messages.where(direction: :inbound).order(:id).first
    end

    def nudge_sent(client)
      return nil if client.calls.length < 2

      client.calls[1].input.last[:content]
    end

    def nudged?(client)
      nudge_sent(client).to_s.include?("They asked to SEE something")
    end

    def nudged_on?(question)
      nudged?(run([{ text: "Hm, I can't pull that up from here." }, { text: "ok" }], text: question))
    end

    it "sends a request for the picture, a who, or a look right now back to look", :aggregate_failures do
      [
        "Can you show me the last person that came to the door?",
        "Show me the last person who was at the door",
        "Show me the last person that rang the doorbell",
        "Who was at the door yesterday morning?",
        "Who rang the doorbell?",
        "Pull up the driveway camera",
        "Send me a picture of the front door",
        "What's going on in the backyard?",
        "What’s happening out on the porch?",
        "Anything going on in the driveway?",
        "Take a look at the backyard for me",
        "Check the driveway",
        "What do you see on the porch?",
      ].each { |question| expect(nudged_on?(question)).to be(true), question }
    end

    # The nouns carry the "right now" arm - the verbs match half of everything.
    # A question about WHEN is answered by the time it happened.
    it "leaves questions about when, and about things that aren't cameras, alone", :aggregate_failures do
      [
        "What's going on with the garage door?",
        "Check the laundry when you get a sec",
        "What's happening today?",
        "When was the last time somebody was at the door?",
        "When was the last time somebody came to the door?",
        "What about just saw a person?",
        "Has anyone been to the door today?",
        "Did the doorbell ring while I was out?",
        "Let me know the next time somebody comes to the door",
        "Add doorbell batteries to the shopping list",
      ].each { |question| expect(nudged_on?(question)).to be(false), question }
    end

    # A refusal is exempted from the false-claim guard on purpose (DENIAL_RX), so
    # this needs its own arm.
    it "catches the refusal shape, names the sigil, and keeps the answer from the retry" do
      client = run(
        [
          { text: "Hm, I can't show the person itself from here." },
          { tool_calls: [{ name: :cast_sigil, arguments: { "name" => "Camera Last Seen" } }] },
          { text: "Someone came by at 3:30 this afternoon." },
        ],
        text: "Show me the last person that rang the doorbell",
      )

      expect(nudged?(client)).to be(true)
      expect(nudge_sent(client)).to include("Camera Last Seen")
      expect(reply.body).to eq("Someone came by at 3:30 this afternoon.")
    end

    describe "what it must leave alone" do
      it "says nothing when a camera sigil did run" do
        client = run(
          [
            { tool_calls: [{ name: :cast_sigil, arguments: { "name" => "Camera Snapshot" } }] },
            { text: "Posted a live doorbell frame." },
          ],
          text: "Show me the last person that rang the doorbell",
        )

        expect(nudged?(client)).to be(false)
      end

      # A cast that wants its result back runs inside the turn and proposes
      # nothing, so only knowing the camera was already used keeps it from
      # being sent back for a second frame.
      it "doesn't send it back to look again after a camera cast it waited on" do
        client = run(
          [
            {
              tool_calls: [
                {
                  name:      :cast_spell,
                  arguments: { "name" => "Camera Last Seen", "expect_result" => true },
                },
              ],
            },
            { text: "Here's the doorbell frame." },
            { text: "Here's the doorbell frame again." },
          ],
          text: "Show me the last person that rang the doorbell",
        )

        sent = client.calls.map { |call| call.input.last[:content].to_s }
        expect(sent.grep(/They asked to SEE something/)).to be_empty
      end

      it "leaves a self-initiated notification alone" do
        seed = convo.messages.create!(
          user:      user,
          direction: :outbound,
          state:     :sent,
          body:      "[nothing was said to you - this fired on its own] 🔔 Someone's at the doorbell.",
          metadata:  { "self_initiated" => true },
        )
        client = answer(seed, [{ text: "🔔 Someone's at the doorbell." }, { text: "ok" }])

        expect(nudged?(client)).to be(false)
      end

      # Pointing at a sigil that isn't offered would be telling it to invent a
      # name, so no camera sigil (or an opted-out one) means no nudge.
      it "stays quiet when this person has no familiar-enabled camera sigil" do
        last_seen.update!(familiar_enabled: false)
        expect(nudged_on?("Show me the last person that rang the doorbell")).to be(false)

        last_seen.destroy!
        expect(nudged_on?("Show me the last person that rang the doorbell")).to be(false)
      end
    end
  end

  # A reply that writes a tool call's arguments as text instead of calling it:
  # the arguments come off what the person reads, and the model is sent back
  # once for the real call.
  describe "a tool call written out as text" do
    describe "spotting it" do
      def leaked?(text)
        Familiar::Oracle::Turn::TOOL_CALL_LEAK_RX.match?(text)
      end

      # The shape is read rather than the sentence: the model can write the claim
      # any way it likes and the arguments still look like arguments.
      it "catches an arguments object however it is laid out" do
        expect(leaked?("{\"name\":\"Puppy Window mode\"}\n\n*boing* Puppy Window mode’s on.")).to be(true)
        expect(leaked?("Sure!\n{\"chore\": \"Laundry\", \"count\": 2}\nDone.")).to be(true)
        expect(leaked?("{\n  \"name\": \"HASS Blinds\",\n  \"position\": 20\n}\nOpening it.")).to be(true)
        expect(leaked?("{\"name\":\"Transaction\",\"data\":{\"action\":\"add\"}}")).to be(true)
      end

      it "leaves ordinary replies alone" do
        expect(leaked?("Laundry’s counted - that's three today.")).to be(false)
        expect(leaked?("Puppy Window mode’s on.")).to be(false)
        expect(leaked?("Set {this} aside for now?")).to be(false)
        expect(leaked?("")).to be(false)
      end
    end

    describe "what the person reads" do
      # An arguments object is not something anybody reads, so it comes off
      # whatever else happens.
      it "never shows the arguments, even when the second round leaks them too" do
        run(
          [
            { text: "{\"name\":\"Puppy Window mode\"}\n\n*boing* Puppy Window mode’s on." },
            { text: "{\"name\":\"Puppy Window mode\"}\n\nOn it." },
          ],
          text: "puppy mode",
        )

        expect(reply.body).not_to include("{")
        expect(reply.body).to eq("On it.")
      end

      # He asks Familiar about his own system, so a fenced example of an attunement's
      # data is a real answer. Scrubbing that would be the fix costing more than
      # the fault.
      it "leaves a fenced example where it is" do
        run(
          [{ text: "Send it like this:\n\n```json\n{\"name\":\"Laundry Button\"}\n```" }],
          text: "what shape does that data go in?",
        )

        expect(reply.body).to include("{\"name\":\"Laundry Button\"}")
      end
    end

    describe "getting the call made" do
      let!(:chore) { FactoryBot.create(:chore, name: "Laundry", created_by_user: user) }

      # The leak nudge comes ahead of the arm that reads the claim, since only the
      # leak holds evidence of what the model was trying to do.
      it "spends a corrective round and comes back with the call" do
        client = run(
          [
            { text: "{\"chore\":\"Laundry\"}\n\nI've logged that for you." },
            { tool_calls: [{ name: :complete_chore, arguments: { "chore" => "Laundry" } }] },
            { text: "Counted it." },
          ],
          text: "log laundry",
        )

        nudged = client.calls.map { |call| call.input.last }.select { |item| item[:role] == :developer }
        expect(nudged.pluck(:content)).to eq([Familiar::Oracle::Turn::LEAKED_CALL_NUDGE])
        expect(reply.body).to eq("Counted it.")
      end
    end
  end

  # When someone disputes that an action happened, only `recent_actions` can
  # settle it, so a reply written without reading it gets one corrective round.
  describe "a disputed action" do
    def dispute_nudges(client)
      last_items = client.calls.map { |call| call.input.last }
      last_items.select { |item| item[:role] == :developer }.pluck(:content)
    end

    describe "recognizing the dispute" do
      def disputes?(text)
        Familiar::Oracle::Turn::DISPUTED_ACTION_RX.match?(text)
      end

      it "catches denials, corrections (determiner or not) and accusations" do
        [
          "Oh you didn’t do anything",
          "That's not correct. That's the laundry button being pressed.",
          "You just copied what you said before without actually running the task.",
          "I don't think you actually moved it to home. I think that's a lie.",
          "That's not the correct company.",
          "that's not the right one",
          "That's not a correct reading of it",
          "that's not my right address",
          "you never sent it",
          "did you actually do that?",
          "nothing happened",
          "you're lying",
        ].each { |text| expect(disputes?(text)).to be(true), text }
      end

      # A false fire costs one corrective round, so this list is about staying out
      # of the way of ordinary conversation rather than about precision.
      it "leaves alone messages that dispute nothing" do
        [
          "that's not the one I meant, I wanted the other list",
          "I didn't do the dishes yet",
          "thanks, that's right",
          "can you tell me what happened?",
        ].each { |text| expect(disputes?(text)).to be(false), text }
      end
    end

    describe "a reply written without looking" do
      let(:disputed) { "I don't think you actually moved it to home. I think that's a lie." }

      it "gets a corrective round telling it to read recent_actions" do
        client = run(
          [
            { text: "Ahh, yep. You’re right - it’s already in home, so there wasn’t anything to move." },
            { tool_calls: [{ name: :get_context, arguments: { "sections" => ["recent_actions"] } }] },
            { text: "I did move it - it went from Work to Home at 6:03 PM." },
          ],
          text: disputed,
        )

        expect(dispute_nudges(client)).to eq([Familiar::Oracle::Turn::CHECK_ACTIONS_NUDGE])
        expect(reply.body).to eq("I did move it - it went from Work to Home at 6:03 PM.")
      end

      # The nudge fires ahead of the arms that read the REPLY, because a confident
      # "I did" and a meek "you're right" are the same failure when neither looked.
      it "fires on an argument as readily as on a capitulation" do
        client = run(
          [
            { text: "Ahh, nope, I did." },
            { tool_calls: [{ name: :get_context, arguments: { "sections" => ["recent_actions"] } }] },
            { text: "You’re right, that didn’t go through. Doing it now." },
          ],
          text: "Oh you didn’t do anything",
        )

        expect(dispute_nudges(client)).to eq([Familiar::Oracle::Turn::CHECK_ACTIONS_NUDGE])
      end

      it "spends only the one round on it" do
        client = run(
          [
            { text: "Ahh, yep. You’re right." },
            { text: "Ahh, yep. You’re right." },
            { text: "Ahh, yep. You’re right." },
          ],
          text: disputed,
        )

        expect(dispute_nudges(client).count(Familiar::Oracle::Turn::CHECK_ACTIONS_NUDGE)).to eq(1)
      end
    end

    describe "a reply that already looked" do
      it "is left alone" do
        client = run(
          [
            { tool_calls: [{ name: :get_context, arguments: { "sections" => ["recent_actions"] } }] },
            { text: "It’s not on the list, so it didn’t happen. Doing it now." },
          ],
          text: "I don't think you actually moved it to home.",
        )

        expect(dispute_nudges(client)).to be_empty
      end

      # `sections: null` is get_context's "everything", which includes it.
      it "counts a whole-context fetch as having looked" do
        client = run(
          [
            { tool_calls: [{ name: :get_context, arguments: { "sections" => nil } }] },
            { text: "It’s not on the list, so it didn’t happen." },
          ],
          text: "you didn't do it",
        )

        expect(dispute_nudges(client)).to be_empty
      end

      it "does not count a fetch of some other section" do
        client = run(
          [
            { tool_calls: [{ name: :get_context, arguments: { "sections" => ["chores_all"] } }] },
            { text: "Ahh, yep. You’re right." },
            { text: "Ahh, yep. You’re right." },
          ],
          text: "you didn't do it",
        )

        expect(dispute_nudges(client)).to eq([Familiar::Oracle::Turn::CHECK_ACTIONS_NUDGE])
      end
    end

    # The nudge asks for a completion sentence about an EARLIER turn, and the
    # retraction guard reads every completion sentence as a claim about THIS one.
    # Without the carve-out the fix would answer a disputed action correctly and
    # then erase the answer.
    describe "reporting back what the record says" do
      it "keeps a true past-tense answer that nothing this turn backs up" do
        allow(Familiar::ProposalBuilder).to receive(:create).and_return(action: nil, auto_ran: false)

        run(
          [
            { tool_calls: [{ name: :get_context, arguments: { "sections" => ["recent_actions"] } }] },
            { text: "Yep - I logged it at 6:03 PM, it’s on the list." },
          ],
          text: "I don't think you actually logged that.",
        )

        expect(reply.body).to eq("Yep - I logged it at 6:03 PM, it’s on the list.")
        expect(reply.metadata["retracted_claim"]).to be_nil
      end

      it "still retracts a completion claim on a turn that never looked" do
        allow(Familiar::ProposalBuilder).to receive(:create).and_return(action: nil, auto_ran: false)

        run([{ text: "Done, logged it." }, { text: "Done, logged it." }], text: "log a coffee")

        expect(reply.metadata["retracted_claim"]).to be(true)
      end
    end

    # A lookout firing writes its own notification; there is no person on the other
    # side of it to be disputing anything.
    describe "a self-initiated turn" do
      it "never nudges, whatever the seed says" do
        seed = convo.messages.create!(
          user:      user,
          direction: :outbound,
          state:     :sent,
          body:      "you didn't do anything",
          metadata:  { "kind" => "familiar_invocation", "hidden" => "true" },
        )
        client = answer(seed, [{ text: "Deploy finished." }])

        expect(dispute_nudges(client)).to be_empty
      end
    end
  end
end

require "rails_helper"

RSpec.describe "Lore lifecycle" do
  # Lore lifecycle: short-term expiry, priority/recency recall, and
  # reinforcement-on-re-mention (the "still relevant" signal). Durable facts
  # (null expires_at) are never auto-pruned.
  describe "lifecycle" do
    let(:user) { create(:user) }

    def remember(fact, expires_in: nil, check_in_days: nil)
      Familiar::SideEffects.apply_remember(user, fact, expires_in, check_in_days)
    end

    describe "Lore scopes" do
      it "active excludes expired, for_recall orders by priority then recency" do
        past   = Lore.create!(user: user, content: "expired one",  expires_at: 1.hour.ago)
        hi     = Lore.create!(user: user, content: "important",    priority: 5)
        lo_old = Lore.create!(user: user, content: "old low",      priority: 0, created_at: 2.days.ago)
        lo_new = Lore.create!(user: user, content: "new low",      priority: 0)

        expect(Lore.active).not_to include(past)
        expect(Lore.where(user: user).for_recall.to_a).to eq([hi, lo_new, lo_old])
      end
    end

    # What ships inline in every prompt. A dated preference is held back until
    # its day, and dispelling a `remember` sets `dropped` (Familiar::Reverter).
    it "always_loaded carries undated and due preferences, never early or dropped ones", :aggregate_failures do
      early   = Lore.create!(user: user, content: "Period about 6 days away", kind: :preference, relevant_at: 4.days.from_now)
      due     = Lore.create!(user: user, content: "Period is due", kind: :preference, relevant_at: 1.hour.ago)
      plain   = Lore.create!(user: user, content: "Takes coffee 8oz oat milk", kind: :preference)
      dropped = Lore.create!(user: user, content: "Wrong thing", kind: :preference, status: :dropped)

      loaded = Lore.where(user: user).always_loaded
      expect(loaded).to include(due, plain)
      expect(loaded).not_to include(early, dropped)
    end

    describe ".apply_remember" do
      it "stores a durable fact with no expiry and marks it used" do
        expect { remember("Rocco takes coffee 8oz oat milk") }.to change { Lore.count }.by(1)
        m = Lore.last
        expect(m.expires_at).to be_nil
        expect(m.last_used_at).to be_present
      end

      # A fact about today expires with the PERCEIVED day (Familiar's 3am
      # rollover) even when the model forgot `expires_in`; an explicit one wins,
      # and an unparseable one is durable rather than a guess.
      it "works out when a fact expires", :aggregate_failures do
        end_of_today = Familiar::Day.range(user, date: Familiar::Day.today(user)).last
        [
          ["Rocco is on call for the release", "2 weeks", be_within(1.day).of(2.weeks.from_now)],
          ["Rocco likes oat milk", "for a bit", be_nil],
          ["Doesn't want to do anything after the ceremony ends at 8:30 PM today", nil, eq(end_of_today)],
          ["Feeling rough this morning", nil, be_present],
          ["Wants a quiet evening tonight", nil, be_present],
          ["Is at her mum's right now", nil, be_present],
          ["Works from home on Fridays", nil, be_nil],
          ["Heads-down on the launch today and all week", "2 weeks", be_within(1.day).of(2.weeks.from_now)],
        ].each do |fact, expires_in, expected|
          remember(fact, expires_in: expires_in)
          expect(Lore.last.expires_at).to expected, fact
        end
      end

      it "reinforces an existing fact instead of duplicating it" do
        remember("Rocco takes coffee 8oz oat milk")
        original = Lore.last
        expect(original.priority).to eq(0)

        expect { remember("Rocco takes coffee 8oz oat milk") }.not_to change { Lore.count }
        original.reload
        expect(original.priority).to eq(1)          # bumped
        expect(original.last_used_at).to be_present  # touched
      end
    end

    # One fact can be both held in the prompt (`preference`) and come back to
    # (`check_in_at`) on a single row.
    describe "holding a fact AND coming back to it" do
      it "carries both, on one row, in the prompt and in the queue, and queues the job that asks it", :aggregate_failures do
        Sidekiq::Testing.fake! do
          FamiliarCheckInWorker.clear
          remember("Rocco was laid off at OCS", check_in_days: 2)
          lore = Lore.last

          expect(lore).to be_kind_preference
          expect(Lore.always_loaded).to include(lore)
          expect(lore.check_in_at).to be_present
          expect(lore).to be_check_in_plannable
          expect(FamiliarCheckInWorker.jobs.map { |job| job["args"] }).to eq([[lore.id]])
        end
      end

      it "never asks before the thing it is about has arrived" do
        Familiar::SideEffects.apply_remember(user, "Rocco has something coming up", nil, 2, relevant_days: 10)
        lore = Lore.last

        expect(lore.relevant_at).to be_within(1.minute).of(10.days.from_now)
        expect(lore.check_in_at).to be >= lore.relevant_at
      end

      it "arms the row a re-mention lands on when it asks to be come back to" do
        remember("Rocco is waiting on a decision")
        lore = Lore.last
        expect(lore.check_in_at).to be_nil

        remember("Rocco is waiting on a decision", check_in_days: 3)

        expect(Lore.count).to eq(1)
        expect(lore.reload.check_in_at).to be_present
        expect(lore).to be_check_in_plannable
      end

      # The rule is written down twice already - "the heavier it is the SOONER",
      # and CHECK_IN_HORIZON capping how long a heavy thing may wait - so asking
      # for the weight separately is asking for the two numbers to disagree.
      it "reads the weight off how soon they want to be asked" do
        remember("Rocco was laid off at OCS", check_in_days: 2)
        heavy = Lore.last
        remember("Rocco is waiting to hear about the allotment", check_in_days: 21)
        light = Lore.last

        expect(heavy.severity).to be > light.severity
        expect(heavy.check_in_horizon_days).to be <= 2
      end

      # "Ask me in three months" is not a check-in; it stays a plain held fact
      # rather than becoming a heavy one to justify the distance.
      it "plans nothing for an ordinary fact or a distance past the widest horizon", :aggregate_failures do
        remember("Rocco's passport is up for renewal eventually", check_in_days: 200)
        remember("Rocco takes coffee 8oz oat milk")

        Lore.where(user: user).find_each do |lore|
          expect(lore.severity).to eq(0)
          expect(lore.check_in_at).to be_nil
          expect(lore).not_to be_check_in_plannable
        end
      end

      # Placed against everything else pending - two check-ins must never land
      # in one sitting. The second is a second later because CheckIns.ordered
      # breaks ties on whole-second `created_at` over an unordered query, and
      # spacing is what is under test here, not the tie.
      it "spaces it against the check-ins already queued" do
        remember("Rocco was laid off at OCS", check_in_days: 1)
        first = Lore.last.check_in_at
        travel(1.second) { remember("Rocco's dad is having a scan", check_in_days: 1) }
        second = Lore.last.check_in_at

        expect(second).to be > first
      end
    end

    # Nobody repeats themselves word for word, so reinforcement has to survive
    # being said differently.
    describe "reinforcement across rewordings" do
      it "bumps the fact we hold when the same thing is said another way" do
        remember("Ryker has soccer on Tuesdays")
        held = Lore.last

        expect { remember("Ryker's soccer is on a Tuesday") }.not_to change { Lore.count }
        expect(held.reload.priority).to eq(1)
        expect(held.content).to eq("Ryker has soccer on Tuesdays") # reinforced, not churned
      end

      it "keeps two facts about one subject, or sharing only filler words, apart", :aggregate_failures do
        remember("Ryker plays soccer")
        expect { remember("Ryker plays piano") }.to change { Lore.count }.by(1)

        remember("Eve is going to the shop")
        expect { remember("Eve is going to the doctor") }.to change { Lore.count }.by(1)
      end

      it "takes the fuller wording when a re-mention spells the fact out" do
        remember("Ryker has soccer")
        held = Lore.last

        expect { remember("Ryker has soccer on Tuesdays at 4") }.not_to change { Lore.count }
        expect(held.reload.content).to eq("Ryker has soccer on Tuesdays at 4")
        expect(held.priority).to eq(1)
      end
    end

    describe "bringing a held fact up to date" do
      let!(:count) {
        Lore.create!(
          user: user, kind: :followup, summary: "Gulliver count",
          content: "Nine Gulliver rescues are left out of ten.",
        )
      }

      def replace(fact, id)
        Familiar::SideEffects.call(
          user.conversations.create!(mode: :familiar, name: "Byte"),
          :remember,
          { fact: fact, replaces: id },
        )
      end

      it "rewrites the row it names and keeps the old wording on its thread", :aggregate_failures do
        expect { replace("Eight Gulliver rescues are left out of ten.", count.id) }.not_to change { Lore.count }

        expect(count.reload.content).not_to include("Nine")
        expect(count.content).to eq("Eight Gulliver rescues are left out of ten.")
        expect(count.notes.map(&:body)).to include("Was: Nine Gulliver rescues are left out of ten.")
      end

      it "never rewrites a stashed idea or someone else's row", :aggregate_failures do
        idea = Lore.create!(user: user, kind: :stash, content: "Build a greenhouse")
        theirs = Lore.create!(user: create(:user), kind: :concept, content: "Their own fact")

        replace("Build a solar greenhouse", idea.id)
        replace("Rewritten", theirs.id)

        expect(idea.reload.content).to eq("Build a greenhouse")
        expect(theirs.reload.content).to eq("Their own fact")
      end
    end

    describe LorePruneWorker do
      it "deletes expired lore with its notes but keeps durable rows", :aggregate_failures do
        expired = Lore.create!(user: user, content: "gone", expires_at: 1.minute.ago)
        noted   = Lore.create!(user: user, content: "also gone", expires_at: 1.minute.ago)
        noted.notes.create!(body: "an update")
        durable = Lore.create!(user: user, content: "coffee = oat milk", expires_at: nil)

        described_class.new.perform

        expect(Lore.exists?(expired.id)).to be(false)
        expect(Lore.exists?(noted.id)).to be(false)
        expect(LoreNote.where(lore_id: noted.id)).to be_empty
        expect(Lore.exists?(durable.id)).to be(true)
      end
    end
  end

  # `remember` and `forget` are silent talents, so a turn that wrote to lore
  # carries a `kept` mark for the bubble to show.
  describe "the write mark" do
    let(:user)   { create(:user) }
    let!(:convo) {
      user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current)
    }

    around { |ex| Sidekiq::Testing.fake! { ex.run } }

    before {
      allow(MonitorChannel).to receive(:broadcast_to)
      allow(WebPushNotifications).to receive(:send_to_familiar)
      convo.update_columns(familiar_theme: "byte")
    }

    def reply_to(text, calls: [])
      inbound = convo.messages.create!(user: user, direction: :outbound, state: :sent, body: "hey")
      rounds  = calls.any? ? [{ tool_calls: calls }, { text: text }] : [{ text: text }]
      Familiar::Oracle::Turn.run!(inbound, client: FakeFamiliarClient.new(rounds))
      convo.messages.where(direction: :inbound).order(:id).last
    end

    it "marks a turn that wrote or pruned lore", :aggregate_failures do
      reply = reply_to("Got it.", calls: [
        { name: :remember, call_id: "c1", arguments: { "fact" => "Their dog is called Byte." } },
      ])
      expect(reply.metadata["kept"]).to be(true)

      user.lore.create!(kind: :preference, content: "Their dog is called Fae.", severity: 0)
      reply = reply_to("Dropped that.", calls: [
        { name: :forget, call_id: "c2", arguments: { "match" => "Fae" } },
      ])
      expect(reply.metadata["kept"]).to be(true)
    end

    # A thread note is how ONE conversation behaves, not what is held about the
    # person, so it stays unmarked like an ordinary reply.
    it "leaves an ordinary reply and a thread-scoped note unmarked", :aggregate_failures do
      expect(reply_to("Morning!").metadata["kept"]).to be_nil

      reply = reply_to("Sure.", calls: [
        { name: :add_note, call_id: "c1", arguments: { "fact" => "Keep this thread strictly work." } },
      ])
      expect(reply.metadata["kept"]).to be_nil
    end
  end
end

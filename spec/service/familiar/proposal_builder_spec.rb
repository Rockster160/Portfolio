require "rails_helper"

RSpec.describe Familiar::ProposalBuilder do
  describe "building proposals" do
    describe "building proposals" do
      let(:user) { FactoryBot.create(:user) }
      let(:convo) { Conversation.create!(user: user, mode: :familiar, name: "T") }
      let(:msg)   { convo.messages.create!(user: user, direction: :inbound, state: :delivered, body: "hello") }

      before do
        allow(MonitorChannel).to receive(:broadcast_to)
        # A tiny synthetic CONFIRM talent for shape testing so we don't depend on
        # the real talent files (their resolvers hit Chore/Agenda models).
        Familiar::Talents.register(
          name:        :spec_noop,
          summary:     "spec-only",
          description: "no-op used in specs",
          args:        { thing: { type: :string, required: true } },
          confirm:     ->(p, _) { { summary: "Do #{p[:thing]}?", resolved: {} } },
          label:       ->(p, _) { p[:thing].to_s },
          merge_key:   ->(p) { "spec_noop:#{p[:thing]}" },
          merge_label: ->(p, n) { "#{n}× #{p[:thing]}" },
          execute:     ->(p, _) { { echoed: p[:thing] } },
          receipt:     ->(r, _) { "Did #{r[:echoed]}" },
        )
      end

      it "creates a ConversationAction with a row per surviving marker, discarding unknown talents", :aggregate_failures do
        markers = [
          { talent_name: :spec_noop,   payload: { thing: "one" },  span: [0, 0] },
          { talent_name: :spec_noop,   payload: { thing: "two" },  span: [0, 0] },
          { talent_name: :not_a_thing, payload: { thing: "nope" }, span: [0, 0] },
        ]
        result = described_class.create(user: user, message: msg, markers: markers)
        action = result[:action]

        expect(action).to be_a(ConversationAction)
        expect(action.multi_select).to be(true)
        expect(action.talent_name).to eq("familiar_proposals")
        expect(action.buttons.map { |b| b["label"] }).to eq(%w[one two])
        expect(result[:auto_ran]).to be(false)

        msg.reload
        expect(msg.metadata["kind"]).to eq("familiar_reply")
        expect(msg.metadata["action_request_id"]).to eq(action.request_id)
      end

      it "merges identical proposals via merge_key with total count", :aggregate_failures do
        markers = Array.new(3) { { talent_name: :spec_noop, payload: { thing: "same" }, span: [0, 0] } }
        action = described_class.create(user: user, message: msg, markers: markers)[:action]

        expect(action.buttons.length).to eq(1)
        expect(action.buttons.first["count"]).to eq(3)
      end

      it "returns no action when no markers survive validation", :aggregate_failures do
        markers = [{ talent_name: :not_a_thing, payload: {}, span: [0, 0] }]
        result = described_class.create(user: user, message: msg, markers: markers)
        expect(result[:action]).to be_nil
        expect(result[:auto_ran]).to be(false)
      end

      context "auto (no-confirm) talents" do
        before do
          Familiar::Talents.register(
            name:        :spec_auto,
            summary:     "spec-only",
            description: "auto talent used in specs",
            args:        { thing: { type: :string, required: true } },
            confirm:     ->(p, _) { { summary: "x", resolved: {} } },
            label:       ->(p, _) { p[:thing].to_s },
            execute:     ->(p, _) { { echoed: p[:thing] } },
            receipt:     ->(r, _) { "Handled #{r[:echoed]}" },
            auto:        true,
          )
        end

        # A level-1 action has no checklist row, so the chip is the only trace.
        it "runs immediately with an activity chip and no checklist, beside a confirm talent's checklist", :aggregate_failures do
          markers = [
            { talent_name: :spec_auto, payload: { thing: "reminder" }, span: [0, 0] },
            { talent_name: :spec_noop, payload: { thing: "c" }, span: [0, 0] },
          ]

          result = nil
          expect {
            result = described_class.create(user: user, message: msg, markers: markers)
          }.to change { convo.messages.where("metadata->>'kind' = 'familiar_activity'").count }.by(1)

          expect(result[:auto_ran]).to be(true)
          expect(result[:action].buttons.map { |b| b["label"] }).to eq(["c"])
          chip = convo.messages.where("metadata->>'kind' = 'familiar_activity'").last
          expect(chip.body).to eq("Handled reminder")
          expect(chip.metadata["talent_name"]).to eq("spec_auto")
          expect(chip.direction).to eq("inbound")

          only_auto = described_class.create(user: user, message: msg, markers: markers.first(1))
          expect(only_auto[:action]).to be_nil
        end
      end
    end

    # Tapping an EXPIRED proposal row reissues it as a fresh, tappable checklist on
    # a new message — the person never has to re-type the request.
    describe "reissue" do
      let(:user) { create(:user) }
      let!(:household) { ChoreHousehold.create!(name: "Home", owner_user: user) }
      let!(:convo) { user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current) }
      let(:msg) { convo.messages.create!(user: user, direction: :inbound, state: :delivered, body: "ok") }

      before do
        user.update!(chore_household_id: household.id)
        allow(MonitorChannel).to receive(:broadcast_to)
      end

      it "rebuilds the proposal from a stored button onto a fresh message + action" do
        action = Familiar::ProposalBuilder.create(
          user: user, message: msg,
          markers: [{ talent_name: :create_chore, payload: { name: "Fill Kitty Litter", schedule: "daily" }, span: [0, 0] }]
        )[:action]
        button = action.buttons.first

        expect {
          Familiar::ProposalBuilder.reissue(user: user, conversation: convo, button: button)
        }.to change { ConversationAction.where(conversation: convo).count }.by(1)

        fresh = ConversationAction.where(conversation: convo).order(:created_at).last
        expect(fresh.id).not_to eq(action.id)
        expect(fresh).to be_pending
        expect(fresh.expires_at).to be > 1.day.from_now                 # a fresh, long window
        expect(fresh.buttons.first["label"]).to eq("Fill Kitty Litter") # same request, re-resolved
      end

      it "degrades to a note when the reissued proposal can't rebuild", :aggregate_failures do
        result = nil
        expect {
          result = Familiar::ProposalBuilder.reissue(
            user: user, conversation: convo,
            button: { "talent_name" => "totally_unknown_talent", "payload" => { "x" => "1" } }
          )
        }.to change { convo.messages.count }.by(1)

        expect(result[:action]).to be_nil
      end
    end

    describe "TTL and label detail" do
      let(:user) { create(:user) }
      let!(:household) { ChoreHousehold.create!(name: "Home", owner_user: user) }
      let!(:convo) { user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current) }
      let(:msg) { convo.messages.create!(user: user, direction: :inbound, state: :delivered, body: "ok") }

      before do
        user.update!(chore_household_id: household.id)
        allow(MonitorChannel).to receive(:broadcast_to)
      end

      def build(markers)
        Familiar::ProposalBuilder.create(user: user, message: msg, markers: markers)
      end

      # The expiry rides on the message metadata so the client can grey out a
      # stale row instead of letting the person tap into nothing.
      it "gives a Familiar checklist a long TTL, a real label, and no hint unless the talent offers one", :aggregate_failures do
        action = build([{ talent_name: :create_chore, payload: { name: "Water the ficus" }, span: [0, 0] }])[:action]

        expect(action.expires_at).to be > 1.day.from_now
        expect(action).to be_pending
        expect(action.message.reload.metadata["action_expires_at"]).to be_present
        expect(action.buttons.first["label"]).to eq("Water the ficus")
        expect(action.buttons.first["hint"]).to be_nil
      end

      it "keeps a destructive row's timestamp and notes in the sublabel, not the title", :aggregate_failures do
        ev = ActionEvent.create!(user: user, name: "Strawberry Celsius", notes: "energy drink", timestamp: Time.zone.local(2026, 7, 28, 15, 10))
        btn = build([{ talent_name: :delete_event, payload: { id: ev.id }, span: [0, 0] }])[:action].buttons.first

        expect(btn["label"]).to eq("Delete Strawberry Celsius")
        expect(btn["label"]).not_to match(/Jul|:10|PM/)
        expect(btn["sublabel"]).to include("Jul 28").and include("energy drink")
      end

      # The `hint` slot is the only place on a row that renders markdown, so it
      # is the only place a link can go.
      it "carries a talent's hint onto the row" do
        Familiar::Talents.register(
          name:        :spec_hinted,
          summary:     "spec-only",
          description: "hint plumbing",
          args:        { thing: { type: :string, required: true } },
          confirm:     ->(p, _) { { summary: "Do #{p[:thing]}?", resolved: {} } },
          label:       ->(p, _) { p[:thing].to_s },
          hint:        ->(p, _) { { "tap" => "[Read it](/emails/#{p[:thing]})", "done" => "Read" } },
          execute:     ->(_p, _) { {} },
          receipt:     ->(_r, _) { "done" },
        )
        btn = build([{ talent_name: :spec_hinted, payload: { thing: "7" }, span: [0, 0] }])[:action].buttons.first

        expect(btn["hint"]["tap"]).to eq("[Read it](/emails/7)")
      end
    end
  end

  # The three confidence levels: level 1 fires + receipt chip (no checkbox),
  # level 2 fires immediately as a PRE-CHECKED dispellable row, level 3 waits for a
  # tap. This covers level 2 (the new behavior) and the level-2/3 split.
  describe "levels" do
    let(:user) { create(:user) }
    let!(:household) { ChoreHousehold.create!(name: "Home", owner_user: user) }
    let!(:convo) { user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current) }
    let!(:message) {
      convo.messages.create!(user: user, direction: :inbound, state: :delivered, body: "hi", metadata: { "kind" => "familiar" })
    }

    before do
      user.update!(chore_household_id: household.id)
      allow(MonitorChannel).to receive(:broadcast_to)
    end

    def build(markers)
      Familiar::ProposalBuilder.create(user: user, message: message.reload, markers: markers)
    end

    it "runs a level-2 talent immediately as a dispellable row, and dispels it when unchecked", :aggregate_failures do
      action = build([{ talent_name: :log_event, payload: { name: "Coffee" } }])[:action]
      btn = action.buttons.first

      expect(btn["status"]).to eq("executed")
      expect(btn["dispellable"]).to be(true)
      expect(ActionEvent.where(user: user, name: "Coffee")).to exist

      Familiar::ProposalExecutor.dispel!(action.id, btn["id"])

      expect(action.reload.buttons.first["status"]).to eq("dispelled")
      expect(ActionEvent.where(user: user, name: "Coffee")).not_to exist
    end

    it "keeps two things eaten as two logs, and the same one twice as one", :aggregate_failures do
      action = build([
        { talent_name: :log_event, payload: { name: "Food", notes: "Chicken pot pie" } },
        { talent_name: :log_event, payload: { name: "Food", notes: "Shortbread cookie" } },
        { talent_name: :log_event, payload: { name: "Water" } },
        { talent_name: :log_event, payload: { name: "Water" } },
      ])[:action]

      expect(ActionEvent.where(user: user, name: "Food").pluck(:notes)).to contain_exactly(
        "Chicken pot pie",
        "Shortbread cookie",
      )
      expect(action.buttons.find { |button| button["label"].include?("Water") }["count"]).to eq(2)
    end

    it "executes level-2 rows but leaves level-3 rows pending in the same checklist" do
      logged = ActionEvent.create!(user: user, name: "Coffee", timestamp: Time.current)
      result = build([
        { talent_name: :log_event,  payload: { name: "Water" } },                        # level 2
        { talent_name: :edit_event, payload: { event: "Coffee", name: "Decaf" } },       # level 3
      ])
      by_talent = result[:action].buttons.index_by { |b| b["talent_name"] }

      expect(by_talent["log_event"]["status"]).to eq("executed")
      expect(by_talent["edit_event"]["status"]).to eq("pending")
      # The level-3 rename has NOT happened yet — it waits for a tap.
      expect(logged.reload.name).to eq("Coffee")
    end

    # A level-1 action leaves no checklist row, so the chip is the only trace
    # that it ran, and must survive a receipt that needs the proposal or raises.
    describe "the activity chip a level-1 action leaves behind" do
      let!(:fan) {
        Spell.create!(
          user:             user,
          name:             "Fan High",
          attunement:       "fan-high",
          code:             "// noop",
          enabled:          true,
          familiar_enabled: true,
          description:      "Sets the great room fan to high",
        )
      }

      def chip
        convo.messages.where("metadata->>'kind' = 'familiar_activity'").last
      end

      before { allow(::Arcana).to receive(:invoke) }

      # CSS puts a ✓ in front of every chip, so the receipt must not end on one.
      it "posts a chip naming the talent and the exact params it ran with", :aggregate_failures do
        result = build([{ talent_name: :invoke_spell, payload: { name: "Fan High" } }])

        expect(result[:auto_ran]).to be(true)
        expect(chip.body).to include("Fan High")
        expect(chip.body).not_to end_with("✓")
        expect(chip.metadata["detail"]).to eq("scope: fan-high")
        expect(chip.metadata["talent_name"]).to eq("invoke_spell")
        expect(chip.metadata["payload"]).to include("spell_name" => "Fan High", "scope" => "fan-high")
        # Most spells just do the thing, and say nothing.
        expect(result[:answers]).to eq([])
      end

      # A fired scope hands back every spell it cast, each one's casting already
      # finished. A spell answering with a flag is not saying a word.
      it "carries up what the spells it invoked actually said, but not a bare flag", :aggregate_failures do
        allow(::Arcana).to receive(:invoke).and_return([fan])
        allow(fan).to receive(:last_message).and_return("Fan's on high in the great room")
        expect(build([{ talent_name: :invoke_spell, payload: { name: "Fan High" } }])[:answers]).to eq(["Fan's on high in the great room"])

        allow(fan).to receive(:last_message).and_return(true)
        expect(build([{ talent_name: :invoke_spell, payload: { name: "Fan High" } }])[:answers]).to eq([])
      end

      it "still posts a chip when the receipt itself blows up" do
        allow(Familiar::Talents[:invoke_spell][:receipt]).to receive(:call).and_raise("receipt exploded")

        build([{ talent_name: :invoke_spell, payload: { name: "Fan High" } }])

        expect(chip).to be_present
        expect(chip.metadata["talent_name"]).to eq("invoke_spell")
      end

      # list_reminders returns nil on purpose: the rows it draws in the thread ARE
      # the output, so a chip would just sit above them saying it drew them. That
      # opt-out has to keep working.
      it "still honors a deliberate nil-receipt opt-out" do
        build([{ talent_name: :list_reminders, payload: {} }])

        expect(chip).to be_nil
      end
    end
  end
end

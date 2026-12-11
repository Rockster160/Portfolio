require "rails_helper"

RSpec.describe "Familiar dispel" do
  # Lightweight recent dispel: the `dispel` talent reverses the newest reversible
  # familiar change in the conversation, using the `revert` descriptor the talent
  # stashed on its executed proposal button.
  describe "dispelling" do
    let(:user)   { create(:user) }
    let!(:convo) { Conversation.create!(user: user, mode: :familiar, name: "Familiar") }

    def executed_action(revert, talent: "log_event")
      ConversationAction.create!(
        user: user, conversation: convo, kind: :custom, talent_name: "familiar_proposals",
        multi_select: true, talent_input: {},
        buttons: [{ "id" => 1, "talent_name" => talent, "status" => "executed", "result" => { "revert" => revert } }]
      )
    end

    describe Familiar::Reverter do
      it "reverting a CREATE removes the record" do
        event  = ActionEvent.create!(user: user, name: "Coffee", timestamp: Time.current, data: {})
        described_class.call({ "op" => "created", "model" => "ActionEvent", "id" => event.id })
        expect(ActionEvent.exists?(event.id)).to be(false)
      end

      it "reverting an EDIT restores the prior values" do
        event = ActionEvent.create!(user: user, name: "Latte", timestamp: Time.current, data: {})
        described_class.call({ "op" => "updated", "model" => "ActionEvent", "id" => event.id, "before" => { "name" => "Coffee" } })
        expect(event.reload.name).to eq("Coffee")
      end

      # Everything hung off a list is attuned to the `:item` scope, and
      # `soft_destroy` alone is a bare `update(deleted_at:)` that fires nothing.
      describe "reverting a list item" do
        let(:list) { create(:list, user: user) }
        let(:fired) { [] }

        before {
          allow(::Arcana).to receive(:invoke) { |u, scope, data, **|
            fired << [u, scope, data.with_indifferent_access]
          }
        }

        def dispel!(item)
          described_class.call({ "op" => "created", "model" => "ListItem", "id" => item.id })
        end

        it "takes the item off the list and fires :item removed", :aggregate_failures do
          item = list.list_items.add("Turn off the lamp")
          fired.clear

          dispel!(item)

          u, scope, data = fired.last
          expect(u).to eq(user)
          expect(scope).to eq(:item)
          expect(data[:action]).to eq(:removed)
          expect(data[:name]).to eq("Turn off the lamp")
          expect(list.list_items.reload.map(&:name)).to be_empty
        end

        # `find!` gets there first — `default_scope` hides a soft-deleted item,
        # so a dispel tapped twice says so rather than firing `:removed` again.
        it "says nothing twice when the item was already gone" do
          item = list.list_items.add("Bins out")
          item.soft_destroy
          fired.clear

          expect { dispel!(item) }.to raise_error(/already gone/)
          expect(fired).to be_empty
        end
      end

      it "reverting a DELETE recreates from the snapshot" do
        expect {
          described_class.call({
            "op"    => "recreated",
            "model" => "ActionEvent",
            "attrs" => { "user_id" => user.id, "name" => "Water", "timestamp" => Time.current, "data" => {} },
          })
        }.to change { ActionEvent.where(user_id: user.id, name: "Water").count }.by(1)
      end
    end
  end

  # The mirror of a disputed action. There, the person says something DIDN'T
  # happen; here they say something that DID happen shouldn't have, and the
  # reply must check recent_actions rather than answer from lore.
  describe "regret" do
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

    def run(rounds, text:)
      client = FakeFamiliarClient.new(rounds)
      Familiar::Oracle::Turn.run!(user_says(text), client: client)
      client
    end

    def nudges(client)
      client.calls.filter_map { |c| c.input.last[:content] if c.input.last[:role] == :developer }
    end

    describe "recognizing it" do
      def regrets?(text) = Familiar::Oracle::Turn::DISPEL_REGRET_RX.match?(text)

      # A false fire costs one corrective round, so this is about staying out of
      # ordinary conversation rather than about precision.
      it "catches regret and leaves ordinary messages alone", :aggregate_failures do
        [
          "No, I didn't mean to undo that!",
          "I didn’t mean to remove it",
          "why did you delete that",
          "can you put it back",
          "I still want that one",
          "undo the undo please",
        ].each { |text| expect(regrets?(text)).to be(true), text }

        [
          "go ahead and undo that", "I didn't mean to say that", "remove the second one please", "did you undo it?"
        ].each { |text| expect(regrets?(text)).to be(false), text }
      end

      # The other half of the pair still has its own arm; neither is a subset of
      # the other and both have to keep firing on their own shapes.
      it "doesn't take over from the disputed-action check" do
        expect(Familiar::Oracle::Turn::DISPUTED_ACTION_RX.match?("No, I didn't mean to undo that!")).to be(false)
        expect(regrets?("you never sent it")).to be(false)
      end
    end

    describe "a reply written without looking" do
      let(:regret) { "No, I didn't mean to undo that!" }

      it "gets a corrective round telling it to read recent_actions" do
        client = run(
          [
            { text: "No worries at all!! Nothing got undone on my side, so you're still good!" },
            { tool_calls: [{ name: :get_context, arguments: { "sections" => ["recent_actions"] } }] },
            { text: "You're right, lekker came off — putting it back now." },
          ],
          text: regret,
        )

        expect(nudges(client)).to eq([Familiar::Oracle::Turn::DISPEL_REGRET_NUDGE])
      end

      it "spends only the one round on it" do
        client = run(
          [
            { text: "Nothing got undone!" },
            { text: "Nothing got undone!" },
            { text: "Nothing got undone!" },
          ],
          text: regret,
        )

        expect(nudges(client).count(Familiar::Oracle::Turn::DISPEL_REGRET_NUDGE)).to eq(1)
      end

      # The whole point of the nudge is that putting it back is a call, not a
      # sentence — so a turn that goes and does it is left alone.
      it "is left alone once it has looked" do
        client = run(
          [
            { tool_calls: [{ name: :get_context, arguments: { "sections" => ["recent_actions"] } }] },
            { text: "Yep, that one came off — back on now." },
          ],
          text: regret,
        )

        expect(nudges(client)).to be_empty
      end
    end

    # Nobody spoke, so there's nothing to regret.
    it "never fires on a self-initiated turn" do
      seed = convo.messages.create!(
        user: user, direction: :outbound, state: :pending,
        body: "Say something about the day", metadata: { "kind" => "familiar_invocation", "hidden" => true }
      )
      client = FakeFamiliarClient.new([{ text: "Nothing got undone, put it back on the list." }])
      Familiar::Oracle::Turn.run!(seed, client: client)

      expect(nudges(client)).to be_empty
    end
  end
end

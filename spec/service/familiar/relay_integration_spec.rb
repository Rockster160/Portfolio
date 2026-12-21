require "rails_helper"

# The cross-household relay bridge, end to end through the in-Rails turn path:
# an outbound seed message that FamiliarDeliverWorker routes to
# Familiar::Oracle::Turn. What's worth proving is that the seed survives into the
# model request and that the talent calls coming back still drive the relay
# state machine.
RSpec.describe "relay bridge over the GPT turn" do
  let(:rocco)   { create(:user) }
  let(:chelsea) { create(:user) }
  # first_name is derived from username on these factory users.
  let(:her)     { chelsea.username }
  let!(:household) { ChoreHousehold.create!(name: "Home", owner_user: rocco) }
  let!(:rocco_convo)   { rocco.conversations.create!(mode: :familiar, name: "Byte") }
  let!(:chelsea_convo) { chelsea.conversations.create!(mode: :familiar, name: "Moss") }

  before do
    # ChoreHousehold auto-adds its owner (rocco) as a manager member.
    ChoreHouseholdMembership.create!(chore_household: household, user: chelsea, role: :member)
    rocco.update!(chore_household_id: household.id)
    chelsea.update!(chore_household_id: household.id)

    allow(MonitorChannel).to receive(:broadcast_to)
    allow(WebPushNotifications).to receive(:send_to_familiar)
    # Factory users aren't in MOSS_USER_IDS, so pin the two households' themes
    # explicitly for the attribution assertions.
    allow(Conversation).to receive(:default_theme_for) { |u| u == chelsea ? "moss" : "byte" }
    chelsea_convo.update_columns(familiar_theme: "moss")
  end

  def run_turn(message, rounds)
    client = FakeFamiliarClient.new(rounds)
    Familiar::Oracle::Turn.run!(message, client: client)
    client
  end

  def latest_reply(convo)
    convo.messages.where(direction: :inbound).order(:created_at).last
  end

  describe "sending a message to a partner" do
    it "fires message_partner immediately and bridges to both threads", :aggregate_failures do
      msg = rocco_convo.messages.create!(
        user: rocco, direction: :outbound, state: :sent, body: "let Chelsea know I fed the dog",
      )

      run_turn(msg, [{
        text:       "On it.",
        tool_calls: [{ name: :message_partner, arguments: { "to" => her, "message" => "he fed the dog" } }],
      }])

      relay = FamiliarRelay.last
      expect(relay).to have_attributes(from_user_id: rocco.id, to_user_id: chelsea.id, kind: "notify")
      expect(relay.status).to eq("delivered")

      # Chelsea sees it attributed to Rocco's Familiar; Rocco gets a copy.
      expect(chelsea_convo.messages.where("metadata->>'source' = 'relay'").last.body).to eq("he fed the dog")
      expect(rocco_convo.messages.where("metadata->>'source' = 'relay_copy'").last.body).to eq("he fed the dog")
    end
  end

  describe "answering a partner's open question" do
    let!(:relay) {
      FamiliarRelay.create!(
        from_user: rocco, to_user: chelsea, from_conversation: rocco_convo,
        kind: :ask_open, body: "what do you want for dinner?", status: :pending
      )
    }

    before { Familiar::CompanionRelay.deliver!(relay) }

    it "answers from the bridged question in history, relays the answer back, and costs both rounds", :aggregate_failures do
      msg = chelsea_convo.messages.create!(
        user: chelsea, direction: :outbound, state: :sent, body: "tacos",
      )

      client = run_turn(msg, [
        { text: "", tool_calls: [{ name: :relay_answer, arguments: { "id" => relay.id, "answer" => "tacos" } }] },
        { text: "Sent!" },
      ])

      # The bridged question is in her history, so a bare answer has context,
      # and the open question is counted without a context call.
      history = client.calls.first.input
      expect(history.any? { |i| i[:content].to_s.include?("what do you want for dinner?") }).to be(true)
      expect(history.last).to eq({ role: :user, content: "tacos" })
      expect(client.calls.first.instructions).to include("open_questions_from_partner:** 1")

      expect(relay.reload.answer).to eq("tacos")
      expect(relay.status).to eq("relayed")
      expect(rocco_convo.messages.where("metadata->>'kind' = 'familiar_relay'").last.body).to include("tacos")

      # Both calls belong to the same visible message.
      rows = FamiliarUsage.where(user: chelsea)
      expect(rows.count).to eq(2)
      expect(rows.pluck(:message_id).uniq.length).to eq(1)
    end
  end
end

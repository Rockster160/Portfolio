require "rails_helper"

# "Let me know when my Amazon deliveries arrive today": a lookout hung off a
# package on the delivery list being marked arrived.
RSpec.describe "a lookout on a delivery arriving" do
  let(:owner)  { User.me }
  let(:other)  { create(:user) }
  let(:today)  { owner.perceived_today }
  let!(:convo) { owner.conversations.create!(mode: :familiar, name: "Byte", last_message_at: Time.current) }
  let(:msg)    { convo.messages.create!(user: owner, direction: :inbound, state: :delivered, body: "ok") }

  before do
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(ActionCable.server).to receive(:broadcast)
    owner.update!(familiar_features: (owner.familiar_features + ["deliveries"]).uniq)
    MeCrystal.set(:amazon_deliveries, [])
    AmazonOrder.clear
  end

  def stock!(rows)
    MeCrystal.set(:amazon_deliveries, rows.map { |r|
      {
        order_id:      r[:order_id] || "111-2222222-3333333",
        item_id:       r[:item_id],
        name:          r[:name],
        delivery_date: r[:on]&.iso8601,
        delivered:     r[:delivered],
        carrier:       "amazon",
        email_ids:     [],
        errors:        [],
      }.stringify_keys
    })
    AmazonOrder.clear
  end

  def resolve(target, user=owner)
    ctx = Familiar::TalentContext.new(user, conversation: convo)
    Familiar::LookoutCondition.resolve({ when: "delivery", target: target }, ctx)
  end

  def run(payload)
    markers = [{ talent_name: :remind_when, payload: payload, span: [0, 0] }]
    Familiar::ProposalBuilder.create(user: owner, message: msg, markers: markers)
  end

  describe "resolving the condition" do
    before do
      stock!([
        { name: "Standing Desk", item_id: "B0DESK0001", on: today },
        { name: "Phone Cable", item_id: "B0CABLE001", on: today - 2 },
        { name: "Floor Lamp", item_id: "B0LAMP0001", on: today + 3 },
        { name: "Old Rug", item_id: "B0RUG00001", on: today, delivered: true },
      ])
    end

    it "watches every package with no target", :aggregate_failures do
      found = resolve("")
      expect(found.scope).to eq("delivery")
      expect(found.attunement).to eq("delivery:action::delivered")
      expect(found.human).to eq("when a delivery arrives")
    end

    # Overdue and still expected counts as today's; already here and due later don't.
    it "pins today's to the packages still expected today", :aggregate_failures do
      found = resolve("today")
      expect(found.attunement).to eq("delivery:action::delivered item_id::OR(B0CABLE001 B0DESK0001)")
      expect(found.human).to eq("when today's deliveries arrive")
      expect(found.place_name).to eq("Phone Cable and Standing Desk")
    end

    it "pins one package by a few words of its name", :aggregate_failures do
      found = resolve("the lamp")
      expect(found.attunement).to eq("delivery:action::delivered item_id::B0LAMP0001")
      expect(found.human).to eq("when Floor Lamp arrives")
      expect(found.past).to eq("Floor Lamp arrived")
    end

    it "refuses what could never fire", :aggregate_failures do
      expect { resolve("trampoline") }.to raise_error(RuntimeError, /nothing on the delivery list matches/)
      expect { resolve("rug") }.to raise_error(RuntimeError, /already marked as arrived/)

      stock!([{ name: "Floor Lamp", item_id: "B0LAMP0001", on: today + 3 }])
      expect { resolve("today") }.to raise_error(RuntimeError, /nothing on the delivery list is due today/)
    end

    it "is refused for anyone the list isn't theirs" do
      expect { resolve("", other) }.to raise_error(RuntimeError, /isn't part of this person's setup/)
    end
  end

  describe "firing" do
    before do
      stock!([
        { name: "Standing Desk", item_id: "B0DESK0001", on: today },
        { name: "Phone Cable", item_id: "B0CABLE001", on: today },
        { name: "Floor Lamp", item_id: "B0LAMP0001", on: today + 3 },
      ])
      allow(Familiar::CompanionDelivery).to receive(:deliver_prompt)
    end

    it "tells them as each of today's packages arrives, and not for the others", :aggregate_failures do
      expect {
        run(text: "📦 It's here", when: "delivery", target: "today", repeat: true, expires: "today")
      }.to change(Lookout, :count).by(1)
      lookout = Lookout.last
      expect(lookout.invoked_scope).to eq("delivery")

      Familiar::Deliveries.arrived!(user: owner, match: "lamp")
      expect(lookout.reload.last_fired_at).to be_nil

      Familiar::Deliveries.arrived!(user: owner, match: "desk")
      first = lookout.reload.last_fired_at
      expect(first).to be_present

      travel(1.minute) { Familiar::Deliveries.arrived!(user: owner, match: "cable") }
      expect(lookout.reload.last_fired_at).to be > first
      expect(lookout.fired_at).to be_nil
    end

    it "fires a one-shot lookout once, on that package" do
      run(text: "the desk came", when: "delivery", target: "desk")
      lookout = Lookout.last

      Familiar::Deliveries.arrived!(user: owner, match: "cable")
      expect(lookout.reload.fired_at).to be_nil

      Familiar::Deliveries.arrived!(user: owner, match: "desk")
      expect(lookout.reload.fired_at).to be_present
    end
  end
end

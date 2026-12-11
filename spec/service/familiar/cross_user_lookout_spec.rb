require "rails_helper"

# Cross-user lookouts: "whenever something's added to our Agenda, let Rocco
# know". The lookout is owned by whoever the invocation is for (an agenda's
# owner), and delivery is redirected to notify_user's companion.
RSpec.describe "Familiar cross-user lookouts" do
  let(:rocco)   { create(:user) }
  let(:chelsea) { create(:user) }
  let!(:household) { ChoreHousehold.create!(name: "Home", owner_user: rocco) }
  let!(:rocco_convo) { Conversation.create!(user: rocco, mode: :familiar, name: "Familiar") }

  before do
    # ChoreHousehold auto-adds its owner (rocco) as a manager member.
    ChoreHouseholdMembership.create!(chore_household: household, user: chelsea, role: :member)
    rocco.update!(chore_household_id: household.id)
    chelsea.update!(chore_household_id: household.id)

    allow(Familiar::CompanionDelivery).to receive(:deliver_prompt)
    allow(Familiar::CompanionDelivery).to receive(:deliver_plain)
  end

  # A lookout aimed at somebody else is a message from whoever set it, waiting on
  # a condition instead of a clock — so it goes out bridged, exactly like an
  # immediate message_partner, rather than poking the recipient's companion with
  # a seed. That's what leaves the sender a copy saying it went.
  describe "LookoutMatcher.fire! with a notify_user" do
    def fire!
      convo = Conversation.create!(user: chelsea, mode: :familiar, name: "Hers")
      lookout = Lookout.create!(
        user: chelsea, notify_user: rocco, conversation: convo,
        kind: "prompt", body: "something landed on the shared agenda",
        invoked_scope: "agenda_item", attunement: "agenda_item:action::created", one_shot: false
      )
      Familiar::LookoutMatcher.fire!(lookout, { name: "Vet appt" })
      lookout
    end

    it "relays it from whoever set it, with the detail, and leaves the sender a copy", :aggregate_failures do
      lookout = fire!

      relay = FamiliarRelay.last
      expect(relay.from_user).to eq(chelsea)
      expect(relay.to_user).to eq(rocco)
      expect(relay.body).to include("something landed on the shared agenda", "Vet appt")
      expect(lookout.reload.last_fired_at).to be_present

      copy = chelsea.messages.where("metadata->>'source' = 'relay_copy'").last
      expect(copy&.body).to include("something landed on the shared agenda")
    end

    # An `event` lookout matches on the event NAME, so the payload's name only
    # restates the attunement and is not news to the recipient.
    it "doesn't staple on a detail that only restates what the lookout matched" do
      lookout = Lookout.create!(
        user: rocco, notify_user: chelsea, conversation: rocco_convo,
        kind: "prompt", body: "I'm on my way home.",
        invoked_scope: "event", attunement: "event:name::Transaction action::added",
        one_shot: true
      )
      Familiar::LookoutMatcher.fire!(lookout, { "name" => "Transaction", "action" => "added" })

      expect(FamiliarRelay.last.body).to eq("I'm on my way home.")
    end
  end

  describe "remind_when on an agenda" do
    it "owns the lookout by the calendar's owner and routes the heads-up to the requester" do
      # Chelsea owns the shared calendar; Rocco (editor) sets up the lookout.
      agenda = Agenda.create!(user: chelsea, name: "Ours")
      AgendaShare.create!(agenda: agenda, user: rocco, permission: :editor)

      talent = Familiar::Talents[:remind_when]
      ctx = Familiar::TalentContext.new(rocco, conversation: rocco_convo)
      payload = { text: "something was added to Ours", when: :agenda, target: "Ours", repeat: true }
      confirm = talent[:confirm].call(payload, ctx)
      talent[:execute].call(payload.merge(confirm[:resolved]), ctx)

      lookout = Lookout.last
      expect(lookout.invoked_scope).to eq("agenda_item")
      expect(lookout.user).to eq(chelsea)            # owner, so the invocation reaches it
      expect(lookout.notify_user).to eq(rocco)       # requester still gets told
      expect(lookout.attunement).to eq("agenda_item:action::created agenda_id::#{agenda.id}")
    end

    it "sends a household member a heads-up on their own condition (notify arg)" do
      talent = Familiar::Talents[:remind_when]
      ctx = Familiar::TalentContext.new(rocco, conversation: rocco_convo)
      payload = { text: "Rocco finished the dishes", when: :chore, target: "dishes", notify: chelsea.username, repeat: true }
      confirm = talent[:confirm].call(payload, ctx)
      result  = talent[:execute].call(payload.merge(confirm[:resolved]), ctx)

      lookout = Lookout.last
      expect(lookout.user).to eq(rocco)              # fires on Rocco's own chore
      expect(lookout.notify_user).to eq(chelsea)
      expect(result[:recipient_name]).to eq(chelsea.first_name)
    end
  end

  describe "agenda_item is a watchable scope" do
    it "matches on agenda_id + created action" do
      lookout = Lookout.new(invoked_scope: "agenda_item", attunement: "agenda_item:action::created agenda_id::42")
      expect(lookout.matches?({ action: "created", agenda_id: 42, name: "x" })).to be(true)
      expect(lookout.matches?({ action: "created", agenda_id: 99 })).to be(false)
      expect(lookout.matches?({ action: "updated", agenda_id: 42 })).to be(false)
    end
  end
end

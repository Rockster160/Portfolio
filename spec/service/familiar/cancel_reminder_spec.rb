require "rails_helper"

RSpec.describe "cancel_reminder talent" do
  let(:user)   { create(:user) }
  let(:convo)  { user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current) }
  let(:talent) { Familiar::Talents[:cancel_reminder] }
  let(:ctx)    { Familiar::TalentContext.new(user, conversation: convo) }

  # A lookout's scope is only valid while something in the house is already
  # attuned to it (see Arcana::AttunementMatch.known_scope?). Both lookouts take
  # their `invoked_scope` from here so this always runs first, whatever order the
  # let!s end up in.
  let!(:hass_scope) {
    Spell.create!(user: user, name: "Doorbell", attunement: "hass-sensor:location:doorbell", code: "// noop")
    Familiar::LookoutMatcher.bust_scope_cache!
    "hass-sensor"
  }
  # Identical bodies; the attunement is the only thing telling them apart.
  let!(:rang) {
    Lookout.create!(
      user: user, conversation: convo, body: "🔔 Someone's at the doorbell.",
      invoked_scope: hass_scope, attunement: "hass-sensor:location:doorbell type:rang rang:true", one_shot: false
    )
  }
  let!(:person) {
    Lookout.create!(
      user: user, conversation: convo, body: "🔔 Someone's at the doorbell.",
      invoked_scope: hass_scope, attunement: "hass-sensor:location:/^Doorbell$/ subject:person detected:true",
      one_shot: false
    )
  }

  def confirm(match) = talent[:confirm].call({ match: match }, ctx)

  def run(match)
    resolved = confirm(match)[:resolved]
    talent[:execute].call({ match: match }.merge(resolved), ctx)
  end

  describe "two rows worded the same" do
    it "refuses to pick one, naming both by id and condition" do
      expect { confirm("doorbell") }
        .to raise_error(/##{rang.id}.*##{person.id}/m) { |e| expect(e.message).to include("type:rang", "subject:person") }
    end

    it "takes an id without complaint" do
      expect(confirm(person.id.to_s)[:resolved]).to eq(record_type: :lookout, record_id: person.id)
    end
  end

  # `cancelled_at` is the panel's OFF toggle, not its delete.
  it "deletes the row rather than switching it off, and hands back a dispel that restores it", :aggregate_failures do
    result = run(rang.id.to_s)

    expect(Lookout.find_by(id: rang.id)).to be_nil
    expect(Lookout.find_by(id: person.id)).to be_present
    expect(talent[:receipt].call(result, ctx)).to include("type:rang")

    expect(Familiar::Reverter).to be_reversible(result[:revert])
    expect { Familiar::Reverter.call(result[:revert]) }.to change(Lookout, :count).by(1)
    expect(Lookout.last.attunement).to eq("hass-sensor:location:doorbell type:rang rang:true")
  end

  describe "a row the person switched off from the panel" do
    before { person.update!(cancelled_at: Time.current) }

    # A switched-off row is still a row.
    it "is still findable and still removable" do
      run(person.id.to_s)
      expect(Lookout.find_by(id: person.id)).to be_nil
    end

    it "shows up in context as off rather than vanishing" do
      lookouts = Familiar::Context.build(user, convo)[:active_lookouts]
      off      = lookouts.find { |w| w[:id] == person.id }

      expect(off[:status]).to eq(:off)
      expect(lookouts.find { |w| w[:id] == rang.id }[:status]).to be_nil
    end
  end

  # Removing one is as reversible as setting one, so it runs on proposal
  # rather than waiting on a tap.
  describe "how confidently it removes" do
    let!(:message) {
      convo.messages.create!(
        user: user, direction: :inbound, state: :delivered, body: "stop that one",
        metadata: { "kind" => "familiar" }
      )
    }
    let!(:noon) {
      FamiliarReminder.create!(
        user: user, conversation: convo, body: "Check the bamboo tree and water all the plants.",
        fire_at: 40.minutes.from_now
      )
    }

    def proposed
      Familiar::ProposalBuilder.create(
        user: user, message: message.reload,
        markers: [{ talent_name: :cancel_reminder, payload: { match: noon.id.to_s } }]
      )
    end

    it "takes the reminder away on proposal and leaves a ticked row that untick restores" do
      action = proposed[:action]
      button = action.buttons.first

      expect(button["status"]).to eq("executed")
      expect(button["dispellable"]).to be(true)
      expect(FamiliarReminder.find_by(id: noon.id)).to be_nil

      expect { Familiar::ProposalExecutor.dispel!(action.id, button["id"]) }
        .to change(FamiliarReminder, :count).by(1)
      expect(FamiliarReminder.last.body).to eq("Check the bamboo tree and water all the plants.")
    end
  end

  describe "reminders and lookouts as one list" do
    let!(:reminder) {
      FamiliarReminder.create!(
        user: user, conversation: convo, body: "Grab your Loops!", fire_at: 2.hours.from_now,
      )
    }

    it "finds a reminder by text without being told which table" do
      expect(confirm("Loops")[:resolved]).to eq(record_type: :reminder, record_id: reminder.id)
    end

    it "separates a reminder from a lookout by when it fires" do
      expect(talent[:label].call({ record_type: :reminder, record_id: reminder.id }, ctx)[:sub]).to be_present
    end

    it "says so plainly when nothing matches" do
      expect { confirm("the thing about badgers") }.to raise_error(/may already be gone/)
    end
  end
end

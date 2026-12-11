require "rails_helper"

# Home Assistant posts to /arcana/webhook, which takes the scope off the request,
# so scopes like `hass-sensor` never appear as a literal in app code. A spell
# already attuned to a scope is the evidence that it fires.
RSpec.describe "Familiar keeping a lookout on the house" do
  let(:user)   { create(:user) }
  let!(:convo) { user.conversations.create!(mode: :familiar, name: "Familiar") }
  let(:talent) { Familiar::Talents[:remind_when] }

  let!(:doorbell) {
    spell!(
      "hass-sensor:location:doorbell type:rang rang:true",
      name:        "Doorbell Rung",
      description: "Sends a push notification when the doorbell sensor reports a ring",
    )
  }
  let!(:cameras) {
    spell!(
      "hass-sensor:location",
      name:        "Hass Cameras",
      description: "Records camera detections (pet, person, vehicle, motion) per location",
    )
  }

  def spell!(attunement, name:, description: nil)
    Spell.create!(
      user: user, name: name, attunement: attunement, description: description,
      code: "// noop", enabled: true
    )
  end

  def ctx
    Familiar::TalentContext.new(user, conversation: convo)
  end

  def set!(attunement, phrase: "when someone is seen at the front door")
    args    = { text: "someone's out front", when: "custom", attunement: attunement, when_phrase: phrase }
    confirm = talent[:confirm].call(args, ctx)
    talent[:execute].call(args.merge(confirm[:resolved]), ctx)
  end

  def detection(location:, subject: "person", detected: true)
    { "detected" => detected, "location" => location, "subject" => subject, "device_name" => "#{location} Cam" }
  end

  before { Rails.cache.clear }

  describe "accepting a scope only an integration fires" do
    it "sets a lookout on it that fires for a person at the doorbell and nothing else", :aggregate_failures do
      result = set!("hass-sensor:location:/^Doorbell$/ subject:person detected:true")
      lookout = Lookout.last

      expect(result[:lookout_id]).to eq(lookout.id)
      expect(lookout.invoked_scope).to eq("hass-sensor")
      expect(lookout.matches?(detection(location: "Doorbell"))).to be(true)
      expect(lookout.matches?(detection(location: "Doorbell", subject: "pet"))).to be(false)
      expect(lookout.matches?(detection(location: "Driveway"))).to be(false)
      expect(lookout.matches?(detection(location: "Doorbell", detected: false))).to be(false)
    end

    it "takes the doorbell ring attunement verbatim off their own spell" do
      set!("hass-sensor:location:doorbell type:rang rang:true", phrase: "when the doorbell rings")
      ring = { "location" => "doorbell", "type" => "rang", "rang" => true }

      expect(Lookout.last.matches?(ring)).to be(true)
    end
  end

  # The relaxation is bounded by real attunements, not by giving up on the check -
  # a scope no spell has ever been attuned to is still a lookout that sits there
  # forever, and they'd never find out.
  describe "still refusing what could never fire" do
    it "rejects an invented scope" do
      expect { set!("hass-doorbel:rang:true") }.to raise_error(/"hass-doorbel"/)
    end

    it "rejects one the person has no spell for, even if someone else does" do
      Spell.create!(
        user:       create(:user),
        name:       "Their sensor",
        attunement: "hass-whatever",
        code:       "// noop",
        enabled:    true,
      )

      expect { set!("hass-whatever:x:1") }.to raise_error(/fire/)
    end

    it "refuses to store one past the talent either" do
      lookout = Lookout.new(
        user: user, conversation: convo, body: "x",
        invoked_scope: "hass-nope", attunement: "hass-nope:x", match: {}
      )

      expect(lookout).not_to be_valid
    end

    # An archived or disabled spell is not evidence the scope still fires.
    it "doesn't count a spell that isn't running" do
      spell!("hass-retired", name: "Old").update!(enabled: false)

      expect { set!("hass-retired:x:1") }.to raise_error(/fire/)
    end
  end

  describe "the invocation actually reaching the lookout" do
    it "fires the lookout off a webhook-shaped invocation, and only for the detection asked for" do
      set!("hass-sensor:location:/^Doorbell$/ subject:person detected:true")
      lookout = Lookout.last
      allow(Familiar::CompanionDelivery).to receive(:deliver_prompt)

      ::Arcana.invoke(user, :"hass-sensor", detection(location: "Backyard"))
      expect(Familiar::CompanionDelivery).not_to have_received(:deliver_prompt)

      ::Arcana.invoke(user, :"hass-sensor", detection(location: "Doorbell"))
      expect(Familiar::CompanionDelivery).to have_received(:deliver_prompt).once
      expect(lookout.reload.fired_at).to be_present
    end
  end

  describe "finding it in the first place" do
    let(:guide) { Familiar::Oracle::AttunementTalent.new(user, convo) }

    def search(about)
      JSON.parse(guide.call("about" => about, "scope" => nil))
    end

    # The word they used is "doorbell". Nothing anywhere exposes the string
    # "hass-sensor" to them or to the model, so the search has to bridge it.
    it "bridges the word they said to the scope a spell is attuned to", :aggregate_failures do
      doorbell = search("doorbell")
      expect(doorbell.fetch("matches").pluck("attunement")).to include("hass-sensor:location:doorbell type:rang rang:true")
      # Scope names are unguessable from outside, so the index is how the model
      # learns `hass-sensor` is a thing at all.
      expect(doorbell.fetch("scopes")).to include("hass-sensor" => 2)

      expect(search("front yard camera").fetch("matches").pluck("attunement")).to include("hass-sensor:location")
    end

    it "comes back empty for something not wired, or filler words alone", :aggregate_failures do
      expect(search("aquarium").fetch("matches")).to be_empty
      expect(search("the a my").fetch("matches")).to be_empty
    end
  end
end

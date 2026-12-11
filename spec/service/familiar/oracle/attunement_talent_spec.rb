require "rails_helper"

# The syntax doc explains the shape; the examples are what stop an attunement from
# parsing cleanly and then never firing. A key that doesn't exist in a scope's
# payload is invisible to every static check, so the only reliable source is
# attunements already working on the person's own spells.
RSpec.describe Familiar::Oracle::AttunementTalent do
  let(:user)   { create(:user) }
  let(:convo)  { user.conversations.create!(mode: :familiar) }
  let(:talent) { described_class.new(user, convo) }

  def spell!(attunement, name:, description: nil)
    Spell.create!(
      user: user, name: name, attunement: attunement, description: description,
      code: "// noop", enabled: true
    )
  end

  def call(args={})
    JSON.parse(talent.call(args.stringify_keys))
  end

  # The raw travel scopes are here and look like the answer; the named
  # condition is the one that covers both devices in one lookout.
  it "sends an arrive-or-leave search to the travel condition" do
    expect(call(about: "phone or car arrives or departs")["next"]).to match(/when: "travel"/)
    expect(call(about: "doorbell")["next"]).not_to match(/when: "travel"/)
  end

  it "returns real attunements off the person's own spells, described or named" do
    spell!("item:action:added", name: "List ping", description: "Pings when a list gains an item")
    spell!("event:action:added", name: "Event logger")

    expect(call["examples"]).to include(
      { "attunement" => "item:action:added", "does" => "Pings when a list gains an item" },
      { "attunement" => "event:action:added", "does" => "Event logger" },
    )
  end

  it "puts the asked-for scope's examples first, since those key paths transfer" do
    spell!("email:from:bank", name: "Bank mail")
    spell!("item:action:added", name: "List ping")

    expect(call(scope: "item")["examples"].first["attunement"]).to eq("item:action:added")
  end

  # A sigil spell's attunement is a signature, not an invocation pattern - copying
  # one would produce something that never fires.
  it "leaves sigil-signature attunements out" do
    spell!('sigil("Temp" TAB Numeric)::Boolean', name: "Set temp")
    spell!("item:action:added", name: "List ping")

    expect(call["examples"].pluck("attunement")).to eq(["item:action:added"])
  end

  # The examples are a THIN source, and they were the only one. Every appliance
  # in the house arrives on a spell whose whole attunement is the bare word
  # `hass-trigger`, so no example contains the word "dryer" or the keys it's
  # told apart by — and asked to watch the dryer, the model found the `laundry`
  # scope (a button, which only ever fires a start) and wrote a dead lookout.
  describe "what the invocations really carry" do
    before do
      Rails.cache.clear
      Familiar::InvocationShapes.observe(user, "hass-trigger", { "device_name" => "Dryer", "type" => "stop" })
      Rails.cache.delete("familiar:shape:#{user.id}:hass-trigger")
      Familiar::InvocationShapes.observe(user, "hass-trigger", { "device_name" => "Washer", "type" => "start" })
    end

    it "lists each scope's real fields and the values they actually take" do
      expect(call["payloads"]["hass-trigger"]).to include(
        "device_name (string: Dryer | Washer)", "type (string: start | stop)"
      )
    end

    it "names the house devices, which appear in no spell and no example" do
      allow(Familiar::DeviceStates).to receive(:for_user).and_return([
        { device: "Dryer", state: "stop" },
        { device: "Washer", state: "stop" },
      ])

      expect(call["devices"]["names"]).to eq(%w[Dryer Washer])
    end

    it "leaves devices out entirely when the house has never reported" do
      allow(Familiar::DeviceStates).to receive(:for_user).and_return([])

      expect(call).not_to have_key("devices")
    end
  end

  # The scope index and the search are the discovery half. A scope fed by an
  # integration has no name anyone could guess (`hass-sensor`), and it appears
  # in no context section, so without these the only honest answer to "can you
  # watch the doorbell" is a wrong no.
  describe "discovery" do
    it "counts what's attuned to each scope, busiest first" do
      spell!("email:from:bank", name: "Bank mail")
      spell!("item:action:added", name: "List ping")
      spell!("item:action:removed", name: "List unping")

      expect(call["scopes"].to_a).to eq([["item", 2], ["email", 1]])
    end

    it "searches names, descriptions and attunements together" do
      spell!("hass-sensor:location:doorbell", name: "Ring", description: "Pushes when the bell is rung")
      spell!("item:action:added", name: "List ping")

      expect(call(about: "doorbell").fetch("matches").pluck("attunement"))
        .to eq(["hass-sensor:location:doorbell"])
    end

    it "ranks a spell matching more of the phrase above one matching less" do
      spell!("hass-sensor:location:backyard", name: "Backyard camera")
      spell!("hass-sensor:location:doorbell", name: "Front door camera")

      expect(call(about: "front door camera").fetch("matches").first["does"]).to eq("Front door camera")
    end

    # An omitted search is a different question from one that found nothing,
    # and an empty array would read as the latter.
    it "leaves the key out entirely when nothing was searched for" do
      expect(call).not_to have_key("matches")
    end
  end
end

RSpec.describe Archetypes::PasteText do
  let(:user) { create(:user) }

  def round_trip(archetype)
    read = described_class.call(Archetypes::CopyText.new(archetype).text)
    [read, Enchantments::Definition.normalize(read.definition, kind: read.kind)]
  end

  it "reads back everything Copy as Arcana writes for an archetype" do
    archetype = user.archetypes.create!(
      name:       "Pet",
      definition: {
        traits:       [
          { name: "nap_length", type: "duration", default: "2h" },
          { name: "meal_times", type: "schedule", default: "09:00 19:00" },
          { name: "quiet_until", type: "date" },
          { name: "quiet_length", type: "duration", default: "30m" },
        ],
        enchantments: [
          { name: "sleep", forms: [{ name: "awake", start: true }, { name: "napping" }] },
          { name: "place", forms: %w[home gone] },
          { name: "food", forms: %w[fed hungry] },
          { name: "volume", forms: %w[normal quiet] },
        ],
        shifts:       [
          {
            name:     "nap_toggle",
            cooldown: "15s",
            routes:   [{ from: "awake", to: "napping" }, { from: "napping", to: "awake" }],
          },
          { name: "leave", routes: [{ from: "home", to: "gone" }, { from: "napping", to: "awake" }] },
          { name: "unquiet", routes: [{ from: "quiet", to: "normal" }] },
          { name: "get_hungry", routes: [{ from: "fed", to: "hungry" }] },
        ],
        signs:        [
          { name: "around", parts: [{ is: "awake" }, { is: "home" }] },
          { name: "settled", parts: [{ sign: "around", held: "2m" }, { is: "quiet", not: true }] },
          { name: "loose", mode: "any", parts: [{ instance: "LaundryGate", is: "open" }] },
        ],
        timers:       [
          { name: "wake", while: "napping", at: { amount: "nap_length" }, progress: true },
          { name: "take_cover", while: "napping", at: { from: "wake", sign: "-", amount: "5m" } },
          { name: "ring", while: "napping", at: { from: "wake" }, every: "5m", only_when: "normal" },
          { name: "meal", while: "fed", at: { from: "meal_times", gap: "3h" }, send: "get_hungry" },
          { name: "meal_bell", while: "fed", at: { from: "meal_times", sign: "-", amount: "10m" }, each_slot: true },
          {
            name:  "quiet_ends",
            while: "quiet",
            send:  "unquiet",
            at:    { from: "quiet_until", fallback: { amount: "quiet_length" } },
          },
          { name: "chime", while: "settled", at: { amount: "5m" }, every: "5m" },
        ],
        methods:      [
          { name: "quietFor", spell: "Whisper Quiet For" },
          { name: "count", spell: "Pet Count", on: "class" },
        ],
      },
    )
    read, definition = round_trip(archetype)
    expect(Archetypes::CopyText.new(archetype).text).to include("TimerData.eachSlot(true)")
    expect(Archetypes::CopyText.new(archetype).text).to include("TimerData.showProgress(true)")
    expect(read.name).to eq("Pet")
    expect(read.kind).to eq(:standard)
    expect(definition.slice("traits", "enchantments", "signs", "methods")).to eq(
      archetype.definition.slice("traits", "enchantments", "signs", "methods"),
    )
    expect(definition["shifts"]).to match_array(archetype.definition["shifts"])
    expect(definition["timers"]).to match_array(archetype.definition["timers"])
  end

  it "reads back a standalone enchantment" do
    archetype = user.archetypes.create!(
      name:       "Kennel",
      kind:       :enchantment,
      definition: {
        enchantments: [{ forms: %w[closed open] }],
        shifts:       [{ name: "open", routes: [{ from: "closed", to: "open" }] }],
      },
    )
    read, definition = round_trip(archetype)
    expect(read.kind).to eq(:enchantment)
    expect(definition).to eq(archetype.definition)
  end

  it "keeps every second of a length through Copy as Arcana" do
    archetype = user.archetypes.create!(
      name:       "Kettle",
      definition: {
        traits:       [{ name: "steep", type: "duration", default: "4m30s" }],
        enchantments: [{ name: "heat", forms: %w[cold hot] }],
        shifts:       [{ name: "boil", cooldown: "1m30s", routes: [{ from: "cold", to: "hot" }] }],
        timers:       [{ name: "ready", while: "hot", at: { amount: "1h0m5s" } }],
      },
    )
    _read, definition = round_trip(archetype)
    expect(definition.dig("traits", 0, "default")).to eq(270)
    expect(definition.dig("shifts", 0, "cooldown")).to eq(90)
    expect(definition.dig("timers", 0, "at", "amount")).to eq(3_605)
  end

  it "refuses text that isn't an archetype" do
    expect { described_class.call("x = Universal.print(\"hi\")::String") }.to raise_error(described_class::Invalid)
  end
end

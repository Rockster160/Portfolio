RSpec.describe JilClasses::PasteText do
  let(:user) { create(:user) }

  def round_trip(klass)
    read = described_class.call(JilClasses::CopyText.new(klass).text)
    [read, StateMachines::Definition.normalize(read.definition, kind: read.kind)]
  end

  it "reads back everything Copy as Jil writes for a class" do
    klass = user.jil_classes.create!(
      name:       "Pet",
      definition: {
        values:   [
          { name: "nap_length", type: "duration", default: "2h" },
          { name: "meal_times", type: "schedule", default: "09:00 19:00" },
          { name: "quiet_until", type: "date" },
          { name: "quiet_length", type: "duration", default: "30m" },
        ],
        machines: [
          { name: "sleep", states: [{ name: "awake", start: true }, { name: "napping" }] },
          { name: "place", states: %w[home gone] },
          { name: "food", states: %w[fed hungry] },
          { name: "volume", states: %w[normal quiet] },
        ],
        events:   [
          {
            name:     "nap_toggle",
            cooldown: "15s",
            routes:   [{ from: "awake", to: "napping" }, { from: "napping", to: "awake" }],
          },
          { name: "leave", routes: [{ from: "home", to: "gone" }, { from: "napping", to: "awake" }] },
          { name: "unquiet", routes: [{ from: "quiet", to: "normal" }] },
          { name: "get_hungry", routes: [{ from: "fed", to: "hungry" }] },
        ],
        checks:   [
          { name: "around", parts: [{ is: "awake" }, { is: "home" }] },
          { name: "settled", parts: [{ check: "around", held: "2m" }, { is: "quiet", not: true }] },
          { name: "loose", mode: "any", parts: [{ instance: "LaundryGate", is: "open" }] },
        ],
        timers:   [
          { name: "wake", while: "napping", at: { amount: "nap_length" } },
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
        methods:  [
          { name: "quietFor", task: "Whisper Quiet For" },
          { name: "count", task: "Pet Count", on: "class" },
        ],
      },
    )
    read, definition = round_trip(klass)
    expect(JilClasses::CopyText.new(klass).text).to include("TimerData.eachSlot(true)")
    expect(read.name).to eq("Pet")
    expect(read.kind).to eq(:standard)
    expect(definition.slice("values", "machines", "checks", "methods")).to eq(
      klass.definition.slice("values", "machines", "checks", "methods"),
    )
    expect(definition["events"]).to match_array(klass.definition["events"])
    expect(definition["timers"]).to match_array(klass.definition["timers"])
  end

  it "reads back a standalone machine" do
    klass = user.jil_classes.create!(
      name:       "Kennel",
      kind:       :machine,
      definition: {
        machines: [{ states: %w[closed open] }],
        events:   [{ name: "open", routes: [{ from: "closed", to: "open" }] }],
      },
    )
    read, definition = round_trip(klass)
    expect(read.kind).to eq(:machine)
    expect(definition).to eq(klass.definition)
  end

  it "keeps every second of a length through Copy as Jil" do
    klass = user.jil_classes.create!(
      name:       "Kettle",
      definition: {
        values:   [{ name: "steep", type: "duration", default: "4m30s" }],
        machines: [{ name: "heat", states: %w[cold hot] }],
        events:   [{ name: "boil", cooldown: "1m30s", routes: [{ from: "cold", to: "hot" }] }],
        timers:   [{ name: "ready", while: "hot", at: { amount: "1h0m5s" } }],
      },
    )
    _read, definition = round_trip(klass)
    expect(definition.dig("values", 0, "default")).to eq(270)
    expect(definition.dig("events", 0, "cooldown")).to eq(90)
    expect(definition.dig("timers", 0, "at", "amount")).to eq(3_605)
  end

  it "refuses text that isn't a class" do
    expect { described_class.call("x = Global.print(\"hi\")::String") }.to raise_error(described_class::Invalid)
  end
end

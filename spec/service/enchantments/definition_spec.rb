RSpec.describe Enchantments::Definition do
  def errors_for(**raw)
    described_class.new(described_class.normalize(raw, kind: :standard)).errors
  end

  let(:sleep_enchantment) { { name: "sleep", forms: %w[awake napping] } }

  it "keeps `due` free for the timer payload" do
    errors = errors_for(enchantments: [sleep_enchantment], signs: [{ name: "due", parts: [{ is: "awake" }] }])
    expect(errors).to include("`due` is a reserved name")
  end

  it "keeps the invocation payload's own keys free" do
    errors = errors_for(
      enchantments: [sleep_enchantment],
      signs:        [{ name: "shift", parts: [{ is: "awake" }] }],
      traits:       [{ name: "archetype", type: "string" }],
    )
    expect(errors).to include("`shift` is a reserved name", "`archetype` is a reserved name")
  end

  it "refuses traits and methods named like a method every instance already answers" do
    errors = errors_for(
      enchantments: [sleep_enchantment],
      traits:       [{ name: "presence", type: "string" }, { name: "inspect", type: "number" }],
      methods:      [
        { name: "timer", spell: "Timer Spell" },
        { name: "new", spell: "New Spell", on: "class" },
      ],
    )
    expect(errors).to include(
      a_string_including("`.presence`"),
      a_string_including("`.inspect`"),
      a_string_including("`.timer`"),
      a_string_including("`.new`"),
    )
  end

  it "leaves names nothing built in answers to alone" do
    errors = errors_for(
      enchantments: [sleep_enchantment],
      traits:       [{ name: "nap_length", type: "duration", default: "2h" }],
      methods:      [{ name: "quietFor", spell: "Quiet Spell" }],
    )
    expect(errors).to be_empty
  end

  it "refuses a schedule default that isn't a time of day rather than reading it as midnight" do
    errors = errors_for(
      enchantments: [sleep_enchantment],
      traits:       [{ name: "meals", type: "schedule", default: "noon 9" }],
    )
    expect(errors).to include("Trait `meals` holds a time that isn't HH:MM")
    expect(described_class.schedule_times("9 17:30")).to eq(%w[09:00 17:30])
  end

  it "names a standalone enchantment's getter after the form" do
    spec = described_class.new(
      described_class.normalize({ forms: %w[open closed] }, kind: :enchantment),
      kind: :enchantment,
    )
    expect(spec.enchantments.pluck("name")).to eq(["form"])
    expect(spec.form_getter("form")).to eq("form")
    expect(spec.start_form("form")).to eq("open")
  end
end

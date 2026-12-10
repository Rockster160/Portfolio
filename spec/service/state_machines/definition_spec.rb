RSpec.describe StateMachines::Definition do
  def errors_for(**raw)
    described_class.new(described_class.normalize(raw, kind: :standard)).errors
  end

  let(:machine) { { name: "sleep", states: %w[awake napping] } }

  it "keeps `due` free for the timer payload" do
    expect(errors_for(machines: [machine], checks: [{ name: "due", parts: [{ is: "awake" }] }])).to include(
      "`due` is a reserved name",
    )
  end

  it "refuses values and methods named like a method every instance already answers" do
    errors = errors_for(
      machines: [machine],
      values:   [{ name: "presence", type: "string" }, { name: "inspect", type: "number" }],
      methods:  [{ name: "timer", task: "Timer Task" }, { name: "new", task: "New Task", on: "class" }],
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
      machines: [machine],
      values:   [{ name: "nap_length", type: "duration", default: "2h" }],
      methods:  [{ name: "quietFor", task: "Quiet Task" }],
    )
    expect(errors).to be_empty
  end

  it "refuses a schedule default that isn't a time of day rather than reading it as midnight" do
    errors = errors_for(machines: [machine], values: [{ name: "meals", type: "schedule", default: "noon 9" }])
    expect(errors).to include("Value `meals` holds a time that isn't HH:MM")
    expect(described_class.schedule_times("9 17:30")).to eq(%w[09:00 17:30])
  end
end

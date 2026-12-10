RSpec.describe Jil::Methods::StateObject do
  let(:user) { create(:user) }
  let!(:pet) {
    user.jil_classes.create!(
      name:       "Pet",
      definition: {
        values:   [{ name: "nap_length", type: "duration", default: "2h" }],
        machines: [{ name: "sleep", states: %w[awake napping overnight] }],
        events:   [{ name: "nap_toggle", routes: [{ from: "awake", to: "napping" }, { from: "napping", to: "awake" }] }],
        checks:   [{ name: "asleep", mode: "any", parts: [{ is: "napping" }, { is: "overnight" }] }],
        timers:   [{ name: "wake", while: "napping", at: { amount: "nap_length" } }],
      },
    )
  }
  let!(:whisper) { StateMachines::Engine.create!(user, pet, "Whisper") }
  let(:schema) { File.read(Jil::Validator.schema_path) + StateMachines::Schema.for(user) }

  def run(code)
    Jil::Validator.validate!(code, schema: schema)
    Jil::Executor.call(user, code).ctx
  end

  it "reads states and checks and sends events through the generated methods" do
    ctx = run(
      <<~JIL,
        whisper = Pet.find("Whisper")::Pet
        before = whisper.sleep_state()::String
        moved = whisper.nap_toggle!()::Boolean
        after = whisper.sleep_state()::String
        asleep = whisper.asleep?()::Boolean
        napping = whisper.napping?()::Boolean
        again = whisper.fire!("nap_toggle")::Boolean
      JIL
    )
    values = ctx[:vars].transform_values { |var| var[:value] }
    expect(ctx[:error]).to be_blank
    expect(values).to include(before: "awake", moved: true, after: "napping", asleep: true, napping: true, again: true)
  end

  it "reads and changes a duration value in minutes, moving the timer with it" do
    ctx = run(
      <<~JIL,
        whisper = Pet.find("Whisper")::Pet
        length = whisper.nap_length()::Numeric
        moved = whisper.nap_toggle!()::Boolean
        changed = whisper.nap_length!(90)::Pet
        wake = changed.timer("wake")::Date
      JIL
    )
    expect(ctx[:error]).to be_blank
    expect(ctx.dig(:vars, :length, :value)).to eq(120)
    expect(ctx.dig(:vars, :wake, :value)).to be_within(5.seconds).of(90.minutes.from_now)
  end

  it "says what a method does in the schema the editor reads" do
    text = StateMachines::Schema.for(user)
    expect(text).to include("[Pet]")
    expect(text).to include(".sleep_state::String // The sleep machine's state right now, by name: awake, napping or overnight.")
    expect(text).to include(".asleep?::Boolean // Check asleep: napping or overnight.")
    expect(Task.schema(user)).to include(".nap_toggle!::Boolean")
  end

  context "with methods backed by function tasks" do
    before do
      user.tasks.create!(
        name:     "Pet Greeting",
        listener: "function(\"Word\" TAB String)::String",
        code:     <<~'JIL',
          args = Global.functionParams({
            word = Keyword.Item()::String
          })::Array
          me = Keyword.Self()::Pet
          who = me.name()::String
          out = Global.return("#{word} #{who}")::String
        JIL
      )
      user.tasks.create!(
        name:     "Pet Count",
        listener: "function()::Numeric",
        code:     <<~JIL,
          pets = Pet.all()::Array
          count = pets.length()::Numeric
          out = Global.return(count)::Numeric
        JIL
      )
      pet.update!(
        definition: pet.definition.merge(
          "methods" => [
            { name: "greet", task: "Pet Greeting" },
            { name: "count", task: "Pet Count", on: "class" },
          ],
        ),
      )
    end

    it "runs an instance method with Self, and a singleton on the class" do
      ctx = run(
        <<~JIL,
          whisper = Pet.find("Whisper")::Pet
          hello = whisper.greet("Hi")::String
          count = Pet.count()::Numeric
        JIL
      )
      expect(ctx[:error]).to be_blank
      expect(ctx.dig(:vars, :hello, :value)).to eq("Hi Whisper")
      expect(ctx.dig(:vars, :count, :value)).to eq(1)
      expect(StateMachines::Schema.for(user)).to include("  #count()::Numeric", "  .greet(\"Word\" TAB String)::String")
    end
  end

  it "refuses a method the class doesn't have" do
    ctx = Jil::Executor.call(
      user,
      <<~JIL,
        whisper = Pet.find("Whisper")::Pet
        bad = whisper.bark!()::Boolean
      JIL
    ).ctx
    expect(ctx[:error]).to include("Pet has no method `bark!`")
  end
end

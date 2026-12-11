RSpec.describe Arcana::Runes::ArchetypeInstance do
  let(:user) { create(:user) }
  let!(:pet) {
    user.archetypes.create!(
      name:       "Pet",
      definition: {
        traits:       [{ name: "nap_length", type: "duration", default: "2h" }],
        enchantments: [{ name: "sleep", forms: %w[awake napping overnight] }],
        shifts:       [{ name: "nap_toggle", routes: [{ from: "awake", to: "napping" }, { from: "napping", to: "awake" }] }],
        signs:        [{ name: "asleep", mode: "any", parts: [{ is: "napping" }, { is: "overnight" }] }],
        timers:       [{ name: "wake", while: "napping", at: { amount: "nap_length" } }],
      },
    )
  }
  let!(:whisper) { Enchantments::Engine.create!(user, pet, "Whisper") }
  let(:schema) { File.read(Arcana::Validator.schema_path) + Enchantments::Schema.for(user) }

  def run(code)
    Arcana::Validator.validate!(code, schema: schema)
    ::Arcana.cast(user, code).ctx
  end

  it "reads forms and signs and sends shifts through the generated methods" do
    ctx = run(
      <<~ARCANA,
        whisper = Pet.find("Whisper")::Pet
        before = whisper.sleep_form()::String
        moved = whisper.nap_toggle!()::Boolean
        after = whisper.sleep_form()::String
        asleep = whisper.asleep?()::Boolean
        napping = whisper.napping?()::Boolean
        again = whisper.shift!("nap_toggle")::Boolean
      ARCANA
    )
    results = ctx[:vars].transform_values { |var| var[:value] }
    expect(ctx[:error]).to be_blank
    expect(results).to include(before: "awake", moved: true, after: "napping", asleep: true, napping: true, again: true)
  end

  it "reads and changes a duration trait in minutes, moving the timer with it" do
    ctx = run(
      <<~ARCANA,
        whisper = Pet.find("Whisper")::Pet
        length = whisper.nap_length()::Numeric
        moved = whisper.nap_toggle!()::Boolean
        changed = whisper.nap_length!(90)::Pet
        wake = changed.timer("wake")::Date
      ARCANA
    )
    expect(ctx[:error]).to be_blank
    expect(ctx.dig(:vars, :length, :value)).to eq(120)
    expect(ctx.dig(:vars, :wake, :value)).to be_within(5.seconds).of(90.minutes.from_now)
  end

  it "says what a method does in the schema the editor reads" do
    text = Enchantments::Schema.for(user)
    expect(text).to include("[Pet]")
    expect(text).to include(".sleep_form::String // The sleep enchantment's form right now, by name: awake, napping or overnight.")
    expect(text).to include(".asleep?::Boolean // Sign asleep: napping or overnight.")
    expect(Spell.schema(user)).to include(".nap_toggle!::Boolean")
  end

  context "with methods backed by sigil spells" do
    before do
      user.spells.create!(
        name:       "Pet Greeting",
        attunement: "sigil(\"Word\" TAB String)::String",
        code:       <<~'ARCANA',
          args = Universal.sigilParams({
            word = Keyword.Item()::String
          })::Array
          me = Keyword.Self()::Pet
          who = me.name()::String
          out = Universal.return("#{word} #{who}")::String
        ARCANA
      )
      user.spells.create!(
        name:       "Pet Count",
        attunement: "sigil()::Numeric",
        code:       <<~ARCANA,
          pets = Pet.all()::Array
          count = pets.length()::Numeric
          out = Universal.return(count)::Numeric
        ARCANA
      )
      pet.update!(
        definition: pet.definition.merge(
          "methods" => [
            { name: "greet", spell: "Pet Greeting" },
            { name: "count", spell: "Pet Count", on: "class" },
          ],
        ),
      )
    end

    it "runs an instance method with Self, and a singleton on the archetype" do
      ctx = run(
        <<~ARCANA,
          whisper = Pet.find("Whisper")::Pet
          hello = whisper.greet("Hi")::String
          count = Pet.count()::Numeric
        ARCANA
      )
      expect(ctx[:error]).to be_blank
      expect(ctx.dig(:vars, :hello, :value)).to eq("Hi Whisper")
      expect(ctx.dig(:vars, :count, :value)).to eq(1)
      expect(Enchantments::Schema.for(user)).to include("  #count()::Numeric", "  .greet(\"Word\" TAB String)::String")
    end
  end

  it "refuses a method the archetype doesn't have" do
    ctx = ::Arcana.cast(
      user,
      <<~ARCANA,
        whisper = Pet.find("Whisper")::Pet
        bad = whisper.bark!()::Boolean
      ARCANA
    ).ctx
    expect(ctx[:error]).to include("Pet has no method `bark!`")
  end
end

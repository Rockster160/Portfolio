require "rails_helper"

# Every spell Familiar may reach goes through one talent. The spell's attunement
# says whether it's a sigil (cast with arguments, returns a value) or an
# invocation (its scope invoked with data), so the model only has to name it -
# and a wrong shape for that kind is refused with what the spell actually takes.
RSpec.describe "cast_spell talent" do
  let(:user)   { create(:user) }
  let!(:convo) { user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current) }

  let!(:skip_nap) {
    Spell.create!(
      user: user, name: "Whisper Skip Nap", attunement: "sigil()::String", code: "// noop",
      enabled: true, familiar_enabled: true, description: "Skips Whisper's next nap."
    )
  }
  let!(:tesla) {
    Spell.create!(
      user: user, name: "Tesla Start", attunement: 'sigil("Temp" TAB Numeric BR "Dest" TAB String)::Boolean',
      code: "// noop", enabled: true, familiar_enabled: true, description: "Starts the car."
    )
  }
  let!(:laundry) {
    Spell.create!(
      user: user, name: "Laundry Button", attunement: 'hass-button:device_name::"Laundry Button"',
      code: "// noop", enabled: true, familiar_enabled: true, description: "Starts the laundry timer."
    )
  }
  let!(:chill) {
    Spell.create!(
      user: user, name: "Chill Mode", attunement: "chill-mode", code: "// noop",
      enabled: true, familiar_enabled: true, description: "Dims the lights."
    )
  }

  before { allow(MonitorChannel).to receive(:broadcast_to) }

  def run(payload)
    Familiar::Oracle::Turn.resolve_call(
      Familiar::Talents[:cast_spell],
      { name: "cast_spell", arguments: payload, call_id: "c1" },
      user: user, conversation: convo,
    ).first
  end

  def chip
    convo.messages.where("metadata->>'kind' = 'familiar_activity'").last
  end

  describe "a sigil" do
    it "calls it with no arguments and hands back what it said" do
      allow_any_instance_of(Spell).to receive(:execute).and_return(instance_double(::Arcana::Casting, result: "Next nap is at 5pm"))

      result = run({ name: "Whisper Skip Nap" })

      expect(result[:status]).to eq(:answered)
      expect(result[:answer]).to eq("Next nap is at 5pm")
      expect(chip.body).to include("Whisper Skip Nap")
    end

    # A camera spell posts its frame as a message of its own and returns only a
    # time, so the id is how the turn gets to look at what it's describing.
    it "hands back the picture it posted, so it can be opened before it's described" do
      frame = nil
      allow_any_instance_of(Spell).to receive(:execute) {
        frame = convo.messages.create!(user: user, direction: :inbound, state: :delivered, body: "")
        frame.files.attach(io: StringIO.new("bytes"), filename: "camera.jpg", content_type: "image/jpeg")
        instance_double(::Arcana::Casting, result: "Printer frame from now.")
      }

      result = run({ name: "Whisper Skip Nap" })

      expect(result[:images]).to eq([frame.id])
      expect(result[:how]).to include("view_image", "message #{frame.id}")
    end

    it "passes its arguments in signature order" do
      allow_any_instance_of(Spell).to receive(:execute) { |spell, input, **|
        expect(spell).to eq(tesla)
        expect(input).to include("temp" => 72, "dest" => "Home", "params" => [72, "Home"])
        instance_double(::Arcana::Casting, result: nil)
      }

      expect(run({ name: "Tesla Start", args: { dest: "Home", temp: 72 } })[:status]).to eq(:answered)
    end

    # The refusal names what the spell does take, so the model can retry.
    it "refuses an argument the signature doesn't have, as args or as data, naming the ones it does", :aggregate_failures do
      expect_any_instance_of(Spell).not_to receive(:execute)

      expect(run({ name: "Tesla Start", args: { temperature: 72 } }).to_s).to include("`temp`, `dest`", "`temperature`")
      expect(run({ name: "Tesla Start", data: "temperature:72" })[:error]).to include("`temperature`")
    end

    it "refuses arguments to one that takes none" do
      expect(run({ name: "Whisper Skip Nap", args: { when: "5pm" } }).to_s).to include("takes no arguments")
    end

    it "reads data sent in place of its arguments as the arguments" do
      allow_any_instance_of(Spell).to receive(:execute) { |_spell, input, **|
        expect(input).to include("temp" => "72", "dest" => "Home")
        instance_double(::Arcana::Casting, result: nil)
      }

      expect(run({ name: "Tesla Start", data: "temp:72 dest:Home" })[:status]).to eq(:answered)
    end

    it "prefers a sigil when the call carries arguments" do
      Spell.create!(
        user: user, name: "Tesla Start Scene", attunement: "tesla-start-scene", code: "// noop",
        enabled: true, familiar_enabled: true
      )
      allow_any_instance_of(Spell).to receive(:execute) { |spell, *, **|
        expect(spell).to eq(tesla)
        instance_double(::Arcana::Casting, result: nil)
      }
      expect(Arcana).not_to receive(:invoke)

      run({ name: "Tesla", args: { temp: 70 } })
    end
  end

  describe "an invocation" do
    it "invokes its scope with the data its attunement wants, and says what it said" do
      fired = laundry.tap { |t| allow(t).to receive(:last_message).and_return("Laundry timer started") }
      expect(Arcana).to receive(:invoke).with(user, :"hass-button", { device_name: "Laundry Button" }, anything).and_return([fired])

      result = run({ name: "Laundry Button", data: "device_name:Laundry Button" })

      expect(result[:status]).to eq(:answered)
      expect(result[:answer]).to eq("Laundry timer started")
      expect(chip.body).to include("Laundry Button")
    end

    # "Add Filament" only opens a form and says nothing, so the ids are how the
    # turn goes on to fill that form instead of stopping at "it was invoked".
    it "hands back the form it opened, so it can be filled in the same turn" do
      older = user.summonses.create!(question: "Earlier survey", created_at: 1.hour.ago)
      opened = nil
      allow(Arcana).to receive(:invoke) {
        opened = user.summonses.create!(question: "Add Filament")
        []
      }

      result = run({ name: "Chill Mode" })

      expect(result[:summonses]).to eq([{ id: opened.id, title: "Add Filament" }])
      expect(result[:summonses].pluck(:id)).not_to include(older.id)
      expect(result[:how]).to include("read_summons", "answer_summons", "summons #{opened.id}")
      expect(result[:how]).not_to include("It was invoked")
    end

    it "keeps what the spell said beside the form it opened" do
      said = chill.tap { |t| allow(t).to receive(:last_message).and_return("Pick a spool") }
      allow(Arcana).to receive(:invoke) {
        user.summonses.create!(question: "Set Current Filament")
        [said]
      }

      result = run({ name: "Chill Mode" })

      expect(result[:how]).to include("read_summons", "`answer` is what the automation itself said")
    end

    it "says it didn't go through when a spell it calls fails underneath it", :aggregate_failures do
      allow(::Arcana::Errors).to receive(:report)
      Spell.create!(
        user: user, name: "Broken Script", attunement: "sigil()", enabled: true,
        code: "x = Spellbook.NothingByThisName()::Any\n"
      )
      chill.update!(code: "result = Spellbook.BrokenScript({})::Any\n")

      result = run({ name: "Chill Mode" })

      expect(result[:fired]).to be(false)
      expect(result[:how]).to include("crashed partway through")
      expect(chip.body).to eq("**Chill Mode** didn't go through")
      expect(chip.metadata["ok"]).to be(false)
      expect(chip.metadata["detail"]).to include("Undefined Method NothingByThisName")
    end

    it "invokes a bare scope with no data at all" do
      expect(Arcana).to receive(:invoke).with(user, :"chill-mode", {}, anything).and_return([])

      result = run({ name: "Chill Mode" })

      expect(result[:how]).to include("It was invoked")
    end

    it "refuses data its attunement won't match, before anything fires" do
      expect(Arcana).not_to receive(:invoke)

      result = run({ name: "Laundry Button", data: "device_name:Dryer" })

      expect(result[:error]).to include('is attuned to `hass-button:device_name::"Laundry Button"`', "doesn't satisfy it")
    end

    it "reads arguments sent in place of data as the data" do
      expect(Arcana).to receive(:invoke).with(user, :"hass-button", { device_name: "Laundry Button" }, anything).and_return([])

      run({ name: "Laundry Button", args: { device_name: "Laundry Button" } })
    end

    it "does not answer a question with one that changes something" do
      expect(Arcana).not_to receive(:invoke)

      expect(run({ name: "Chill Mode", expect_result: true }).to_s).to include("changes something rather than reporting")
    end
  end

  it "says nothing matched when nothing does" do
    expect(run({ name: "Nothing Here" }).to_s).to include("no spell matches")
  end

  it "takes the exact name over a longer one of the other kind" do
    Spell.create!(
      user: user, name: "Chill Mode Sigil", attunement: "sigil()::String", code: "// noop",
      enabled: true, familiar_enabled: true
    )
    expect(Arcana).to receive(:invoke).with(user, :"chill-mode", {}, anything).and_return([])

    run({ name: "Chill Mode" })
  end
end

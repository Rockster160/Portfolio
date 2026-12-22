require "rails_helper"

# cast_sigil acts AND reports, inside the turn. The sigil runs while
# the model is still deciding what to say, and its return value goes back as the
# tool output, so the reply is written knowing the outcome.
RSpec.describe "cast_sigil talent" do
  let(:user)   { create(:user) }
  let!(:convo) { user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current) }

  # A sensor reader whose whole point is what it returns.
  let!(:sensor_spell) {
    Spell.create!(
      user:             user,
      name:             "HASS Sensor State",
      attunement:       'sigil("Sensor" TAB ["kennel" "laundry_gate" "doggy_door"]("doggy_door"))::String',
      code:             "// noop",
      enabled:          true,
      familiar_enabled: true,
      description:      "Checks a Home Assistant binary sensor, reporting open or closed",
    )
  }

  before { allow(MonitorChannel).to receive(:broadcast_to) }

  # The Arcana casting itself is out of scope here; all this talent cares about is
  # the value coming back off `#result`.
  def stub_cast(result, error: nil)
    casting = instance_double(::Arcana::Casting, result: result, ctx: { error: error })
    allow_any_instance_of(Spell).to receive(:execute).and_return(casting)
  end

  # The path a level-1 answering talent actually takes: resolved and executed
  # inside Turn, with the output handed straight back to the model.
  def run(payload)
    Familiar::Oracle::Turn.resolve_call(
      Familiar::Talents[:cast_sigil],
      { name: "cast_sigil", arguments: payload, call_id: "c1" },
      user: user, conversation: convo,
    ).first
  end

  def chip
    convo.messages.where("metadata->>'kind' = 'familiar_activity'").last
  end

  describe "the answer" do
    # The shape these sigils really return.
    let(:real_output) { "laundry_gate is closed (raw state: off, last changed: 2026-07-30T02:14:14.188937+00:00)" }

    it "hands what the sigil returned back to the model in the same turn" do
      stub_cast(real_output)

      result = run({ name: "HASS Sensor State", sensor: "laundry_gate", expect_result: true })

      expect(result[:status]).to eq(:answered)
      expect(result[:answer]).to include("laundry_gate is closed")
    end

    # The model reads a clock fine and moves one badly, so the conversion
    # happens before it ever sees the line (see Familiar::RawOutput).
    it "localizes a UTC stamp rather than asking the model to convert one" do
      stub_cast(real_output)

      result = travel_to(Time.utc(2026, 7, 31, 18, 0, 0)) {
        run({ name: "HASS Sensor State", sensor: "laundry_gate", expect_result: true })
      }

      expect(result[:answer]).to include("8:14pm on Jul 29")
      expect(result[:answer]).not_to include("02:14:14")
      expect(result[:answer]).not_to include("+00:00")
    end

    it "relays a command's own report, and no answer at all when it returned only blanks" do
      stub_cast("The garage was already closed, so nothing was sent.")
      expect(run({ name: "HASS Sensor State", sensor: "kennel" })[:answer])
        .to eq("The garage was already closed, so nothing was sent.")

      stub_cast("   ")
      expect(run({ name: "HASS Sensor State", sensor: "kennel" })).not_to have_key(:answer)
    end
  end

  describe "the receipt chip" do
    it "files one for a command, carrying both the args and what came back" do
      stub_cast("ok")

      run({ name: "HASS Sensor State", sensor: "kennel" })

      expect(chip.body).to eq("Called **HASS Sensor State**")
      expect(chip.metadata["detail"]).to eq("sensor: kennel\nok")
      expect(chip.metadata["payload"]).to include("sensor" => "kennel")
    end

    # Familiar is about to speak the state itself, so a pill above it saying the
    # same thing is noise.
    it "skips one for a declared lookup" do
      stub_cast("kennel is closed")

      run({ name: "HASS Sensor State", sensor: "kennel", expect_result: true })

      expect(chip).to be_nil
    end

    it "tells the model and the chip that a command answering false didn't go through" do
      stub_cast(false)

      result = run({ name: "HASS Sensor State", sensor: "kennel" })

      expect(result[:how]).to include("did NOT work")
      expect(chip.body).to eq("**HASS Sensor State** didn't go through")
      expect(chip.metadata["ok"]).to be(false)
    end

    it "leaves a lookup's false as its reading" do
      stub_cast(false)

      result = run({ name: "HASS Sensor State", sensor: "kennel", expect_result: true })

      expect(result[:how]).not_to include("did NOT work")
    end

    # A raised error returns nil, which reads exactly like a command with
    # nothing to say unless the caught error is looked at.
    it "reports a cast that crashed as failed, for a command and a lookup alike" do
      stub_cast(nil, error: "[3] [ArgumentError] wrong number of arguments")

      result = run({ name: "HASS Sensor State", sensor: "kennel" })

      expect(result[:fired]).to be(false)
      expect(result[:how]).to include("crashed")
      expect(chip.body).to eq("**HASS Sensor State** didn't go through")
      expect(chip.metadata["ok"]).to be(false)

      lookup = run({ name: "HASS Sensor State", sensor: "kennel", expect_result: true })

      expect(lookup[:fired]).to be(false)
      expect(lookup[:how]).not_to include("normal")
    end

    it "still files one when the sigil returns nothing" do
      stub_cast(nil)

      run({ name: "HASS Sensor State", sensor: "kennel" })

      expect(chip.body).to include("HASS Sensor State")
    end
  end

  # Reading with a writer is the dangerous mis-selection: asked "are the blinds
  # open?", the model reached for the blinds ACTUATOR with action="position",
  # which moves them rather than reporting. Prompt wording alone didn't hold.
  describe "refusing to answer a question with a command sigil" do
    let!(:blinds) {
      Spell.create!(
        user:             user,
        name:             "HASS Blinds",
        attunement:       'sigil("Action" TAB ["open" "close" "stop" "position"]("open"))::String',
        code:             "// noop",
        enabled:          true,
        familiar_enabled: true,
        description:      "Opens, closes, stops, or sets the position of the living room blinds",
      )
    }

    it "fails the call rather than firing an actuator to satisfy a question" do
      allow_any_instance_of(Spell).to receive(:execute).and_raise("should never run")

      result = run({ name: "HASS Blinds", action: "position", expect_result: true })

      expect(result[:status]).to eq("failed")
      expect(chip).to be_nil
    end

    it "still runs it normally as a command" do
      stub_cast("closed")

      run({ name: "HASS Blinds", action: "close" })

      expect(chip.body).to eq("Called **HASS Blinds**")
      expect(chip.metadata["detail"]).to include("action: close")
    end
  end

  describe "argument handling" do
    it "never forwards expect_result to the sigil as a parameter" do
      captured = nil
      allow_any_instance_of(Spell).to receive(:execute) { |_t, input, **_kw|
        captured = input
        instance_double(::Arcana::Casting, result: "closed")
      }

      run({ name: "HASS Sensor State", sensor: "laundry_gate", expect_result: true })

      expect(captured.keys).to contain_exactly("sensor", "params")
      expect(captured["params"]).to eq(["laundry_gate"])
    end

    # A sigil reading `Keyword.Item()` gets its args BY POSITION, so `params`
    # deciding the order decides what the sigil does. It used to be built from
    # the keys the caller happened to hand over, which is not the same thing.
    describe "the positional params array" do
      let!(:blinds) {
        Spell.create!(
          user:             user,
          name:             "HASS Blinds",
          attunement:       'sigil("Action" TAB ["open" "close" "stop" "position"]("open") BR ' \
                         '"Which" TAB ["all" "great_room" "stairs"]("great_room") BR "Position" TAB Numeric)::String',
          code:             "// noop",
          enabled:          true,
          familiar_enabled: true,
          description:      "Opens, closes, stops, or sets the position of the blinds",
        )
      }

      def captured_for(payload)
        captured = nil
        allow_any_instance_of(Spell).to receive(:execute) { |_t, input, **_kw|
          captured = input
          instance_double(::Arcana::Casting, result: "ok")
        }
        run(payload)
        captured
      end

      it "orders by the signature, not by key order, and still names every arg at the top level" do
        input = captured_for({ name: "HASS Blinds", which: "all", action: "close", position: 0 })

        expect(input["params"]).to eq(["close", "all", 0])
        expect(input).to include("action" => "close", "which" => "all", "position" => 0)
      end

      # Ritual steps live in jsonb, and Postgres sorts object keys by length
      # then bytes, so a saved payload comes back in a different key order.
      it "survives the ritual round trip that scrambled it" do
        ritual = Ritual.create!(
          user:  user,
          name:  "lockdown",
          steps: [
            Ritual.step(
              :cast_sigil,
              { name: "HASS Blinds", action: "close", which: "all", position: 0 },
            ),
          ],
        )
        saved = ritual.reload.markers.first[:payload]

        # The scramble is real, not hypothetical - assert it before relying on
        # the fix, so this test fails honestly if Postgres ever stops doing it.
        expect(saved.keys).to eq(%i[name which action position])

        expect(captured_for(saved)["params"]).to eq(["close", "all", 0])
      end

      # An arg left out must not slide every later arg onto the wrong slot.
      it "fills an unsent arg with the signature's default rather than shifting" do
        input = captured_for({ name: "HASS Blinds", which: "stairs" })

        expect(input["params"]).to eq(["open", "stairs", nil])
      end

      it "hands a call with no arguments the signature's defaults" do
        input = captured_for({ name: "HASS Blinds" })

        expect(input["params"]).to eq(["open", "great_room", nil])
      end
    end

    it "sends nothing to a sigil that takes nothing" do
      Spell.create!(
        user:             user,
        name:             "Whisper Stand Down",
        attunement:       "sigil()",
        code:             "// noop",
        enabled:          true,
        familiar_enabled: true,
      )
      captured = nil
      allow_any_instance_of(Spell).to receive(:execute) { |_t, input, **_kw|
        captured = input
        instance_double(::Arcana::Casting, result: "ok")
      }

      run({ name: "Whisper Stand Down" })

      expect(captured).to eq({})
    end

    it "keeps expect_result out of the row's sublabel args" do
      stub_cast("closed")
      talent = Familiar::Talents[:cast_sigil]
      ctx    = Familiar::TalentContext.new(user, conversation: convo)

      confirm = talent[:confirm].call({ name: "HASS Sensor State", sensor: "kennel", expect_result: true }, ctx)

      expect(confirm[:resolved][:sigil_args]).to eq("sensor" => "kennel")
    end
  end

  describe "the schema" do
    before { Rails.root.glob("app/service/familiar/talents/*.rb").each { |f| load f } }

    it "is never offered - cast_spell is how it's reached" do
      expect(Familiar::Talents.function_schemas.pluck(:name)).not_to include(:cast_sigil, :invoke_spell)
    end

    it "offers expect_result as a nullable boolean on the talent that reaches it" do
      schema = Familiar::Talents.function_schemas.find { |s| s[:name] == :cast_spell }

      expect(schema[:parameters][:properties][:expect_result][:type]).to eq([:boolean, :null])
    end
  end
end

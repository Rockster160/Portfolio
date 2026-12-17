RSpec.describe "Familiar hearth enchantments", type: :request do
  let(:user) { create(:user) }
  let(:hearth) {
    user.conversations.create!(mode: :familiar, name: "Pets", metadata: { hearth: true, chore_tags: ["Pets"] })
  }

  let(:pet) {
    user.archetypes.create!(
      name:       "Pet",
      definition: {
        traits:       [
          { name: "quiet_until", type: "date" },
          { name: "quiet_length", type: "duration", default: "30m" },
          { name: "nap_times", type: "schedule", default: "12:00" },
        ],
        enchantments: [
          { name: "sleep", forms: %w[awake napping] },
          { name: "volume", forms: %w[normal quiet] },
        ],
        shifts:       [
          { name: "nap", routes: [{ from: "awake", to: "napping" }] },
          { name: "wake_up", routes: [{ from: "napping", to: "awake" }] },
          { name: "quiet", routes: [{ from: "normal", to: "quiet" }, { from: "quiet", to: "quiet" }] },
          { name: "unquiet", routes: [{ from: "quiet", to: "normal" }] },
        ],
        signs:        [{ name: "asleep", parts: [{ is: "napping" }] }],
        timers:       [
          {
            name:  "quiet_ends",
            while: "quiet",
            send:  "unquiet",
            at:    { from: "quiet_until", fallback: { amount: "quiet_length" } },
          },
        ],
      },
    )
  }

  let(:local) {
    {
      hearth_tags: ["Pets"],
      log_name:    "Pup",
      presses:     [
        {
          button: "Pup Nap Toggle",
          choose: [{ when: "asleep", shift: "wake_up", log: "Up" }, { shift: "nap", log: "Nap" }],
        },
        { button: "Pup Quiet", choose: [{ shift: "quiet", traits: { quiet_until: "+quiet_length" } }] },
      ],
      triggers:    [{ entity: "binary_sensor.pup_door", to: "on", shift: "nap" }],
      effects:     [{ on: "napping", face: "sleeping" }, { timer: "quiet_ends", offline: true, sound: [[200, 440]] }],
    }
  }

  let!(:pup) {
    travel_to(Time.zone.parse("2026-12-09 10:00"))
    Enchantments::Engine.create!(user, pet, "Pup", definition: { local: local })
  }
  let!(:button) {
    spell = create(:spell, user: user, name: "Pup Nap Toggle", code: "x = Universal.input_data()::Hash")
    user.hearth_spell_buttons.create!(spell: spell, label: "Nap", tags: ["Pets"])
  }

  before do
    host! "familiar.example.com"
    sign_in(user)
    allow_any_instance_of(User).to(receive(:familiar_access?).and_return(true))
    allow(::Arcana::Casting).to(receive(:async_call))
  end

  def press(choice:, at:, key: "press-1", button: "Pup Nap Toggle")
    post "/familiar/hearth/#{hearth.id}/enchantments/presses",
      params: {
        instance:           "Pup",
        button:             button,
        choice:             choice,
        client_mutation_id: key,
        client_pressed_at:  { at: at.iso8601, trusted: true },
      },
      as:     :json
  end

  it "keeps the local block on the instance, and refuses one that names what isn't there" do
    expect(pup.reload.definition["local"]["presses"].first["choose"].first).to eq(
      "when" => "asleep", "shift" => "wake_up", "log" => "Up",
    )

    broken = local.deep_dup
    broken[:presses] << { button: "Pup Fed", choose: [{ shift: "eat", traits: { quiet_length: "now" } }] }
    broken[:triggers] << { entity: "Kitchen Door", shift: "nap" }
    broken[:effects] << { face: "happy" }
    pup.definition = { local: broken }
    expect(pup).not_to be_valid
    expect(pup.errors[:definition]).to include(
      "Hearth press `Pup Fed` sends `eat`, which is not a shift",
      "Hearth press `Pup Fed` sets `quiet_length`, which is not a date trait",
      "Hearth trigger `Kitchen Door` isn't an entity id like binary_sensor.doggy_door",
      "Every hearth effect needs one form, sign or timer it answers",
    )
  end

  it "carries a rename in the archetype into the hearth block" do
    renamed = Archetypes::Rename.call(pup.definition, kind: :shift, from: "nap", to: "doze")
    renamed = Archetypes::Rename.call(renamed, kind: :trait, from: "quiet_length", to: "hush_for")
    renamed = Archetypes::Rename.call(renamed, kind: :form, from: "napping", to: "dozing")

    expect(renamed.dig("local", "presses", 0, "choose", 1, "shift")).to eq("doze")
    expect(renamed.dig("local", "triggers", 0, "shift")).to eq("doze")
    expect(renamed.dig("local", "presses", 1, "choose", 0, "traits")).to eq("quiet_until" => "+hush_for")
    expect(renamed.dig("local", "effects", 0, "on")).to eq("dozing")
  end

  it "sends the tablet the instance, its order of work and which spell each button casts" do
    get "/familiar/hearth/#{hearth.id}/enchantments", as: :json

    expect(response).to have_http_status(:ok)
    body = response.parsed_body
    expect(body["timezone"]).to eq("America/Denver")
    expect(body["buttons"]).to eq(button.id.to_s => "Pup Nap Toggle")
    wire = body["instances"].sole
    expect(wire).to include("name" => "Pup", "carried" => true)
    expect(wire.dig("definition", "local", "triggers")).to eq(
      [{ "entity" => "binary_sensor.pup_door", "to" => "on", "shift" => "nap" }],
    )
    expect(wire["order"]).to eq("signs" => ["asleep"], "timers" => ["quiet_ends"])
  end

  it "applies a press as of when it was made, logs it then, and only once" do
    travel_to(Time.zone.parse("2026-12-09 10:30"))
    pressed = Time.zone.parse("2026-12-09 10:20")

    expect { press(choice: 1, at: pressed) }.to change(ActionEvent, :count).by(1)
    expect(response.parsed_body).to eq("status" => "moved")
    expect(pup.reload.data.dig("forms", "sleep")).to include("form" => "napping", "since" => pressed.utc.iso8601(3))
    event = ActionEvent.last
    expect([event.name, event.notes, event.timestamp]).to eq(["Pup", "Nap", pressed])
    expect(::Arcana::Casting).to have_received(:async_call).with(
      user,
      anything,
      { "execute" => false, "hearth_id" => hearth.id },
      hash_including(auth: :cast),
    )

    expect { press(choice: 1, at: pressed) }.not_to change(ActionEvent, :count)
    expect(response.parsed_body).to eq("status" => "duplicate")
  end

  it "sets a date trait from a length, counting from the press" do
    travel_to(Time.zone.parse("2026-12-09 10:30"))
    press(choice: 0, at: Time.zone.parse("2026-12-09 10:25"), button: "Pup Quiet")

    pup.reload
    expect(pup.form_of(:volume)).to eq("quiet")
    expect(Time.zone.parse(pup.data.dig("traits", "quiet_until"))).to eq(Time.zone.parse("2026-12-09 10:55"))
    expect(pup.data.dig("timers", "quiet_ends", "due")).to eq(Time.zone.parse("2026-12-09 10:55").utc.iso8601(3))
  end

  it "leaves a later change standing, and logs nothing for the press it passed over" do
    travel_to(Time.zone.parse("2026-12-09 10:30"))
    Enchantments::Engine.new(pup).shift!(:nap)

    expect { press(choice: 0, at: Time.zone.parse("2026-12-09 10:10")) }.not_to change(ActionEvent, :count)
    expect(response.parsed_body).to eq("status" => "superseded")
    expect(pup.reload.form_of(:sleep)).to eq("napping")
  end

  it "refuses a choice the press doesn't have, and a button it has no press for" do
    press(choice: 7, at: Time.current)
    expect(response).to have_http_status(:unprocessable_entity)
    press(choice: 0, at: Time.current, key: "press-2", button: "Nothing")
    expect(response).to have_http_status(:not_found)
  end

  it "tells the household's screens when a carried instance changes" do
    allow(::MonitorChannel).to(receive(:broadcast_to))
    travel_to(Time.zone.parse("2026-12-09 10:40"))
    Enchantments::Engine.new(pup).shift!(:nap)

    expect(::MonitorChannel).to have_received(:broadcast_to).with(
      user,
      hash_including(id: :enchantments, data: hash_including(instance: hash_including(name: "Pup", carried: true))),
    )
  end
end

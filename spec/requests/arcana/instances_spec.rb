require "rails_helper"

RSpec.describe "Instances", type: :request do
  let(:user) { create(:user) }
  let(:pet) {
    user.archetypes.create!(
      name:       "Pet",
      definition: {
        traits:       [{ name: "nap_length", type: "duration", default: "2h" }],
        enchantments: [{ name: "sleep", forms: ["awake", "napping"] }],
        shifts:       [
          {
            name:   "nap_toggle",
            routes: [{ from: "awake", to: "napping" }, { from: "napping", to: "awake" }],
          },
          { name: "wake_up", routes: [{ from: "napping", to: "awake" }] },
        ],
        timers:       [{ name: "wake", while: "napping", at: { amount: "nap_length" } }],
      },
    )
  }
  let!(:whisper) { Enchantments::Engine.create!(user, pet, "Whisper") }

  before { post login_path, params: { user: { username: user.username, password: "password123" } } }

  def engine
    Enchantments::Engine.new(whisper.reload)
  end

  it "shows each enchantment's form and only the shifts that can happen now" do
    get arcana_instance_path(whisper)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Whisper", "awake", shift_arcana_instance_path(whisper))
    expect(response.body).to include("value=\"nap_toggle\"")
    expect(response.body).not_to include("value=\"wake_up\"")
  end

  it "sends a shift from its button" do
    post shift_arcana_instance_path(whisper), params: { shift: "nap_toggle" }
    expect(response).to redirect_to(arcana_instance_path(whisper))
    expect(engine.current_form(:sleep)).to eq("napping")
  end

  it "moves a running timer later and earlier" do
    travel_to(Time.zone.parse("2026-12-09 13:00"))
    engine.shift!(:nap_toggle)
    due = engine.timer_due(:wake)
    post timer_arcana_instance_path(whisper), params: { name: "wake", do: "later" }
    expect(engine.timer_due(:wake)).to eq(due + 15.minutes)
    post timer_arcana_instance_path(whisper), params: { name: "wake", do: "earlier" }
    expect(engine.timer_due(:wake)).to eq(due)
  end

  it "changes a trait for the instance and puts it back" do
    post trait_arcana_instance_path(whisper), params: { name: "nap_length", value: "90m" }
    expect(engine.trait(:nap_length)).to eq(5_400)
    post reset_arcana_instance_path(whisper), params: { name: "nap_length" }
    expect(engine.trait(:nap_length)).to eq(7_200)
  end

  it "says so when a shift's name isn't one the archetype has" do
    post shift_arcana_instance_path(whisper), params: { shift: "fly" }
    expect(response).to redirect_to(arcana_instance_path(whisper))
    expect(flash[:alert]).to include("fly")
  end

  it "says so when the name is already taken, whatever its case" do
    post arcana_instances_path, params: { archetype_id: pet.id, name: "WHISPER" }
    expect(response).to redirect_to(arcana_archetype_path(pet))
    expect(flash[:alert]).to include("already been taken")
    expect(user.instances.count).to eq(1)
  end

  it "offers Restart only on a timer with a start of its own" do
    pet.update!(
      definition: pet.definition.merge(
        "timers" => pet.definition["timers"] + [
          { "name" => "take_cover", "while" => "napping", "at" => { "from" => "wake", "sign" => "-", "amount" => 300 } },
        ],
      ),
    )
    engine.shift!(:nap_toggle)
    get arcana_instance_path(whisper)
    restarts = Nokogiri::HTML(response.body).css("form").select { |form|
      form.at_css("input[name=do][value=restart]")
    }
    expect(restarts.map { |form| form.at_css("input[name=name]")["value"] }).to eq(["wake"])
  end
end

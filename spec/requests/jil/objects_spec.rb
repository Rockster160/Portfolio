require "rails_helper"

RSpec.describe "Jil objects", type: :request do
  let(:user) { create(:user) }
  let(:pet) {
    user.jil_classes.create!(
      name:       "Pet",
      definition: {
        values:   [{ name: "nap_length", type: "duration", default: "2h" }],
        machines: [{ name: "sleep", states: ["awake", "napping"] }],
        events:   [
          {
            name:   "nap_toggle",
            routes: [{ from: "awake", to: "napping" }, { from: "napping", to: "awake" }],
          },
          { name: "wake_up", routes: [{ from: "napping", to: "awake" }] },
        ],
        timers:   [{ name: "wake", while: "napping", at: { amount: "nap_length" } }],
      },
    )
  }
  let!(:whisper) { StateMachines::Engine.create!(user, pet, "Whisper") }

  before { post login_path, params: { user: { username: user.username, password: "password123" } } }

  def engine
    StateMachines::Engine.new(whisper.reload)
  end

  it "shows each machine's state and only the events that can happen now" do
    get jil_object_path(whisper)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Whisper", "awake", fire_jil_object_path(whisper))
    expect(response.body).to include("value=\"nap_toggle\"")
    expect(response.body).not_to include("value=\"wake_up\"")
  end

  it "sends an event from its button" do
    post fire_jil_object_path(whisper), params: { event: "nap_toggle" }
    expect(response).to redirect_to(jil_object_path(whisper))
    expect(engine.state(:sleep)).to eq("napping")
  end

  it "moves a running timer later and earlier" do
    travel_to(Time.zone.parse("2026-12-09 13:00"))
    engine.fire!(:nap_toggle)
    due = engine.timer_due(:wake)
    post timer_jil_object_path(whisper), params: { name: "wake", do: "later" }
    expect(engine.timer_due(:wake)).to eq(due + 15.minutes)
    post timer_jil_object_path(whisper), params: { name: "wake", do: "earlier" }
    expect(engine.timer_due(:wake)).to eq(due)
  end

  it "changes a value for the instance and puts it back" do
    post value_jil_object_path(whisper), params: { name: "nap_length", value: "90m" }
    expect(engine.value(:nap_length)).to eq(5_400)
    post reset_jil_object_path(whisper), params: { name: "nap_length" }
    expect(engine.value(:nap_length)).to eq(7_200)
  end

  it "says so when an event's name isn't one the class has" do
    post fire_jil_object_path(whisper), params: { event: "fly" }
    expect(response).to redirect_to(jil_object_path(whisper))
    expect(flash[:alert]).to include("fly")
  end

  it "says so when the name is already taken, whatever its case" do
    post jil_objects_path, params: { class_id: pet.id, name: "WHISPER" }
    expect(response).to redirect_to(jil_class_path(pet))
    expect(flash[:alert]).to include("already been taken")
    expect(user.jil_objects.count).to eq(1)
  end

  it "offers Restart only on a timer with a start of its own" do
    pet.update!(
      definition: pet.definition.merge(
        "timers" => pet.definition["timers"] + [
          { "name" => "take_cover", "while" => "napping", "at" => { "from" => "wake", "sign" => "-", "amount" => 300 } },
        ],
      ),
    )
    engine.fire!(:nap_toggle)
    get jil_object_path(whisper)
    restarts = Nokogiri::HTML(response.body).css("form").select { |form|
      form.at_css("input[name=do][value=restart]")
    }
    expect(restarts.map { |form| form.at_css("input[name=name]")["value"] }).to eq(["wake"])
  end
end

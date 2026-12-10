require "rails_helper"

# The class and machine pages drawn for a full class: several machines, a
# schedule and a date value, timers measured from each other, before another,
# from a schedule with a gap and from a date with a fallback.
RSpec.describe "Jil class pages for a full class", type: :request do
  let(:user) { create(:user) }
  let(:pet) {
    user.jil_classes.create!(
      name:       "Pet",
      definition: {
        values:   [
          { name: "nap_length", type: "duration", default: "2h" },
          { name: "meal_times", type: "schedule", default: "09:00 19:00" },
          { name: "fed_gap", type: "duration", default: "3h" },
          { name: "quiet_until", type: "date" },
          { name: "quiet_length", type: "duration", default: "30m" },
        ],
        machines: [
          { name: "sleep", states: ["awake", "napping", "overnight"] },
          { name: "place", states: ["home", "gone"] },
          { name: "food", states: ["fed", "hungry"] },
          { name: "volume", states: ["normal", "quiet"] },
        ],
        events:   [
          {
            name:     "nap_toggle",
            cooldown: "15s",
            routes:   [
              { from: "awake", to: "napping" },
              { from: "napping", to: "awake" },
              { from: "overnight", to: "awake" },
            ],
          },
          {
            name:   "wake_up",
            routes: [{ from: "napping", to: "awake" }, { from: "overnight", to: "awake" }],
          },
          {
            name:   "leave",
            routes: [{ from: "home", to: "gone" }, { from: "napping", to: "awake" }],
          },
          { name: "come_home", routes: [{ from: "gone", to: "home" }] },
          { name: "get_hungry", routes: [{ from: "fed", to: "hungry" }] },
          { name: "fed", routes: [{ from: "hungry", to: "fed" }, { from: "fed", to: "fed" }] },
          {
            name:   "quiet",
            routes: [{ from: "normal", to: "quiet" }, { from: "quiet", to: "quiet" }],
          },
          { name: "unquiet", routes: [{ from: "quiet", to: "normal" }] },
        ],
        checks:   [
          { name: "around", parts: [{ is: "awake" }, { is: "home" }] },
          { name: "settled", parts: [{ check: "around", held: "2m" }, { is: "normal" }] },
          { name: "wants_food", parts: [{ is: "hungry" }, { check: "around" }] },
        ],
        timers:   [
          { name: "wake", while: "napping", at: { from: "entered", amount: "nap_length" } },
          { name: "take_cover", while: "napping", at: { from: "wake", sign: "-", amount: "5m" } },
          {
            name:      "wake_ring",
            while:     "napping",
            at:        { from: "wake" },
            every:     "5m",
            only_when: "normal",
          },
          {
            name:  "get_hungry_at",
            while: "fed",
            send:  "get_hungry",
            at:    { from: "meal_times", gap: "fed_gap" },
          },
          {
            name:      "hungry_alarm",
            while:     "wants_food",
            at:        { amount: "45m" },
            every:     "45m",
            only_when: "normal",
          },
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

  before do
    post login_path, params: { user: { username: user.username, password: "password123" } }
    StateMachines::Engine.create!(user, pet, "Whisper", states: { sleep: "napping", food: "fed" })
  end

  it "draws the class page with a check-armed timer open" do
    get jil_class_path(pet, timer: "hungry_alarm")
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Events across machines", "leave")
    expect(response.body).to include("wants_food", "hungry_alarm")
  end

  it "draws every machine, with the gap and fallback timers open" do
    ["sleep", "place", "food", "volume"].each { |machine|
      get machine_jil_class_path(pet, machine: machine)
      expect(response).to have_http_status(:ok)
    }
    get machine_jil_class_path(pet, machine: "food", state: "fed", timer: "get_hungry_at")
    expect(response.body).to include("Gap", "Every time on the list")
    get machine_jil_class_path(pet, machine: "volume", state: "quiet", timer: "quiet_ends")
    expect(response.body).to include("Otherwise")
    expect(response.body).not_to include("Every time on the list")
  end
end

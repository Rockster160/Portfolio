require "rails_helper"

# The archetype and enchantment pages drawn for a full archetype: several
# enchantments, a schedule and a date trait, timers measured from each other,
# before another, from a schedule with a gap and from a date with a fallback.
RSpec.describe "Archetype pages for a full archetype", type: :request do
  let(:user) { create(:user) }
  let(:pet) {
    user.archetypes.create!(
      name:       "Pet",
      definition: {
        traits:       [
          { name: "nap_length", type: "duration", default: "2h" },
          { name: "meal_times", type: "schedule", default: "09:00 19:00" },
          { name: "fed_gap", type: "duration", default: "3h" },
          { name: "quiet_until", type: "date" },
          { name: "quiet_length", type: "duration", default: "30m" },
        ],
        enchantments: [
          { name: "sleep", forms: ["awake", "napping", "overnight"] },
          { name: "place", forms: ["home", "gone"] },
          { name: "food", forms: ["fed", "hungry"] },
          { name: "volume", forms: ["normal", "quiet"] },
        ],
        shifts:       [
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
        signs:        [
          { name: "around", parts: [{ is: "awake" }, { is: "home" }] },
          { name: "settled", parts: [{ sign: "around", held: "2m" }, { is: "normal" }] },
          { name: "wants_food", parts: [{ is: "hungry" }, { sign: "around" }] },
        ],
        timers:       [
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
    Enchantments::Engine.create!(user, pet, "Whisper", forms: { sleep: "napping", food: "fed" })
  end

  it "draws the archetype page with a sign-armed timer open" do
    get arcana_archetype_path(pet, timer: "hungry_alarm")
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Shifts across enchantments", "leave")
    expect(response.body).to include("wants_food", "hungry_alarm")
  end

  it "draws every enchantment, with the gap and fallback timers open" do
    ["sleep", "place", "food", "volume"].each { |name|
      get enchantment_arcana_archetype_path(pet, enchantment: name)
      expect(response).to have_http_status(:ok)
    }
    get enchantment_arcana_archetype_path(pet, enchantment: "food", form: "fed", timer: "get_hungry_at")
    expect(response.body).to include("Gap", "Every time on the list")
    get enchantment_arcana_archetype_path(pet, enchantment: "volume", form: "quiet", timer: "quiet_ends")
    expect(response.body).to include("Otherwise")
    expect(response.body).not_to include("Every time on the list")
  end

  it "shows a switched-off timer and shift as off, with their boxes unticked" do
    definition = pet.definition.deep_dup
    definition["timers"].find { |timer| timer["name"] == "wake" }["disabled"] = true
    definition["shifts"].find { |shift| shift["name"] == "nap_toggle" }["disabled"] = true
    pet.update!(definition: definition)
    wake = pet.definition["timers"].index { |timer| timer["name"] == "wake" }
    toggle = pet.definition["shifts"].index { |shift| shift["name"] == "nap_toggle" }

    get enchantment_arcana_archetype_path(pet, enchantment: "sleep", form: "napping")
    page = Nokogiri::HTML(response.body)
    wake_row = page.css("a.ench-row").find { |row| row.at_css("strong").text == "wake" }
    expect(wake_row.text).to include("off")
    expect(page.at_css("[data-ench-field='shifts.#{toggle}.disabled']")["checked"]).to be_nil

    get enchantment_arcana_archetype_path(pet, enchantment: "sleep", form: "napping", timer: "wake")
    box = Nokogiri::HTML(response.body).at_css("[data-ench-field='timers.#{wake}.disabled']")
    expect(box["checked"]).to be_nil
    expect(box).to have_attribute("data-ench-invert")
  end
end

require "rails_helper"

# The Familiar's per-person switches, each stored in familiar_prefs beside the
# others, and the chat page that paints from them before any JS runs.
RSpec.describe "Familiar settings", type: :request do
  let(:user) { User.me }

  # The page lives on the familiar subdomain, and the session cookie belongs to
  # the host it was issued on, so the host switch comes before the sign-in. The
  # constraint only reads a familiar host off one with a real TLD.
  # Familiar answers only on its own subdomain.
  def sign_in(account=user)
    host! "familiar.example.com"
    super(account)
  end

  # User.me is memoized process-wide, so the one instance is shared across
  # examples and a transaction rollback reverts the row but not the object's
  # loaded familiar_prefs. Each example starts from a clean slate.
  before do
    sign_in
    user.update!(familiar_prefs: {})
  end

  # Affirmation is a model turn, so it can't be a ritual; turning it off is a
  # preference. Absent means on, which is what it was for everybody before the
  # switch existed.
  describe "affirmation" do
    it "is on by default and round-trips without touching other preferences", :aggregate_failures do
      user.update!(familiar_prefs: { "font_scale" => 130 })
      expect(user.familiar_affirmation?).to be(true)

      user.update!(familiar_affirmation: false)
      expect(user.reload.familiar_affirmation?).to be(false)
      expect(user.familiar_font_scale).to eq(130)

      user.update!(familiar_affirmation: true)
      expect(user.reload.familiar_affirmation?).to be(true)
    end

    # The toggle paints from what comes back rather than from what was tapped,
    # so the answer has to be the stored value and not the request.
    it "stores off and on from the endpoint and answers with the stored value", :aggregate_failures do
      post familiar_affirmation_action_path, params: { on: false }, as: :json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["on"]).to be(false)
      expect(user.reload.familiar_affirmation?).to be(false)

      post familiar_affirmation_action_path, params: { on: true }, as: :json

      expect(response.parsed_body["on"]).to be(true)
      expect(user.reload.familiar_affirmation?).to be(true)
    end
  end

  # The pet carries a stated size and the hero band follows it. Set from a
  # stepper, with nowhere to put an error, so it is clamped rather than
  # rejected, the same as the text size.
  describe "pet size" do
    it "defaults, round-trips and clamps the size without touching other preferences", :aggregate_failures do
      user.update!(familiar_prefs: { "font_scale" => 130 })
      expect(user.familiar_pet_scale).to eq(100)

      user.update!(familiar_pet_scale: 140)
      expect(user.reload.familiar_pet_scale).to eq(140)
      expect(user.familiar_font_scale).to eq(130)

      user.update!(familiar_pet_scale: 5_000)
      expect(user.reload.familiar_pet_scale).to eq(User::PET_SCALE_RANGE.max)

      user.update!(familiar_pet_scale: 1)
      expect(user.reload.familiar_pet_scale).to eq(User::PET_SCALE_RANGE.min)
    end

    it "stores a size from the endpoint and answers with the clamped value it stored", :aggregate_failures do
      post familiar_pet_scale_path, params: { scale: 80 }, as: :json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["scale"]).to eq(80)
      expect(user.reload.familiar_prefs["devices"].values).to eq([{ "pet_scale" => 80 }])
      # Only this browser's: the account's size, which others follow, is untouched.
      expect(user.familiar_pet_scale).to eq(100)

      post familiar_pet_scale_path, params: { scale: 9_000 }, as: :json

      expect(response.parsed_body["scale"]).to eq(User::PET_SCALE_RANGE.max)
    end
  end

  # A wall surface (a chore hearth, the kiosk) can turn its timer alerts off, and
  # off means the chips never appear there — no ring, no face takeover — without
  # quieting the chat, which is the home of the timers. Each hearth holds its own
  # switch, and the kiosk the person's; one being off says nothing about another.
  describe "timer alerts" do
    let!(:hearth) {
      user.conversations.create!(
        mode: :familiar, name: "Home", last_message_at: Time.current, metadata: { "hearth" => true },
      )
    }
    let!(:other) {
      user.conversations.create!(
        mode: :familiar, name: "Desk", last_message_at: Time.current, metadata: { "hearth" => true },
      )
    }

    it "is on for an untouched kiosk, round-trips, and ignores any other surface", :aggregate_failures do
      user.update!(familiar_prefs: { "font_scale" => 130 })
      expect(user.familiar_timer_alerts?(:kiosk)).to be(true)

      user.set_familiar_timer_alerts(:kiosk, false)
      user.save!
      expect(user.reload.familiar_timer_alerts?(:kiosk)).to be(false)
      expect(user.familiar_font_scale).to eq(130)

      user.set_familiar_timer_alerts(:kiosk, true)
      user.set_familiar_timer_alerts(:chat, false)
      user.set_familiar_timer_alerts(:hearth, false)
      user.save!
      expect(user.reload.familiar_timer_alerts?(:kiosk)).to be(true)
      expect(user.familiar_prefs["timer_alerts"].keys).to eq(["kiosk"])
    end

    it "stores one hearth off, leaving the other hearths and the kiosk on, and back on", :aggregate_failures do
      post familiar_timer_alerts_path, params: { surface: "hearth", conversation_id: hearth.id, on: false }, as: :json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["on"]).to be(false)
      expect(hearth.reload.timer_alerts?).to be(false)
      expect(other.reload.timer_alerts?).to be(true)
      expect(user.reload.familiar_timer_alerts?(:kiosk)).to be(true)

      # The hearth's own page says so on its first paint.
      get familiar_hearth_thread_path(hearth)
      expect(response.body).to include('data-timer-alerts="false"')

      post familiar_timer_alerts_path, params: { surface: "hearth", conversation_id: hearth.id, on: true }, as: :json

      expect(response.parsed_body["on"]).to be(true)
      expect(hearth.reload.timer_alerts?).to be(true)
    end

    it "stores the kiosk off and says so" do
      post familiar_timer_alerts_path, params: { surface: "kiosk", on: false }, as: :json

      expect(response.parsed_body["surface"]).to eq("kiosk")
      expect(response.parsed_body["on"]).to be(false)
      expect(user.reload.familiar_timer_alerts?(:kiosk)).to be(false)
      expect(hearth.reload.timer_alerts?).to be(true)
    end

    it "refuses a hearth this person can't open, and an unknown surface", :aggregate_failures do
      theirs = create(:user).conversations.create!(
        mode: :familiar, name: "Theirs", last_message_at: Time.current, metadata: { "hearth" => true },
      )

      post familiar_timer_alerts_path, params: { surface: "hearth", conversation_id: theirs.id, on: false }, as: :json

      expect(response).to have_http_status(:not_found)
      expect(theirs.reload.timer_alerts?).to be(true)

      post familiar_timer_alerts_path, params: { surface: "chat", on: false }, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
    end
  end

  # One render of the chat page carries every setting above in its markup, so
  # the first paint is already right.
  describe "the chat page" do
    it "paints the settings before any JS runs", :aggregate_failures do
      user.update!(familiar_pet_scale: 70)
      user.conversations.create!(mode: :familiar, last_message_at: Time.current).update!(familiar_theme: :glimmer)

      get "/"

      body = response.body
      expect(body).to include('data-familiar-action="affirmation"')
      expect(body).not_to match(/data-familiar-affirmation-row\s*\n?\s*hidden/)
      expect(body).to include("--familiar-pet-scale: 0.7", 'data-pet-scale="70"')
      # The chat is the timers' home: it always shows them and never offers a
      # switch to take them away.
      expect(body).not_to include("data-familiar-timer-alerts")
      expect(body).to include('data-timer-alerts="true"')
      # Hot links are set up before any phone signs in to the app, so the
      # drawer's way to App Settings doesn't wait for one.
      drawer = Nokogiri::HTML(body).css(".familiar-drawer-link")
      link = drawer.find { |row| row.text.include?("App Settings") }
      expect([user.app_devices.count, link&.[]("href")]).to eq([0, app_settings_url(subdomain: false)])
      # The manifest link is what an install actually follows.
      get body[/<link rel="manifest" href="([^"]+)"/, 1]
      expect(JSON.parse(response.body)["name"]).to eq("Glimmer")

      user.update!(familiar_affirmation: false)
      get "/"

      expect(response.body).to match(/data-familiar-affirmation-row\s*\n?\s*hidden/)
    end
  end
end

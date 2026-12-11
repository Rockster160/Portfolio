require "rails_helper"

# A wall surface (a chore hearth, the kiosk) can turn its timer alerts off, and
# off means the chips never appear there — no ring, no face takeover — without
# quieting the chat, which is the home of the timers. Each hearth holds its own
# switch, and the kiosk the person's; one being off says nothing about another.
RSpec.describe "Familiar timer alerts setting", type: :request do
  let(:user) { User.me }

  def sign_in
    user.update!(password: "password123", password_confirmation: "password123")
    post login_path, params: { user: { username: user.username, password: "password123" } }
  end

  # User.me is memoized process-wide, so the one instance is shared across
  # examples and a transaction rollback reverts the row but not the object's
  # loaded familiar_prefs. Start each example from a clean slate so the per-surface
  # independence is read from what the example sets, not what leaked into it.
  before do
    sign_in
    user.update!(familiar_prefs: {})
  end

  describe User do
    it "is on for an untouched kiosk and round-trips without touching other preferences", :aggregate_failures do
      user.update!(familiar_prefs: { "font_scale" => 130 })
      expect(user.familiar_timer_alerts?(:kiosk)).to be(true)

      user.set_familiar_timer_alerts(:kiosk, false)
      user.save!
      expect(user.reload.familiar_timer_alerts?(:kiosk)).to be(false)
      expect(user.familiar_font_scale).to eq(130)

      user.set_familiar_timer_alerts(:kiosk, true)
      user.save!
      expect(user.reload.familiar_timer_alerts?(:kiosk)).to be(true)
    end

    it "ignores a surface that is not the kiosk" do
      user.set_familiar_timer_alerts(:chat, false)
      user.set_familiar_timer_alerts(:hearth, false)
      user.save!

      expect(user.reload.familiar_prefs.to_h["timer_alerts"]).to be_blank
    end
  end

  describe "the endpoint" do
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

    it "stores one hearth off, leaving the other hearths and the kiosk on, and back on", :aggregate_failures do
      post familiar_timer_alerts_path, params: { surface: "hearth", conversation_id: hearth.id, on: false }, as: :json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["on"]).to be(false)
      expect(hearth.reload.timer_alerts?).to be(false)
      expect(other.reload.timer_alerts?).to be(true)
      expect(user.reload.familiar_timer_alerts?(:kiosk)).to be(true)

      post familiar_timer_alerts_path, params: { surface: "hearth", conversation_id: hearth.id, on: true }, as: :json

      expect(response.parsed_body["on"]).to be(true)
      expect(hearth.reload.timer_alerts?).to be(true)
    end

    it "refuses a hearth this person can't open" do
      theirs = create(:user).conversations.create!(
        mode: :familiar, name: "Theirs", last_message_at: Time.current, metadata: { "hearth" => true },
      )

      post familiar_timer_alerts_path, params: { surface: "hearth", conversation_id: theirs.id, on: false }, as: :json

      expect(response).to have_http_status(:not_found)
      expect(theirs.reload.timer_alerts?).to be(true)
    end

    it "stores the kiosk off and says so" do
      post familiar_timer_alerts_path, params: { surface: "kiosk", on: false }, as: :json

      expect(response.parsed_body["surface"]).to eq("kiosk")
      expect(response.parsed_body["on"]).to be(false)
      expect(user.reload.familiar_timer_alerts?(:kiosk)).to be(false)
      expect(hearth.reload.timer_alerts?).to be(true)
    end

    it "refuses an unknown surface" do
      post familiar_timer_alerts_path, params: { surface: "chat", on: false }, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
    end
  end

  describe "the surfaces" do
    # A hearth's own page carries its settings; /hearth is the index of them.
    let!(:hearth) {
      user.conversations.create!(
        mode: :familiar, name: "Home", last_message_at: Time.current, metadata: { "hearth" => true },
      )
    }

    before {
      host! "familiar.example.com"
      sign_in
    }

    it "offers the toggle on the hearth, pointed at the hearth's own switch" do
      get familiar_hearth_thread_path(hearth)

      expect(response.body).to include("data-familiar-timer-alerts")
      expect(response.body).to include('data-surface="hearth"')
    end

    it "reports the hearth off on its own page when it is off" do
      hearth.update!(metadata: hearth.metadata.merge("timer_alerts" => false))

      get familiar_hearth_thread_path(hearth)

      expect(response.body).to include('data-timer-alerts="false"')
    end

    # The chat is the timers' home — it always shows them and never offers a
    # switch to take them away.
    it "does not offer the toggle in the chat" do
      get familiar_root_path

      expect(response.body).not_to include("data-familiar-timer-alerts")
      expect(response.body).to include('data-timer-alerts="true"')
    end
  end
end

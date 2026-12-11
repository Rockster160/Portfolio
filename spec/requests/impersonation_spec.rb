require "rails_helper"

# An admin viewing the site as somebody else ("become"). The browser is still
# the admin's, so it never signs up for the other person's notifications, and
# every page carries the way back.
RSpec.describe "Viewing as someone else", type: :request do
  let(:admin) { create(:user, role: :admin, username: "boss") }
  let(:other) { create(:user, username: "viewed") }
  let(:endpoint) { "https://fcm.googleapis.com/fcm/send/THIS-BROWSER" }

  before do
    https!
    post login_path, params: { user: { username: admin.username, password: "password123" } }
  end

  def subscribe(channel: "familiar")
    post "/push_notification_subscribe",
      params:  { endpoint: endpoint, channel: channel, keys: { auth: "a", p256dh: "p" } }.to_json,
      headers: { "Content-Type" => "application/json", "IncantationPushVersion" => "2" }
  end

  it "shows a bar naming who, with a way back to the page it was on", :aggregate_failures do
    get become_user_path(other)
    get account_path

    expect(response.body).to include("impersonation-bar", "Viewing as <strong>viewed</strong>")

    get unbecome_path(return_to: account_path)

    expect(response).to redirect_to(account_path)
    follow_redirect!
    expect(response.body).not_to include("impersonation-bar")
  end

  it "doesn't sign the browser up for their notifications" do
    get become_user_path(other)
    subscribe

    expect(UserPushSubscription.where(user: other)).to be_empty
  end

  it "keeps the admin's own notifications on this browser through it", :aggregate_failures do
    subscribe
    get become_user_path(other)
    get unbecome_path

    expect(admin.all_push_subs_for_channel(:familiar).pluck(:endpoint)).to eq([endpoint])

    # Back as themselves, the browser's sign-ups are still theirs to clear.
    get logout_path
    expect(admin.all_push_subs_for_channel(:familiar)).to be_empty
  end

  it "lets the admin switch to someone else without exiting first" do
    third = create(:user, username: "third")
    get become_user_path(other)
    get become_user_path(third)
    get account_path

    expect(response.body).to include("Viewing as <strong>third</strong>")
  end

  it "turns away somebody who isn't an admin" do
    get logout_path
    post login_path, params: { user: { username: other.username, password: "password123" } }
    get become_user_path(admin)

    expect(response).to have_http_status(:forbidden)
  end

  describe "signing out" do
    it "stops the notifications this browser signed up for", :aggregate_failures do
      subscribe
      subscribe(channel: "whisper")
      get logout_path

      expect(admin.push_subs.where.not(registered_at: nil)).to be_empty
      expect(admin.push_subs.pluck(:retired_at)).to all(be_present)
    end

    it "leaves the person's other browsers alone" do
      phone = admin.push_subs.create!(channel: :familiar, endpoint: "https://web.push.apple.com/PHONE", auth: "a", p256dh: "p", registered_at: 1.day.ago)
      subscribe
      get logout_path

      expect(admin.all_push_subs_for_channel(:familiar)).to eq([phone])
    end

    it "brings them back when the page registers again after signing in" do
      subscribe
      get logout_path
      post login_path, params: { user: { username: admin.username, password: "password123" } }
      subscribe

      expect(admin.all_push_subs_for_channel(:familiar).sole.retired_at).to be_nil
    end
  end
end

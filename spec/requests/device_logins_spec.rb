require "rails_helper"

RSpec.describe "Device logins", type: :request do
  let(:user) { create(:user) }

  # /account signs anonymous visitors up as guests, so it can't tell us whether
  # a session took. /api_keys is behind `authorize_user`, and reloading the QR
  # page names the user the session actually belongs to.
  def signed_in?
    get api_keys_path
    response.status == 200
  end

  def session_user
    get device_login_path
    DeviceLoginToken.order(:id).last&.user
  end

  describe "GET /account/device_login" do
    # The table holds only digests, so the plain link and code the page shows
    # are fixed here to be looked for.
    let(:plain_token) { "plain-link-token-for-this-spec" }

    before do
      allow(SecureRandom).to receive(:urlsafe_base64).and_call_original
      allow(SecureRandom).to receive(:urlsafe_base64).with(24).and_return(plain_token)
      allow(SecureRandom).to receive(:random_number).and_call_original
      allow(SecureRandom).to receive(:random_number).with(1_000_000).and_return(483_912)
    end

    it "requires a signed in user" do
      get device_login_path

      expect(response).to redirect_to(login_path)
      expect(DeviceLoginToken.count).to eq(0)
    end

    it "issues a token and renders the QR and the code" do
      sign_in(user)
      get device_login_path

      expect(DeviceLoginToken.find_by(user: user)).to be_present
      expect(response.body).to include("483 912")
      expect(response.body).to include("<svg")
      # An XML prologue ahead of the <svg> is not valid inline in HTML.
      expect(response.body).not_to include("<?xml")
      # The QR carries the bearer token; nothing else on the page should.
      expect(response.body).not_to include(plain_token)
    end

    # A wall tablet is set up from the Mac's terminal (bin/tablet setup), which
    # can't scan, so a link made for one is shown as text to paste.
    it "shows the link to copy when it's for a tablet, carrying where to go" do
      sign_in(user)
      get device_login_path(to: "/hearth/61")

      expect(response.body).to include(device_login_claim_url(plain_token, to: "/hearth/61"))
    end

    it "carries no destination on another site" do
      sign_in(user)
      get device_login_path(to: "https://evil.example/phish")

      expect(response.body).not_to include(plain_token)
    end

    it "replaces the previous token on reload" do
      allow(SecureRandom).to receive(:urlsafe_base64).with(24).and_call_original
      sign_in(user)
      get device_login_path
      first = DeviceLoginToken.find_by(user: user)
      get device_login_path

      expect(DeviceLoginToken.where(user: user).count).to eq(1)
      expect(DeviceLoginToken.find_by(user: user).token).not_to eq(first.token)
    end
  end

  describe "GET /account/device_login/:id/status" do
    def status_of(token)
      get device_login_status_path(token)
      response.parsed_body["status"]
    end

    it "reports live, then used once the code signs another device in" do
      sign_in(user)
      get device_login_path
      token = DeviceLoginToken.find_by(user: user)

      expect(status_of(token)).to eq("live")

      token.consume!

      expect(status_of(token)).to eq("used")
    end

    it "reports expired" do
      sign_in(user)
      get device_login_path
      token = DeviceLoginToken.find_by(user: user)
      token.update!(expires_at: 1.second.ago)

      expect(status_of(token)).to eq("expired")
    end

    it "reports replaced once a newer code has been issued" do
      sign_in(user)
      get device_login_path
      token = DeviceLoginToken.find_by(user: user)
      get device_login_path

      expect(status_of(token)).to eq("replaced")
    end

    it "does not reveal another user's token" do
      other = DeviceLoginToken.issue!(create(:user))
      sign_in(user)

      expect(status_of(other)).to eq("replaced")
    end

    it "requires a signed in user" do
      token = DeviceLoginToken.issue!(user)

      get device_login_status_path(token)

      expect(response).to redirect_to(login_path)
    end
  end

  describe "GET /scan/:token" do
    it "signs the visitor in and burns the token" do
      token = DeviceLoginToken.issue!(user)

      get device_login_claim_path(token.plain_token)

      expect(response).to redirect_to(root_path)
      expect(token.reload).to be_used
      expect(session_user).to eq(user)
    end

    it "opens the page the link was made for" do
      token = DeviceLoginToken.issue!(user)

      get device_login_claim_path(token.plain_token, to: "/hearth/61")

      expect(response).to redirect_to("/hearth/61")
      expect(session_user).to eq(user)
    end

    it "goes home rather than to another site" do
      token = DeviceLoginToken.issue!(user)

      get device_login_claim_path(token.plain_token, to: "//evil.example/phish")

      expect(response).to redirect_to(root_path)
    end

    it "rejects a reused token and leaves the visitor signed out" do
      token = DeviceLoginToken.issue!(user)
      get device_login_claim_path(token.plain_token)
      reset!

      get device_login_claim_path(token.plain_token)

      expect(response).to redirect_to(login_path)
      expect(signed_in?).to be(false)
    end

    it "rejects an expired token" do
      token = DeviceLoginToken.issue!(user)
      token.update!(expires_at: 1.second.ago)

      get device_login_claim_path(token.plain_token)

      expect(response).to redirect_to(login_path)
    end
  end

  describe "POST /login with a device login code" do
    it "accepts the code in place of the password" do
      token = DeviceLoginToken.issue!(user)

      post login_path, params: { user: { username: user.username, password: token.plain_code } }

      expect(response).to have_http_status(:redirect)
      expect(token.reload).to be_used
      expect(session_user).to eq(user)
    end

    it "accepts the code with a space typed in the middle" do
      token = DeviceLoginToken.issue!(user)
      spaced = "#{token.plain_code[0, 3]} #{token.plain_code[3, 3]}"

      post login_path, params: { user: { username: user.username, password: spaced } }

      expect(token.reload).to be_used
      expect(session_user).to eq(user)
    end

    it "does not accept the code twice" do
      token = DeviceLoginToken.issue!(user)
      post login_path, params: { user: { username: user.username, password: token.plain_code } }
      reset!

      post login_path, params: { user: { username: user.username, password: token.plain_code } }

      expect(signed_in?).to be(false)
    end

    it "still accepts the real password" do
      DeviceLoginToken.issue!(user)

      sign_in(user)

      expect(signed_in?).to be(true)
    end
  end
end

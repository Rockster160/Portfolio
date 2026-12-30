require "rails_helper"

# The apps show kept copies of their pages, so nobody would see a web view that lost its session.
RSpec.describe "An app staying signed in", type: :request do
  let(:user) { create(:user, username: "lilo", password: "password123", password_confirmation: "password123") }
  let(:in_app) { { "User-Agent" => "Mozilla/5.0 (iPhone) AppleWebKit/605.1.15 AgendaiOS" } }
  let(:device) { AppDevice.last }

  before do
    https!
    post app_login_path, params: { user: { username: user.username, password: "password123" } }, headers: in_app
    lose_session
  end

  def device_cookie
    Array(response.headers["Set-Cookie"]).join("\n")[/app_device_id=([^;\s]+)/, 1]
  end

  # Everything the web view held but the app's own cookie.
  def lose_session(keeping: device_cookie)
    reset!
    https!
    # The jar takes the value as it arrived; assigning one would escape it again.
    integration_session.send(:_mock_session).cookie_jar.merge("app_device_id=#{keeping}; path=/", URI("https://#{host}/")) if keeping
  end

  def status_of(path)
    get path, headers: in_app.merge("Accept" => "text/html", "Sec-Fetch-Dest" => "empty")
    response.status
  end

  it "is still signed in as its device once the web session is gone", :aggregate_failures do
    expect(status_of(agenda_account_path)).to eq(200)
    expect(response.body).to include(%(panel-static">lilo<))
  end

  it "isn't once the device is signed out" do
    device.revoke!

    expect(status_of("/agenda")).to eq(401)
  end

  it "isn't after signing out, or once the app is back on its login page", :aggregate_failures do
    delete logout_path, headers: in_app
    expect(status_of("/agenda")).to eq(401)

    post app_login_path, params: { user: { username: user.username, password: "password123" } }, headers: in_app
    get app_login_path, headers: in_app
    expect(status_of("/agenda")).to eq(401)
  end

  it "never takes a device's bare id" do
    lose_session(keeping: device.id.to_s)

    expect(status_of("/agenda")).to eq(401)
  end

  it "gets through a ban on its address, which isn't the signed-out answer", :aggregate_failures do
    BannedIp.create!(ip: "127.0.0.1", whitelisted: false)
    expect(status_of("/agenda")).to eq(200)

    lose_session(keeping: nil)
    expect(status_of("/agenda")).to eq(403)
  end

  describe "a page that found itself signed out" do
    before { lose_session(keeping: nil) }

    def signed_in_says
      get signed_in_path, headers: { "Accept" => "application/json" }
      response.parsed_body["signed_in"]
    end

    it "is told whether anyone is signed in, which a guest isn't", :aggregate_failures do
      expect(signed_in_says).to be(false)

      get chores_path, headers: { "Accept" => "text/html" }
      expect(User.last).to be_guest
      expect(signed_in_says).to be(false)

      sign_in(user)
      expect(signed_in_says).to be(true)
      expect(response.headers["Cache-Control"]).to include("no-store")
    end

    # Every layout has to say who a page was drawn for, and load the check, or its pages can't notice.
    it "can tell from any layout", :aggregate_failures do
      sign_in(user)
      ["/chores", "/inventory", new_arcana_spell_path].each { |path|
        get path, headers: { "Accept" => "text/html" }
        expect(response.body).to include(%(name="signed-in-user" content="#{user.id}")), path
        expect(response.body).to match(%r{<script src="/assets/(application|session)}), path
      }
    end

    it "comes back to where it was after signing in" do
      get login_path(return_to: "/agenda/month")
      sign_in(user)

      expect(response).to redirect_to("/agenda/month")
    end

    it "never goes to another site" do
      get login_path(return_to: "//elsewhere.example")
      sign_in(user)

      expect(response).to redirect_to(lists_path)
    end
  end
end

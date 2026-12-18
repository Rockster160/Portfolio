require "rails_helper"

# Pages anyone can load, signed in or not, none of which may mint a guest.
RSpec.describe "Public pages", type: :request do
  it "shows the privacy policy to anyone, naming who handles what", :aggregate_failures do
    get privacy_policy_path

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Privacy Policy", "Apple Health", "Anthropic", "contact@ardesian.com")
    expect(User.guest).to be_empty
  end

  it "shows support with the install link once there is one" do
    AppDevice.install_url = "https://testflight.apple.com/join/AbCd1234"

    get support_path

    expect(response.body).to include("Familiar Support", "https://testflight.apple.com/join/AbCd1234")
  end

  it "names each app for the site's saved passwords", :aggregate_failures do
    allow(ENV).to receive(:fetch).and_call_original
    allow(ENV).to receive(:fetch).with("PORTFOLIO_APNS_TEAM_ID", nil).and_return("TEAM123456")

    expect { get "/.well-known/apple-app-site-association" }.not_to change(User, :count)

    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq("application/json")
    expect(response.parsed_body).to eq(
      "webcredentials" => {
        "apps" => [
          "TEAM123456.com.ardesian.arcana-familiar",
          "TEAM123456.com.ardesian.lists",
          "TEAM123456.com.ardesian.calendar",
        ],
      },
    )
  end

  it "answers a page that doesn't exist as not found, rather than an error" do
    expect { get "/pages/about" }.not_to raise_error
    expect(response.status).not_to eq(500)
    expect(response.body).not_to include("undefined method")
  end
end

require "rails_helper"

RSpec.describe "Familiar app device API", type: :request do
  let(:user) { User.me }

  it "locks a revoked device out", :aggregate_failures do
    device, token = AppDevice.issue!(user, name: "Old phone")
    headers = { "Authorization" => "Bearer #{token}" }

    delete "/api/ios/session", headers: headers
    expect(response).to have_http_status(:ok)
    expect(device.reload).to be_revoked

    get "/api/ios/device", headers: headers
    expect(response).to have_http_status(:unauthorized)
  end

  it "refuses a request with no token" do
    get "/api/ios/catalog"

    expect(response).to have_http_status(:unauthorized)
  end

  it "offers hearths to the pickers", :aggregate_failures do
    hearth = user.conversations.create!(mode: :familiar, name: "Chores", metadata: { hearth: true })
    token = AppDevice.issue!(user, name: "Phone").last
    headers = { "Authorization" => "Bearer #{token}" }

    get "/api/ios/catalog", headers: headers.merge("User-Agent" => "ArcanaFamiliar/1.0")
    expect(response.parsed_body["hearths"].pluck("id")).to eq([hearth.id.to_s])
    expect(response.parsed_body).not_to include("boards", "tasks", "routines")
  end

  it "takes what iOS allows and merges push-to-start tokens", :aggregate_failures do
    device, token = AppDevice.issue!(user, name: "Phone", push_to_start_tokens: { "other" => "aa" })
    patch "/api/ios/device", params: {
      permissions:          { location: "granted", health: "denied", teleport: "granted", contacts: "maybe" },
      push_to_start_tokens: { timer: "beef" },
      apns_token:           "cafe",
      turn_on:              ["location", "health"],
      features:             ["contacts"],
      preferences:          { push_badges: false },
    }, headers: { "Authorization" => "Bearer #{token}" }, as: :json

    device.reload
    expect(device.permissions).to eq("location" => "granted", "health" => "denied")
    expect(device.features).to include("location", "battery")
    expect(device.features).not_to include("health", "contacts")
    expect(device.push_to_start_tokens).to eq("other" => "aa", "timer" => "beef")
    expect(device.preference?(:push_badges)).to be(true)
  end

  it "takes what kind of device it is and what it can't run at all", :aggregate_failures do
    device, token = AppDevice.issue!(user, name: "Mac", permissions: { location: "granted" })
    headers = { "Authorization" => "Bearer #{token}" }

    patch "/api/ios/device", params: { platform: "macos", unavailable: ["live_activities", "teleport"] },
      headers: headers, as: :json

    device.reload
    expect(device.platform).to eq("macos")
    expect(device.permissions).to eq("location" => "granted", "live_activities" => "unavailable")
    expect(device.features).not_to include("live_activities")
    expect(device.features).to include("battery")

    patch "/api/ios/device", params: { unavailable: [] }, headers: headers, as: :json
    expect(device.reload).to be_available(:live_activities)
  end

  it "wears the pet it opens to, and their own Familiar's otherwise", :aggregate_failures do
    own = user.conversations.create!(mode: :familiar, familiar_theme: "kumoko", theme_chosen: true)
    Conversation.pin_primary!(own)
    hearth = user.conversations.create!(
      mode:           :familiar,
      familiar_theme: "cobalt",
      theme_chosen:   true,
      metadata:       { hearth: true },
    )
    device, token = AppDevice.issue!(user, name: "iPad")
    headers = { "Authorization" => "Bearer #{token}" }

    get "/api/ios/device", headers: headers
    expect(response.parsed_body["app_icon"]).to eq("kumoko")

    device.update!(preferences: { opens_to: "hearth:#{hearth.id}" })
    get "/api/ios/device", headers: headers
    expect(response.parsed_body["app_icon"]).to eq("cobalt")
  end

  it "switches a feature off when iOS stops allowing it" do
    device, token = AppDevice.issue!(user, name: "Phone", permissions: { location: "granted" })
    device.update!(features: device.features + ["location"])

    patch "/api/ios/device", params: { permissions: { location: "denied" } },
      headers: { "Authorization" => "Bearer #{token}" }, as: :json

    expect(device.reload.features).not_to include("location")
  end

  it "takes a push token off an older install that still holds it" do
    old_device, = AppDevice.issue!(user, name: "Before reinstall", apns_token: "cafe")
    _, token = AppDevice.issue!(user, name: "After reinstall")

    patch "/api/ios/device", params: { apns_token: "cafe" }, headers: { "Authorization" => "Bearer #{token}" }, as: :json

    expect(old_device.reload.apns_token).to be_nil
  end

  it "signs the web view in and only follows its own site" do
    _, token = AppDevice.issue!(user, name: "Phone")
    headers = { "Authorization" => "Bearer #{token}" }

    get "/api/ios/web_session", params: { to: "https://evil.example/" }, headers: headers
    expect(response).to redirect_to("/")

    get "/api/ios/web_session", params: { to: "/agenda" }, headers: headers
    expect(response).to redirect_to("/agenda")
  end
end

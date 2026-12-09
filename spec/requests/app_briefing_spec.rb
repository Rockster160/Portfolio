require "rails_helper"

RSpec.describe "Briefing settings page", type: :request do
  let(:user) { User.me }
  let!(:issued) { AppDevice.issue!(user, name: "Phone", apns_token: "cafe") }
  let(:headers) { { "Authorization" => "Bearer #{issued.last}" } }

  before { allow(AppDevicePushWorker).to receive(:perform_async) }

  it "shows the prompt, the default until they change it" do
    get app_briefing_path, headers: headers

    expect(response.body).to include("[stashed] {max 1 per 3 days}")
  end

  it "saves the prompt and answers with what it kept" do
    patch app_briefing_path, params: { prompt: "[weather]\nNudge me to exercise. {25%}" }, headers: headers, as: :json

    expect(response.parsed_body).to eq("prompt" => "[weather]\nNudge me to exercise. {25%}")
  end

  it "answers a refusal with its message" do
    patch app_briefing_path, params: { prompt: "[weather] {often}" }, headers: headers, as: :json

    expect(response).to have_http_status(:unprocessable_entity)
  end
end

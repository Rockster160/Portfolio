require "rails_helper"

RSpec.describe "Briefing settings page", type: :request do
  let(:user) { User.me }
  let!(:issued) { AppDevice.issue!(user, name: "Phone", apns_token: "cafe") }
  let(:headers) { { "Authorization" => "Bearer #{issued.last}" } }

  before { allow(AppDevicePushWorker).to receive(:perform_async) }

  it "shows every part and the prompt", :aggregate_failures do
    Buddy::BriefingPrefs.save!(user, prompt: "Count down to Friday.")
    get app_briefing_path, headers: headers

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Count down to Friday.", *Buddy::BriefingPrefs::PARTS.values.pluck(:label).map { |l| ERB::Util.html_escape(l) })
  end

  it "saves a switch and the prompt as they change", :aggregate_failures do
    patch app_briefing_path, params: { parts: { weather: "false" } }, headers: headers, as: :json
    expect(response.parsed_body["parts"]["weather"]).to be(false)

    patch app_briefing_path, params: { prompt: "Nudge me to exercise." }, headers: headers, as: :json
    expect(response.parsed_body).to include("prompt" => "Nudge me to exercise.")
    expect(Buddy::BriefingPrefs.off(user.reload)).to eq([:weather])
  end

  it "answers a refusal with its message" do
    patch app_briefing_path, params: { parts: { horoscope: "false" } }, headers: headers, as: :json

    expect(response).to have_http_status(:unprocessable_entity)
  end
end

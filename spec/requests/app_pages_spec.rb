require "rails_helper"

# Small pages the Familiar app opens in its web view, signed in by the
# device's own token.
RSpec.describe "Familiar app pages", type: :request do
  describe "the quick prompt" do
    let(:user) { User.me }
    let!(:issued) { AppDevice.issue!(user, name: "Phone") }
    let(:headers) { { "Authorization" => "Bearer #{issued.last}" } }

    it "has nothing else to fetch, so the app can open its copy offline", :aggregate_failures do
      get app_compose_path, headers: headers

      expect(response).to have_http_status(:ok)
      page = Nokogiri::HTML(response.body)
      expect(page.at_css("textarea[name=text][autofocus]")).to be_present
      expect(page.css("link[rel=stylesheet], script[src], img")).to be_empty
    end
  end

  describe "the briefing settings" do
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
end

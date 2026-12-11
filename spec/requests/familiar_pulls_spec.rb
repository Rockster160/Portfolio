require "rails_helper"

RSpec.describe "/webhooks/familiar/pulls", type: :request do
  let(:user) { User.me }
  let(:parkour) { "Rockster160/ParkourUtah" }
  let(:headers) { { "X-Mac-Agent-Secret" => "shh" } }

  before {
    allow(MacAgent).to receive(:valid_secret?).and_return(false)
    allow(MacAgent).to receive(:valid_secret?).with("shh").and_return(true)
  }

  def merged(title, repo:, sha:, **attrs)
    FeatureBuild.create!(
      user:        user,
      title:       title,
      request:     title,
      repo:        repo,
      status:      :finished,
      finished_at: Time.current,
      merge_sha:   sha,
      **attrs,
    )
  end

  it "lists the merges in a repo the laptop has still to pull, and clears the ones it has" do
    schedule = merged("Class schedule", repo: parkour, sha: "aaa111")
    waiver = merged("Waiver form", repo: parkour, sha: "bbb222")
    merged("Pulled already", repo: parkour, sha: "ccc333", pulled_at: 1.day.ago)
    merged("Deployed", repo: FeatureBuilder::Repos::PORTFOLIO, sha: "ddd444")
    merged("Other repo", repo: "Rockster160/slime-civ", sha: "eee555")
    merged("Deployed from its merge", repo: "Rockster160/hass-config", sha: "ggg777")

    get "/webhooks/familiar/pulls", params: { repo: parkour }, headers: headers

    expect(response.parsed_body["shas"]).to contain_exactly("aaa111", "bbb222")

    post "/webhooks/familiar/pulls", params: { repo: parkour, shas: ["aaa111", "fff666"] }, headers: headers, as: :json

    expect(response.parsed_body["pulled"]).to eq([schedule.id])
    expect(schedule.reload.pulled_at).to be_present
    expect(waiver.reload.pulled_at).to be_nil
  end

  it "turns away a request without the secret" do
    get "/webhooks/familiar/pulls", params: { repo: parkour }, headers: { "X-Mac-Agent-Secret" => "guess" }

    expect(response).to have_http_status(:unauthorized)
  end
end

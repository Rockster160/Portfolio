require "rails_helper"

# What the Mac agent polls for: the things waiting on the person, and the
# merges a repo on the laptop has still to pull. Both answer only to the
# agent's shared secret.
RSpec.describe "Familiar Mac agent webhooks", type: :request do
  describe "GET /webhooks/familiar/needs_you" do
    let(:user) { User.me }
    let(:pulls) { "https://github.com/Rockster160/Portfolio/pull" }

    before {
      allow(MacAgent).to receive(:valid_secret?).and_return(false)
      allow(MacAgent).to receive(:valid_secret?).with("shh").and_return(true)
    }

    def feature_build(title, **attrs)
      FeatureBuild.create!(user: user, title: title, request: title, status: :running, **attrs)
    end

    def production_script(title)
      ProductionScript.create!(
        user:       user,
        title:      title,
        code:       "1",
        commit_sha: "abc1234",
        edited_by:  :mini,
      )
    end

    it "lists PRs waiting on review, builds asking, and scripts waiting on approval" do
      review = feature_build("Bigger icons", pr_number: 41, pr_url: "#{pulls}/41")
      feature_build(
        "Approved already",
        pr_number:   42,
        pr_url:      "#{pulls}/42",
        approved_at: Time.current,
      )
      asking = feature_build(
        "Timer sounds",
        question: "Which sound?",
        asked_at: 1.hour.ago,
        rc_url:   "https://claude.ai/code/session_1",
      )
      feature_build("Still working")
      script = production_script("Add the yell")
      production_script("Ran already").update!(status: :succeeded)

      get "/webhooks/familiar/needs_you", headers: { "X-Mac-Agent-Secret" => "shh" }

      expect(response.parsed_body["needs_you"]).to match([
        include("kind" => "pull", "title" => review.title, "url" => review.pr_url),
        include("kind" => "build", "title" => asking.title, "url" => asking.rc_url),
        include(
          "kind"   => "script",
          "title"  => script.title,
          "reason" => "Production script to approve",
          "url"    => a_string_ending_with("/system/production_scripts"),
        ),
      ])
    end

    it "lists approved PRs in the order they merge, leaving out the held and the one merging" do
      later = feature_build(
        "Car boot",
        pr_number:      100,
        pr_url:         "#{pulls}/100",
        queue_position: 3,
        approved_at:    1.minute.ago,
      )
      sooner = feature_build(
        "Bigger icons",
        pr_number:      98,
        pr_url:         "#{pulls}/98",
        queue_position: 2,
        approved_at:    2.minutes.ago,
      )
      feature_build(
        "Generate images",
        pr_number:      99,
        pr_url:         "#{pulls}/99",
        queue_position: 1,
        approved_at:    3.minutes.ago,
        landing_at:     Time.current,
      )
      feature_build(
        "Set aside",
        pr_number:      97,
        pr_url:         "#{pulls}/97",
        queue_position: 4,
        approved_at:    4.minutes.ago,
        held:           true,
      )
      feature_build("In review", pr_number: 96, pr_url: "#{pulls}/96", queue_position: 5)

      get "/webhooks/familiar/needs_you", headers: { "X-Mac-Agent-Secret" => "shh" }

      expect(response.parsed_body["upcoming"]).to match([
        include("kind" => "Merge", "ticket" => 98, "title" => sooner.title, "url" => sooner.pr_url),
        include("kind" => "Merge", "ticket" => 100, "title" => later.title, "url" => later.pr_url),
      ])
    end

    it "carries the Claude plan's usage as the status line last reported it, and nil before any report" do
      get "/webhooks/familiar/needs_you", headers: { "X-Mac-Agent-Secret" => "shh" }
      expect(response.parsed_body["claude"]).to be_nil

      reported = { seven_day: { used: 83, resets_at: 1_795_266_000, observed_at: 1_795_216_725 } }
      user.crystals.set(:claude_usage, reported.to_json)

      get "/webhooks/familiar/needs_you", headers: { "X-Mac-Agent-Secret" => "shh" }
      expect(response.parsed_body["claude"]).to eq(reported.deep_stringify_keys)
    end

    it "turns away a request without the secret" do
      get "/webhooks/familiar/needs_you", headers: { "X-Mac-Agent-Secret" => "guess" }

      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe "/webhooks/familiar/pulls" do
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
end

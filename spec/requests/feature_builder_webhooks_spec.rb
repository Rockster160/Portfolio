require "rails_helper"

RSpec.describe "Feature Builder webhooks", type: :request do
  let(:user) { User.me }

  describe "POST /webhooks/github" do
    let(:body) { JSON.generate({ "action" => "labeled", "pull_request" => {} }) }

    before { DataStorage[FeatureBuilder::SECRET_KEY] = "shh" }

    def signed(payload, secret="shh")
      "sha256=#{OpenSSL::HMAC.hexdigest("SHA256", secret, payload)}"
    end

    def deliver(payload, signature:, event: "pull_request")
      post "/webhooks/github", params: payload, headers: {
        "Content-Type"        => "application/json",
        "X-GitHub-Event"      => event,
        "X-Hub-Signature-256" => signature,
      }
    end

    it "takes a delivery GitHub signed" do
      deliver(body, signature: signed(body))

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["outcome"]).to eq("ignored")
    end

    it "answers GitHub's ping" do
      deliver("{}", signature: signed("{}"), event: "ping")

      expect(response.parsed_body["outcome"]).to eq("pong")
    end

    it "turns away anything signed with another secret" do
      deliver(body, signature: signed(body, "guess"))

      expect(response).to have_http_status(:unauthorized)
    end

    context "with a push to a builder's branch" do
      let(:build) { FeatureBuild.create!(user: user, title: "Hearth", request: "x", branch: "rn/hearth") }

      before { allow(MacSyncWorker).to receive(:perform_async) }

      def push(branch)
        payload = JSON.generate({ "ref" => "refs/heads/#{branch}", "repository" => {} })
        deliver(payload, signature: signed(payload), event: "push")
      end

      it "has the laptop sync when the branch carries work handed off from it" do
        Handoff.create!(
          user:          user,
          name:          "handoff-20261221-010000",
          title:         "Hearth",
          sha:           "abc",
          feature_build: build,
        )

        push("rn/hearth")

        expect(response.parsed_body["outcome"]).to eq("syncing_laptop")
        expect(MacSyncWorker).to have_received(:perform_async).with(true)
      end

      it "leaves the laptop alone once that work has shipped" do
        Handoff.create!(
          user:          user,
          name:          "handoff-20261221-010000",
          title:         "Hearth",
          sha:           "abc",
          feature_build: build,
          shipped_at:    Time.current,
        )

        push("rn/hearth")

        expect(MacSyncWorker).not_to have_received(:perform_async)
      end
    end
  end

  describe "POST /webhooks/familiar/builds" do
    let!(:primary) { user.conversations.create!(mode: :familiar, last_message_at: Time.current) }

    before {
      allow(MacAgent).to receive(:valid_secret?).and_return(false)
      allow(MacAgent).to receive(:valid_secret?).with("shh").and_return(true)
      allow(FeatureBuildStartWorker).to receive(:perform_async)
    }

    def hand_over(params, secret: "shh")
      post "/webhooks/familiar/builds", params: params, as: :json, headers: { "X-Mac-Agent-Secret" => secret }
    end

    it "starts a build with the brief, speaking in the primary Familiar thread" do
      hand_over({ title: "Questions can build", request: "Add /feature to the Questions session." })

      expect(response).to have_http_status(:ok)
      build = FeatureBuild.find(response.parsed_body["id"])
      expect(build.title).to eq("Questions can build")
      expect(build.request).to eq("Add /feature to the Questions session.")
      expect(build.user).to eq(user)
      expect(build.conversation).to eq(primary)
      expect(build.message.body).to include("Starting a Feature Builder")
      expect(FeatureBuildStartWorker).to have_received(:perform_async).with(build.id, nil)
    end

    it "speaks in the thread of the `/q` that handed it over" do
      thread = user.conversations.create!(name: :Other, mode: :familiar)
      quick = FeatureBuild.create!(
        user: user, conversation: thread, title: "Q", request: "q", kind: :quick, status: :running,
      )

      hand_over({ title: "Fix the gate", request: "Make it sound once.", from_build_id: quick.id })

      expect(FeatureBuild.find(response.parsed_body["id"]).conversation).to eq(thread)
    end

    it "names it from the brief when no title is given" do
      hand_over({ request: "Dark mode for lists\n\nMore detail." })

      expect(FeatureBuild.last.title).to eq("Dark mode for lists")
    end

    it "turns away an empty brief" do
      expect { hand_over({ title: "Nothing", request: "  " }) }.not_to change(FeatureBuild, :count)

      expect(response).to have_http_status(:bad_request)
    end

    it "is turned away without the Mac's secret" do
      expect { hand_over({ request: "Dark mode" }, secret: "guess") }.not_to change(FeatureBuild, :count)

      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe "handoffs" do
    let!(:primary) { user.conversations.create!(mode: :familiar, last_message_at: Time.current) }
    let(:secret) { { "X-Mac-Agent-Secret" => "shh" } }

    before {
      allow(MacAgent).to receive(:valid_secret?).and_return(false)
      allow(MacAgent).to receive(:valid_secret?).with("shh").and_return(true)
      allow(FeatureBuildStartWorker).to receive(:perform_async)
    }

    def record(name="handoff-20261217-003447")
      post "/webhooks/familiar/handoffs", as: :json, headers: secret, params: {
        name:  name,
        title: "Hearth tablets",
        sha:   "abc123",
        host:  "laptop",
        paths: ["a.rb"],
      }
    end

    it "records the handoff, and a build started for it has it from the same request" do
      record
      post "/webhooks/familiar/builds", as: :json, headers: secret, params: {
        title:   "Hearth tablets",
        request: "Commit it.",
        handoff: "handoff-20261217-003447",
      }

      handoff = Handoff.find_by!(name: "handoff-20261217-003447")
      expect(handoff).to have_attributes(paths: ["a.rb"], feature_build_id: response.parsed_body["id"])
    end

    it "takes the open build it went to, then the builder taking it" do
      record
      build = FeatureBuild.create!(user: user, title: "Earlier", request: "x", status: :running)

      patch "/webhooks/familiar/handoffs/handoff-20261217-003447", as: :json, headers: secret,
        params: { build_id: build.id }
      patch "/webhooks/familiar/handoffs/handoff-20261217-003447", as: :json, headers: secret,
        params: { taken: true, build_id: build.id }

      expect(Handoff.last).to have_attributes(feature_build: build, taken_at: be_present)
      expect(response.parsed_body["stage"]).to eq("building")
    end

    it "strands it when the Mini says the message carrying it never arrived" do
      record

      patch "/webhooks/familiar/handoffs/handoff-20261217-003447", as: :json, headers: secret,
        params: { error: "its worktree is gone" }

      expect(response.parsed_body).to include("stage" => "stranded", "reason" => "its worktree is gone")
    end

    it "lists the ones asked for by name, shipped or not" do
      record
      record("handoff-20261217-010000")
      Handoff.last.update!(shipped_at: Time.current)

      get "/webhooks/familiar/handoffs", headers: secret,
        params: { names: ["handoff-20261217-010000", "handoff-unknown"] }

      expect(response.parsed_body["handoffs"]).to contain_exactly(
        include("name" => "handoff-20261217-010000", "shipped" => true),
      )
    end

    it "says which branch the builder took it onto, and where to reach the Mini" do
      record
      build = FeatureBuild.create!(user: user, title: "Earlier", request: "x", branch: "rn/hearth")
      Handoff.last.update!(feature_build: build, taken_at: Time.current)
      allow(MacAgent).to receive(:base_url).with(:mini).and_return("http://203.0.113.9:8788")

      get "/webhooks/familiar/handoffs", headers: secret, params: { names: ["handoff-20261217-003447"] }

      expect(response.parsed_body).to include("mini_url" => "http://203.0.113.9:8788")
      expect(response.parsed_body["handoffs"].first).to include("branch" => "rn/hearth", "taken" => true)
    end

    it "is turned away without the Mac's secret" do
      expect {
        post "/webhooks/familiar/handoffs", as: :json, params: { name: "handoff-x", title: "x", sha: "y" }
      }.not_to change(Handoff, :count)
    end
  end

  describe "PATCH /webhooks/familiar/builds/:id" do
    let(:build) { FeatureBuild.create!(user: user, title: "Dark mode", request: "dark mode") }

    before {
      allow(MacAgent).to receive(:valid_secret?).and_return(false)
      allow(MacAgent).to receive(:valid_secret?).with("shh").and_return(true)
    }

    it "takes the Mini's word on how a build is going" do
      patch "/webhooks/familiar/builds/#{build.id}",
        params:  { status: "running", rc_url: "https://claude.ai/code/session_abc", user_id: 99 },
        as:      :json,
        headers: { "X-Mac-Agent-Secret" => "shh" }

      expect(response).to have_http_status(:ok)
      expect(build.reload).to be_status_running
      expect(build.rc_url).to eq("https://claude.ai/code/session_abc")
      expect(build.user).to eq(user)
    end

    it "takes a Claude Code prompt's choices along with its question, as buttons on the card" do
      thread = user.conversations.create!(mode: :familiar, last_message_at: Time.current)
      build.update!(conversation: thread)

      params = {
        waiting_at: Time.current.iso8601,
        question:   "Do you want to proceed?",
        choices:    ["Yes", "No"],
      }
      patch "/webhooks/familiar/builds/#{build.id}",
        params:  params,
        as:      :json,
        headers: { "X-Mac-Agent-Secret" => "shh" }

      card = thread.messages.order(:id).last
      expect(card.metadata["buttons"].pluck("label")).to eq(["Yes", "No"])
    end

    it "is turned away without the Mac's secret" do
      patch "/webhooks/familiar/builds/#{build.id}", params: { status: "failed" }, as: :json

      expect(response).to have_http_status(:unauthorized)
      expect(build.reload).to be_status_starting
    end
  end

  describe "POST /webhooks/familiar/claude_sessions" do
    let(:audit) { user.conversations.create!(name: DailyAudit::NAME, mode: :claude) }

    before {
      allow(MacAgent).to receive(:valid_secret?).and_return(false)
      allow(MacAgent).to receive(:valid_secret?).with("shh").and_return(true)
    }

    def report(secret)
      post "/webhooks/familiar/claude_sessions",
        params:  { machine: "mini", sessions: [{ conversation_id: audit.id, kind: "turn", working: true }] },
        as:      :json,
        headers: { "X-Mac-Agent-Secret" => secret }
    end

    it "puts the Mini's working sessions on the chip" do
      report("shh")

      expect(response).to have_http_status(:ok)
      expect(BackgroundProcess.live_find(user, FeatureBuilder::CHIP_KEY).name).to eq("Auditing…")
    end

    it "is turned away without the Mac's secret" do
      report("nope")

      expect(response).to have_http_status(:unauthorized)
      expect(BackgroundProcess.live_find(user, FeatureBuilder::CHIP_KEY)).to be_nil
    end
  end
end

require "rails_helper"

RSpec.describe "Claude on the Mini page", type: :request do
  let(:user) { User.me }
  let!(:build) {
    FeatureBuild.create!(
      user:      user,
      title:     "Dark mode",
      request:   "dark mode",
      status:    :running,
      branch:    "byte/1-dark-mode",
      rc_url:    "https://claude.ai/code/session_abc",
      pr_number: 42,
      pr_url:    "https://github.com/Rockster160/Portfolio/pull/42",
    )
  }

  def sign_in
    user.update!(password: "password123", password_confirmation: "password123")
    post login_path, params: { user: { username: user.username, password: "password123" } }
  end

  before { sign_in }

  it "lists past builds with their branch and PR" do
    build.update!(status: :finished)

    get system_claude_path

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Feature builds", "Dark mode", "byte/1-dark-mode", "PR #42")
  end

  it "lists a build once, in the first section that has it" do
    FeatureBuilder.report_sessions!(machine: :mini, sessions: [
      { "build_id" => build.id, "kind" => "builder", "working" => false },
    ])

    get system_claude_path

    expect(response.body).to include("Merge queue", "waiting on your review")
    expect(response.body.scan("Dark mode").length).to eq(1)
    expect(response.body).to include("Nothing is running on Portfolio on the Mini.")
  end

  it "lists a working build under running, not again in the history" do
    build.update!(pr_url: nil, pr_number: nil)
    FeatureBuilder.report_sessions!(machine: :mini, sessions: [
      { "build_id" => build.id, "kind" => "builder", "working" => true },
    ])

    get system_claude_path

    expect(response.body).to include("Running now", "working", "Stop")
    expect(response.body.scan("Dark mode").length).to eq(1)
  end

  it "says so when nothing is running" do
    get system_claude_path

    expect(response.body).to include("Nothing is running on Portfolio on the Mini.")
  end

  it "lists a build waiting on an answer" do
    FeatureBuild.create!(user: user, title: "Bigger icons", request: "bigger icons", status: :running).tap { |asking|
      FeatureBuilder.report_sessions!(machine: :mini, sessions: [
        { "build_id" => asking.id, "kind" => "builder", "working" => false },
      ])
    }

    get system_claude_path

    expect(response.body).to include("Waiting on you", "Bigger icons")
  end

  it "lists an idle session left open on purpose at rest, apart from what waits on you" do
    quick = FeatureBuild.create!(
      user:    user,
      title:   "Workout reminder",
      request: "workout reminder",
      kind:    :quick,
      status:  :running,
    )
    asking = FeatureBuild.create!(user: user, title: "Bigger icons", request: "bigger icons", status: :running)
    FeatureBuilder.report_sessions!(machine: :mini, sessions: [
      { "build_id" => quick.id, "kind" => "builder", "working" => false },
      { "build_id" => asking.id, "kind" => "builder", "working" => false },
      { "kind" => "questions", "working" => false },
    ])

    get system_claude_path

    waiting, rest = response.body.split("Running now")
    running, resting = rest.split("At rest")
    expect(waiting).to include("Waiting on you", "Bigger icons")
    expect(waiting).not_to include("Workout reminder", "Questions")
    expect(running).to include("Nothing is running on Portfolio on the Mini.")
    expect(resting).to include("Workout reminder", "Questions", "at rest")
    expect(resting).not_to include("Bigger icons")
  end

  it "lists the PRs in the merge queue, and not a plan it's building from" do
    planned = FeatureBuild.create!(
      user:       user,
      title:      "Repeating timers",
      request:    "repeating timers",
      status:     :running,
      planned_at: 1.hour.ago,
      rc_url:     "https://claude.ai/code/session_plan",
    )
    FeatureBuilder.report_sessions!(machine: :mini, sessions: [
      { "build_id" => planned.id, "kind" => "builder", "working" => true },
    ])

    get system_claude_path

    expect(response.body).to include("Merge queue", "waiting on your review", "building", "Repeating timers")
    expect(response.body).not_to include("plan ready")
  end

  it "opens the questions session in Claude" do
    stub_request(:post, %r{/familiar/builder\z}).with(
      body: hash_including("action" => "questions"),
    ).to_return(status: 200, body: { ok: true, rc_url: "https://claude.ai/code/session_q" }.to_json)

    post system_claude_questions_path

    expect(response).to redirect_to("https://claude.ai/code/session_q")
  end

  describe "when the questions session can't be opened" do
    it "passes on why Claude didn't come up" do
      stub_request(:post, %r{/familiar/builder\z}).to_return(
        status: 502,
        body:   { ok: false, error: "Claude exited before it was ready" }.to_json,
      )

      post system_claude_questions_path

      expect(response).to redirect_to(system_claude_path)
      expect(flash[:notice]).to eq("Claude didn't come up on the Mini: Claude exited before it was ready")
    end

    it "says Byte needs a restart when it doesn't know the action" do
      stub_request(:post, %r{/familiar/builder\z}).to_return(
        status: 404,
        body:   { ok: false, error: "no build 0 here" }.to_json,
      )

      post system_claude_questions_path

      expect(flash[:notice]).to include("older code", "Restart it")
    end

    it "says the Mini didn't answer when it can't be reached" do
      stub_request(:post, %r{/familiar/builder\z}).to_raise(Errno::ECONNREFUSED)

      post system_claude_questions_path

      expect(flash[:notice]).to include("The Mini didn't answer")
    end
  end

  describe "signing Claude on the Mini back in" do
    it "shows the page" do
      get system_claude_sign_in_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Approve on claude.ai")
    end

    it "starts a sign-in and hands back the page to approve it on" do
      stub_request(:post, %r{/familiar/sign_in\z}).with(
        body: hash_including("action" => "start"),
      ).to_return(
        status: 200,
        body:   { ok: true, url: "https://claude.ai/oauth/authorize?abc" }.to_json,
      )

      post system_claude_sign_in_path, params: { step: :start }, as: :json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include("url" => "https://claude.ai/oauth/authorize?abc")
    end

    it "passes on the code and what the Mini said when it was refused" do
      stub_request(:post, %r{/familiar/sign_in\z}).with(
        body: hash_including("action" => "code", "code" => "abc#def"),
      ).to_return(status: 422, body: { ok: false, error: "Invalid code" }.to_json)

      post system_claude_sign_in_path, params: { step: :code, code: "abc#def" }, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body).to include("error" => "Invalid code")
    end

    it "says the Mini didn't answer when it can't be reached" do
      stub_request(:post, %r{/familiar/sign_in\z}).to_raise(Errno::ECONNREFUSED)

      post system_claude_sign_in_path, params: { step: :start }, as: :json

      expect(response.parsed_body["error"]).to include("The Mini didn't answer")
    end

    it "turns away a step it doesn't know" do
      post system_claude_sign_in_path, params: { step: :logout }, as: :json

      expect(response).to have_http_status(:bad_request)
    end
  end

  it "asks the Mini to close a build's session" do
    stop = stub_request(:post, %r{/familiar/builder\z}).with(
      body: hash_including("action" => "stop", "build_id" => build.id),
    ).to_return(status: 200, body: "{}")

    post system_claude_stop_path(id: build.id)

    expect(stop).to have_been_requested
    expect(build.reload).to be_status_stopped
    expect(response).to redirect_to(system_claude_path)
  end

  describe "canceling a build" do
    it "asks the Mini to close its PR and clean up, and finishes it" do
      cancel = stub_request(:post, %r{/familiar/builder\z}).with(
        body: hash_including(
          "action"    => "cancel",
          "build_id"  => build.id,
          "pr_number" => 42,
          "branch"    => "byte/1-dark-mode",
        ),
      ).to_return(status: 200, body: "{}")

      post system_claude_cancel_path(id: build.id)

      expect(cancel).to have_been_requested
      expect(build.reload).to be_status_finished
      expect(build.closed_reason).to eq(FeatureBuilder::CANCELED_REASON)
      expect(flash[:notice]).to eq("Canceled Dark mode.")
    end

    it "leaves the build running when the Mini doesn't answer" do
      stub_request(:post, %r{/familiar/builder\z}).to_raise(Errno::ECONNREFUSED)

      post system_claude_cancel_path(id: build.id)

      expect(build.reload).to be_status_running
      expect(flash[:notice]).to include("wasn't canceled")
    end

    it "offers Cancel on an unfinished build and not on a finished one" do
      get system_claude_path
      expect(response.body).to include(system_claude_cancel_path(id: build.id))

      build.update!(status: :finished)
      get system_claude_path
      expect(response.body).not_to include(system_claude_cancel_path(id: build.id))
    end
  end

  describe "the merge queue" do
    before { allow(MacAgent).to receive(:builder).and_return(true) }

    it "lists builds with an open PR in queue order, with what each is waiting on" do
      MergeQueue.enqueue!(build)

      get system_claude_path

      expect(response.body).to include("Merge queue", "waiting on your review", "Approve to merge")
    end

    it "approves, holds and reorders from the page" do
      other = FeatureBuild.create!(
        user: user, title: "Other", request: "other", status: :running, pr_number: 43, pr_url: "https://github.com/x/pull/43",
      )
      [build, other].each { |queued| MergeQueue.enqueue!(queued) }

      post system_claude_queue_path(id: other.id, act: :top)
      post system_claude_queue_path(id: build.id, act: :hold)
      post system_claude_queue_path(id: build.id, act: :approve)

      expect(response).to redirect_to(system_claude_path(anchor: "merge-queue"))
      expect(MergeQueue.builds(user)).to eq([other, build])
      expect(MergeQueue.state(build.reload)).to eq(:held)
      expect(build.approved_at).to be_present
      expect(MacAgent).not_to have_received(:builder).with(:land, anything)
    end

    it "shows the whole title, not the shortened one" do
      request = "Clicking ANY link in Byte should ALWAYS open in a new tab, never inside the app itself"
      build.update!(request: request, title: "Clicking ANY link in Byte should ALWAYS open in a new tab…")
      MergeQueue.enqueue!(build)

      get system_claude_path

      expect(response.body).to include(request)
      expect(response.body).not_to include(build.title)
    end

    it "shows a merge still waiting on its deploy at the top of the line" do
      build.update!(status: :finished, finished_at: Time.current, merge_sha: "abc1234")

      get system_claude_path

      expect(response.body).to include("Merge queue", "merged, waiting on its deploy since")
    end
  end

  describe "a merge in another repo" do
    before {
      build.update!(
        repo:        "Rockster160/ParkourUtah",
        status:      :finished,
        finished_at: Time.current,
        merge_sha:   "abc1234",
      )
    }

    it "is listed to pull until it's marked pulled" do
      get system_claude_path

      expect(response.body).to include("To pull", "git -C ~/code/ParkourUtah pull")

      post system_claude_pulled_path(id: build.id)

      expect(build.reload.pulled_at).to be_present
      follow_redirect!
      expect(response.body).not_to include("To pull")
    end
  end
end

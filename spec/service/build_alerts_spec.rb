require "rails_helper"

RSpec.describe BuildAlerts do
  let(:user) { create(:user, role: :admin) }

  before { allow(User).to receive(:me).and_return(user) }

  def make(**attributes)
    FeatureBuild.create!(user: user, title: "Thing", request: "thing", status: :running, planned_at: 1.hour.ago, **attributes)
  end

  def pr(number, **attributes)
    make(pr_url: "https://github.com/x/y/pull/#{number}", pr_number: number, **attributes)
  end

  def hand_off(build, name: "handoff-#{build.id}", title: build.title)
    Handoff.create!(user: user, name: name, title: title, sha: "abc", feature_build: build, taken_at: Time.current)
  end

  def report(*sessions)
    FeatureBuilder.report_sessions!(machine: :mini, sessions: sessions)
  end

  # Every build alert up, by step.
  def alerts
    BackgroundProcess.where(user: user).live.where("key LIKE 'builds:%'").index_by { |row| row.key.delete_prefix("builds:") }
  end

  it "puts a handoff and a build on the same step on one alert, counted and linked to the list" do
    hand_off(pr(1, title: "Agenda"))
    pr(2, title: "Lists")

    described_class.refresh!(user)

    expect(alerts.keys).to eq(["review"])
    expect(alerts["review"]).to have_attributes(name: "2 PRs to review", state: "waiting")
    expect(alerts["review"].links).to eq([{ "label" => "Claude on the Mini", "url" => "http://localhost:3141/system/claude" }])
  end

  it "names one alone on its step, and links to its PR" do
    build = pr(1, title: "Agenda")
    hand_off(build)

    described_class.refresh!(user)

    expect(alerts["review"]).to have_attributes(name: "Handoff in review")
    expect(alerts["review"].links).to eq([{ "label" => "Agenda", "url" => build.pr_url }])
  end

  it "shows two handoffs sent to the same build once, under the newer" do
    build = pr(1, title: "Agenda")
    hand_off(build, name: "handoff-a", title: "Agenda")
    hand_off(build, name: "handoff-b", title: "Agenda ready for App Store")

    described_class.refresh!(user)

    expect(alerts.keys).to eq(["review"])
    expect(alerts["review"]).to have_attributes(name: "Handoff in review", detail: "Kept on handoff-b")
  end

  it "keeps different steps apart, waiting on them or only news" do
    pr(1)
    pr(2, approved_at: Time.current)
    asking = make
    working = make
    report(
      { "build_id" => asking.id, "kind" => "builder", "working" => false },
      { "build_id" => working.id, "kind" => "builder", "working" => true },
    )

    expect(alerts.transform_values { |row| [row.name, row.state] }).to eq(
      "review"   => ["PR to review", "waiting"],
      "approved" => ["PR approved", "info"],
      "asking"   => ["Build asking you", "waiting"],
      "building" => ["Building…", "running"],
    )
  end

  it "moves a build from one step to the next, leaving nothing behind" do
    build = make
    report({ "build_id" => build.id, "kind" => "builder", "working" => true })
    expect(alerts.keys).to eq(["building"])

    build.update!(pr_url: "https://github.com/x/y/pull/1", pr_number: 1)
    report({ "build_id" => build.id, "kind" => "builder", "working" => false })

    expect(alerts.keys).to eq(["review"])
  end

  it "shows a handoff's build working as the handoff, not as a second build" do
    build = make
    hand_off(build)
    report({ "build_id" => build.id, "kind" => "builder", "working" => true })

    expect(alerts.transform_values(&:name)).to eq("building" => "Handoff building")
    expect(BackgroundProcess.live_find(user, FeatureBuilder::CHIP_KEY)).to be_nil
  end

  it "leaves a handoff's deploy to the deploy's own alert while it is up" do
    build = make(merge_sha: "def456", status: :finished)
    handoff = hand_off(build)
    described_class.refresh!(user)
    expect(alerts.keys).to eq(["deploying"])

    BackgroundProcess.note(user: user, key: :deploy, name: "Deploying…", state: :running)
    expect(alerts).to be_empty

    BackgroundProcess.clear(user: user, key: :deploy)
    expect(alerts.keys).to eq(["deploying"])

    build.update!(deployed_at: Time.current)
    expect(handoff.reload.shipped_at).to be_present
    expect(alerts).to be_empty
  end

  it "shows nothing for a handoff that has shipped" do
    build = make(merge_sha: "def456", status: :finished, deployed_at: Time.current)
    Handoff.create!(user: user, name: "handoff-1", title: "A", sha: "abc", feature_build: build, taken_at: 1.hour.ago, shipped_at: 1.minute.ago)
    described_class.refresh!(user)

    expect(alerts).to be_empty
  end

  describe "moving from one step to the next" do
    def sent
      messages = []
      allow(MonitorChannel).to receive(:broadcast_to) { |_user, message| messages << message[:data] }
      yield
      messages
    end

    it "takes the old alert down and puts the new one up in one change" do
      build = make
      hand_off(build)
      report({ "build_id" => build.id, "kind" => "builder", "working" => true })

      messages = sent { build.update!(pr_url: "https://github.com/x/y/pull/1", pr_number: 1) }
      messages = messages.select { |message| message[:reason] == :batch || message[:process]&.dig(:key).to_s.start_with?("builds:") }

      expect(messages.length).to eq(1)
      expect(messages.first[:processes].map { |row| [row[:key], row[:finished_at].present?] }).to contain_exactly(
        ["builds:reviewing", false],
        ["builds:building", true],
      )
      expect(alerts.keys).to eq(["reviewing"])
    end

    it "puts the deploy's alert up and the handoff's down in one change" do
      hand_off(make(merge_sha: "def456", status: :finished))
      described_class.refresh!(user)

      messages = sent { BackgroundProcess.note(user: user, key: :deploy, name: "Deploying…", state: :running) }

      expect(messages.length).to eq(1)
      expect(messages.first[:processes].map { |row| [row[:key], row[:finished_at].present?] }).to contain_exactly(
        ["deploy", false],
        ["builds:deploying", true],
      )
    end

    it "takes the handoff's alert down when it ships, putting nothing up in its place" do
      build = make(merge_sha: "def456", status: :finished)
      hand_off(build)
      described_class.refresh!(user)

      messages = sent { build.update!(deployed_at: Time.current) }
      messages = messages.select { |message| message[:reason] == :batch || message[:process]&.dig(:key).to_s.start_with?("builds:") }

      expect(messages.length).to eq(1)
      expect(messages.first[:process]).to include(key: "builds:deploying", finished_at: be_present)
    end
  end

  it "leaves an alert that hasn't changed alone" do
    pr(1)
    described_class.refresh!(user)
    before = alerts["review"].heartbeat_at

    travel(1.minute) { described_class.refresh!(user) }

    expect(alerts["review"].heartbeat_at).to eq(before)
  end
end

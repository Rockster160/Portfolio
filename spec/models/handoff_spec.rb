require "rails_helper"

RSpec.describe Handoff do
  let(:user) { create(:user) }
  let(:build) { FeatureBuild.create!(user: user, title: "Hearth tablets", request: "tablets", status: :running) }
  let(:handoff) { described_class.create!(user: user, name: "handoff-20261217-003447", title: "Hearth tablets", sha: "abc123") }

  def chip
    BackgroundProcess.live_find(user, handoff.chip_key)
  end

  it "puts its chip up as soon as it is recorded, before any build has it" do
    expect(chip).to have_attributes(name: "Handoff not sent", state: "waiting")
  end

  it "follows its build from sent, through taken, to the PR waiting on review" do
    handoff.update!(feature_build: build)
    expect(chip.name).to eq("Handoff sent")

    handoff.update!(taken_at: Time.current)
    expect(chip.name).to eq("Handoff building")

    build.update!(pr_url: "https://github.com/x/y/pull/9", pr_number: 9)
    expect(chip).to have_attributes(name: "Handoff in review", links: [hash_including("url" => build.pr_url)])
  end

  it "is stranded, not dropped, when its build ends without merging" do
    handoff.update!(feature_build: build, taken_at: Time.current)

    build.update!(status: :finished)

    expect(handoff.reload.stage).to eq(:stranded)
    expect(chip).to have_attributes(name: "Handoff stranded", state: "failed", detail: "Build ended unmerged")
  end

  it "is stranded when the build merged without ever taking it" do
    handoff.update!(feature_build: build)

    build.update!(merge_sha: "def456", status: :finished, deployed_at: Time.current)

    expect(handoff.reload).to have_attributes(stage: :stranded, shipped_at: nil)
  end

  it "ships once the merge that took it is live" do
    handoff.update!(feature_build: build, taken_at: Time.current)

    build.update!(merge_sha: "def456", status: :finished)
    expect(handoff.reload.stage).to eq(:deploying)

    build.update!(deployed_at: Time.current)
    expect(handoff.reload.shipped_at).to be_present
    expect(chip).to have_attributes(name: "Handoff shipped", state: "finished")
  end

  it "follows a later session carrying the build on" do
    handoff.update!(feature_build: build, taken_at: Time.current)
    build.update!(status: :finished)
    carrying = FeatureBuild.create!(user: user, title: "Hearth tablets", request: "more", parent: build, status: :running)

    carrying.update!(pr_url: "https://github.com/x/y/pull/10", pr_number: 10)

    expect(handoff.reload.stage).to eq(:review)
  end
end

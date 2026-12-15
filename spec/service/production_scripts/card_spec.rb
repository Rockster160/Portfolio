require "rails_helper"

RSpec.describe ProductionScripts::Card do
  let(:user) { User.me }
  let(:thread) { user.conversations.create!(name: :Familiar, mode: :familiar) }
  let(:build) {
    FeatureBuild.create!(
      user:         user,
      conversation: thread,
      title:        "Workout pings",
      request:      "ping",
      status:       :running,
      rc_url:       "https://claude.ai/code/session_abc",
      pr_url:       "https://github.com/x/y/pull/7",
      pr_number:    7,
    )
  }
  let(:code) {
    <<~RUBY
      spell = Spell.find(49)
      spell.update!(code: <<~'ARCANA')
        done = Universal.vow("workout", {})::Boolean
      ARCANA
      puts "WROTE spell 49"
    RUBY
  }
  let(:script) {
    ProductionScripts.create!(
      user:          user,
      feature_build: build,
      title:         "Lowes Airsports key",
      code:          code,
      commit_sha:    "abc1234",
      edited_by:     :mini,
    )
  }

  # Whether the commit is live only feeds the approval chip, and asking means
  # shelling out to git on every save.
  before {
    allow(Familiar::CompanionDelivery).to receive(:notify)
    allow(ProductionScripts).to receive(:deployed?).and_return(true)
  }

  it "posts into the build's thread, and draws from the script as it is now" do
    card = described_class.post!(script)

    expect(card.conversation).to eq(thread)
    wire = card.as_wire[:script]
    expect(wire).to include(
      id:          script.id,
      title:       "Lowes Airsports key",
      status:      "pending",
      approvable:  true,
      skippable:   true,
      pr_url:      "https://github.com/x/y/pull/7",
      session_url: "https://claude.ai/code/session_abc",
      superseded:  false,
    )
    expect(wire[:url]).to end_with("/system/production_scripts/#{script.id}")
    expect(wire[:html]).to include("<span class=\"rh-const\">Spell</span>", "ps-heredoc ps-arcana")

    script.update!(status: :skipped)
    expect(card.reload.as_wire[:script]).to include(status: "skipped", approvable: false, skippable: false)
  end

  it "goes to the primary thread when the script came from no build" do
    script.update!(feature_build: nil)
    allow(Conversation).to receive(:for_self_initiated).with(user).and_return(thread)

    expect(described_class.post!(script).conversation).to eq(thread)
  end

  it "leaves an older card pointing at the newer one once the script is sent again" do
    first = described_class.post!(script)
    second = described_class.post!(script, updated: true)

    expect(first.reload.as_wire[:script]).to include(superseded: true)
    expect(second.as_wire[:script]).to include(superseded: false, step: "Changed, so it needs approving again")
  end

  it "repaints the older card in open threads as it's superseded" do
    first = described_class.post!(script)
    painted = []
    allow(MonitorChannel).to receive(:broadcast_to) { |_user, payload| painted << payload }

    ProductionScripts.edit!(script, code: "puts 1", edited_by: :mini)
    described_class.post!(script, updated: true)

    last = painted.reverse.find { |payload| payload.dig(:data, :message, :id) == first.id }
    expect(last.dig(:data, :message, :script)).to include(superseded: true)
  end

  it "settles once the script has run or been skipped" do
    card = described_class.post!(script)
    expect(card.as_wire[:script]).to include(settled: false)

    script.update!(status: :failed)
    expect(card.reload.as_wire[:script]).to include(settled: false, approvable: true)

    script.update!(status: :succeeded)
    expect(card.reload.as_wire[:script]).to include(settled: true)
  end

  it "says only what it was when the script is gone" do
    card = described_class.post!(script)
    script.destroy!

    expect(card.reload.as_wire[:script]).to be_nil
  end
end

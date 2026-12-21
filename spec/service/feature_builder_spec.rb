require "rails_helper"

RSpec.describe FeatureBuilder do
  # The merge queue locks its owner's row, so the owner is a user of this
  # example's own rather than the shared User.me row other processes lock too.
  let(:user)   { create(:user, role: :admin) }
  let(:thread) { user.conversations.create!(mode: :familiar, last_message_at: Time.current) }
  let(:build)  {
    allow(FeatureBuildStartWorker).to receive(:perform_async)
    message = described_class.start!(user: user, conversation: thread, text: "add dark mode")
    FeatureBuild.find(message.metadata["feature_build_id"])
  }
  let(:branch) { "byte/#{build.id}-dark-mode" }

  before {
    allow(User).to receive(:me).and_return(user)
    allow(FeatureBuilderFeedbackWorker).to receive(:perform_in)
    ActiveStorage::Current.url_options = { host: "example.com", protocol: "https" }
  }

  after { ActiveStorage::Current.url_options = nil }

  def pull_request(ref: branch, number: 42, merged: false)
    { "number" => number, "head" => { "ref" => ref }, "merged" => merged }
  end

  describe "a build handed a brief" do
    it "is named by its title rather than the brief's first line" do
      allow(FeatureBuildStartWorker).to receive(:perform_async)
      brief = "**What and why**: the Questions session can start builds.\n\nPlan: ..."
      handed = described_class.launch!(user: user, conversation: thread, request: brief, title: "Feature from questions")

      expect(handed.title).to eq("Feature from questions")
      expect(handed.request).to eq(brief)
      expect(handed.message.body).to include("**Feature from questions**")
    end
  end

  describe "the thread it was asked from" do
    it "hears one message, rewritten with the session's link once the Mini has it" do
      described_class.update_from_mini!(build, {
        "status" => "running",
        "branch" => branch,
        "rc_url" => "https://claude.ai/code/session_abc",
      })

      expect(thread.messages.count).to eq(2)
      expect(thread.messages.last.body).to eq(
        "**dark mode**\nBuilding on the Mini\n[Open it in Claude](https://claude.ai/code/session_abc)",
      )
    end

    it "is sent the PR once, when the Mini first reports it, with the session's link" do
      allow(Familiar::CompanionDelivery).to receive(:deliver_plain).and_call_original
      build.update!(status: :running, rc_url: "https://claude.ai/code/session_abc")
      pr = { "pr_number" => 42, "pr_url" => "https://github.com/Rockster160/Portfolio/pull/42" }

      described_class.update_from_mini!(build, pr)
      described_class.update_from_mini!(build, pr)

      expect(Familiar::CompanionDelivery).to have_received(:deliver_plain).once
      expect(thread.messages.last.body).to include(
        "[PR #42](https://github.com/Rockster160/Portfolio/pull/42)",
        "[Open it in Claude](https://claude.ai/code/session_abc)",
      )
    end

    it "moves its card to the bottom of the thread when the PR opens, leaving no copy behind" do
      build.update!(status: :running)
      card = build.message
      described_class.say(thread, "something in between")

      described_class.update_from_mini!(build, { "pr_number" => 42, "pr_url" => "https://x/pull/42" })

      expect(Message.exists?(card.id)).to be(false)
      expect(thread.messages.order(:id).last).to eq(build.reload.message)
      expect(build.message.body).to include("\nReady for review\n")

      build.update!(approved_at: Time.current, landing_at: 1.hour.ago)
      expect(build.message.reload.body).to include("\nMerging\n")
      expect(thread.messages.where("body LIKE ?", "%Ready for review%")).to be_empty
    end

    it "says why when the build couldn't start" do
      described_class.update_from_mini!(build, { "status" => "failed", "error" => "git fetch failed" })

      expect(thread.messages.last.body).to include("Couldn't start", "git fetch failed")
    end

    it "links the Mini page until the session has a link of its own" do
      expect(build.message.body).to include("Starting a Feature Builder", "/system/claude)")

      described_class.update_from_mini!(build, { "status" => "failed", "error" => "git fetch failed" })
      expect(thread.messages.last.body).to include("/system/claude)")
    end
  end

  describe "a plan" do
    it "is recorded once, without a word in the thread" do
      allow(Familiar::CompanionDelivery).to receive(:deliver_plain).and_call_original
      build.update!(rc_url: "https://claude.ai/code/session_abc")

      described_class.update_from_mini!(build, { "planned_at" => Time.current.iso8601 })
      first = build.reload.planned_at
      travel(5.minutes) { described_class.update_from_mini!(build, { "planned_at" => Time.current.iso8601 }) }

      expect(Familiar::CompanionDelivery).not_to have_received(:deliver_plain)
      expect(build.reload.planned_at).to eq(first)
      expect(thread.messages.count).to eq(2)
    end

    def build_alerts
      BackgroundProcess.where(user: user).live.where("key LIKE 'builds:%'").pluck(:name)
    end

    it "moves a working build's alert from planning to building" do
      described_class.report_sessions!(machine: :mini, sessions: [
        { "build_id" => build.id, "kind" => "builder", "working" => true },
      ])
      expect(build_alerts).to eq(["Planning…"])

      described_class.update_from_mini!(build, { "planned_at" => Time.current.iso8601 })

      expect(build_alerts).to eq(["Building…"])
      expect(BackgroundProcess.live_find(user, described_class::CHIP_KEY)).to be_nil
    end

    it "says which one step an audit is on", :aggregate_failures do
      build.update!(kind: :audit)
      sessions = [{ "build_id" => build.id, "kind" => "builder", "working" => true }]
      alerts = -> {
        described_class.report_sessions!(machine: :mini, sessions: sessions)
        build_alerts
      }
      expect(alerts.call).to eq(["Auditing…"])

      build.update!(planned_at: Time.current)
      expect(alerts.call).to eq(["Building…"])

      build.update!(pr_url: "https://github.com/Rockster160/Portfolio/pull/1", pr_number: 1)
      expect(alerts.call).to eq(["Reviewing the PR…"])

      build.update!(landing_at: Time.current)
      expect(alerts.call).to eq(["Catching up…"])

      build.update!(merge_sha: "abc123")
      expect(alerts.call).to eq(["Shipping…"])
    end
  end

  describe "a quick session" do
    before {
      allow(Familiar::CompanionDelivery).to receive(:deliver_plain).and_call_original
      build.update!(kind: :quick, title: "Gate sound", status: :running)
    }

    it "says each answer word for word under its name, and isn't counted as waiting on anyone" do
      described_class.update_from_mini!(build, {
        "waiting_at" => Time.current.iso8601,
        "question"   => "It fired twice because the timer restarted.\n\n1. Want a script to clear it?",
      })

      reply = thread.messages.last
      expect(reply.body).to start_with(
        "**Gate sound**\nIt fired twice because the timer restarted.\n\n1. Want a script to clear it?\n[",
      )
      expect(reply.metadata).to include("feature_build_id" => build.id)
      expect(described_class.pending_count(user)).to eq(0)
      expect(described_class.asking(user)).to be_empty
      expect(described_class.replied_to(user, reply)).to eq(build)
    end

    it "says so when a turn ends with no answer, instead of saying the last one again" do
      described_class.update_from_mini!(build, { "waiting_at" => Time.current.iso8601, "question" => "Two." })
      described_class.update_from_mini!(build, { "waiting_at" => Time.current.iso8601 })

      expect(build.reload.question).to be_nil
      expect(thread.messages.last.body).to include("**Gate sound**\nFinished a turn, but no answer came back")
      expect(thread.messages.where("body LIKE ?", "%\nTwo.\n%").count).to eq(1)
    end

    it "posts each production script it sends as a card, tied to the session" do
      script = ProductionScripts.create!(
        user: user, feature_build: build, title: "Clear the gate timer", code: "puts 1",
        commit_sha: "abc1234", edited_by: :mini
      )

      described_class.script_sent!(script)

      card = thread.messages.last
      expect(card.metadata).to include(
        "kind"                 => "production_script",
        "production_script_id" => script.id,
        "feature_build_id"     => build.id,
      )
      expect(card.body).to include("Clear the gate timer", "/system/production_scripts/#{script.id}")
      expect(described_class.replied_to(user, card)).to eq(build)
    end

    it "posts a build's scripts too" do
      build.update!(kind: :feature)
      script = ProductionScripts.create!(
        user: user, feature_build: build, title: "Backfill", code: "puts 1",
        commit_sha: "abc1234", edited_by: :mini
      )

      expect { described_class.script_sent!(script) }.to change(Message, :count).by(1)
    end

    it "is closed with the reason it's given" do
      allow(MacAgent).to receive(:builder).and_return(true)

      described_class.cancel!(build, reason: "no reply in 6 hours.")

      expect(build.reload).to have_attributes(status: "finished", closed_reason: "no reply in 6 hours.")
    end
  end

  describe "a turn that ends waiting on the owner" do
    before { allow(Familiar::CompanionDelivery).to receive(:deliver_plain).and_call_original }

    it "pings the thread with the session's link each time" do
      build.update!(rc_url: "https://claude.ai/code/session_abc")

      described_class.update_from_mini!(build, { "waiting_at" => Time.current.iso8601 })
      described_class.update_from_mini!(build, { "waiting_at" => Time.current.iso8601 })

      expect(Familiar::CompanionDelivery).to have_received(:deliver_plain).twice.with(
        hash_including(push_title: "Waiting on you: dark mode"),
      )
      expect(thread.messages.last.body).to eq(
        "**dark mode**\nWaiting on you\n[Open it in Claude](https://claude.ai/code/session_abc)",
      )
    end

    it "still pings when the turn that ended had posted a plan" do
      now = Time.current.iso8601
      described_class.update_from_mini!(build, { "planned_at" => now, "waiting_at" => now })

      expect(Familiar::CompanionDelivery).to have_received(:deliver_plain).once
      expect(thread.messages.last.body).to include("\nWaiting on you\n")
    end

    it "says only the PR when the turn that ended opened it" do
      build.update!(status: :running)
      now = Time.current.iso8601
      described_class.update_from_mini!(build, {
        "pr_number"  => 42,
        "pr_url"     => "https://github.com/x/pull/42",
        "waiting_at" => now,
      })

      expect(Familiar::CompanionDelivery).to have_received(:deliver_plain).once
      expect(thread.messages.last.body).to include("\nReady for review\n")
    end

    it "says nothing for a build that's over" do
      build.update!(status: :finished)

      described_class.update_from_mini!(build, { "waiting_at" => Time.current.iso8601 })

      expect(Familiar::CompanionDelivery).not_to have_received(:deliver_plain)
    end
  end

  describe "a question a build stops on" do
    before { allow(Familiar::CompanionDelivery).to receive(:deliver_plain).and_call_original }

    def deliver(text)
      stub_request(:post, %r{/familiar/builder\z}).with(
        body: hash_including("action" => "message", "build_id" => build.id, "text" => text),
      ).to_return(status: 200, body: "{}")
    end

    it "is posted in full, saying a reply answers it" do
      described_class.update_from_mini!(build, {
        "waiting_at" => Time.current.iso8601,
        "question"   => "1. Dark by default?\n2. Follow the system setting?",
      })

      expect(thread.messages.last.body).to include(
        "**dark mode**\nAsking, reply to this to answer:\n1. Dark by default?\n2. Follow the system setting?\n",
      )
      expect(described_class.asking(user)).to eq([build])
    end

    it "links the PR when the build already has one" do
      build.update!(pr_number: 42, pr_url: "https://github.com/x/pull/42")

      described_class.update_from_mini!(build, { "waiting_at" => Time.current.iso8601, "question" => "Keep both?" })

      expect(thread.messages.last.body).to include("[PR #42](https://github.com/x/pull/42)")
    end

    it "goes to the session when a message about the build is replied to" do
      described_class.update_from_mini!(build, { "waiting_at" => Time.current.iso8601, "question" => "Dark by default?" })
      asked = thread.messages.last
      sent = deliver("yes, dark by default")
      allow(FamiliarDeliverWorker).to receive(:deliver_after_commit)

      reply = MessageIntake.call(
        user:         user,
        conversation: thread,
        body:         "yes, dark by default",
        metadata:     { source: "web" },
        reply_to:     asked.id,
      )

      expect(sent).to have_been_requested
      expect(reply.metadata["reply_to"]["id"]).to eq(asked.id)
      expect(build.reload.question).to be_nil
      expect(FamiliarDeliverWorker).not_to have_received(:deliver_after_commit)
    end

    it "takes a reply to the request itself, with no question open, as more to go on" do
      request = build.conversation.messages.find_by(direction: :outbound)
      sent = deliver("make it follow the system setting")

      reply = MessageIntake.call(
        user:         user,
        conversation: thread,
        body:         "make it follow the system setting",
        metadata:     { source: "web" },
        reply_to:     request.id,
      )

      expect(sent).to have_been_requested
      expect(reply.metadata["feature_build_id"]).to eq(build.id)
    end

    it "takes a reply to an earlier reply, and to the PR's message, the same way" do
      build.update!(pr_number: 42, pr_url: "https://github.com/x/pull/42")
      described_class.announce_pr!(build)
      ready = thread.messages.last
      first = deliver("and a toggle")
      second = deliver("on the settings page")

      earlier = MessageIntake.call(
        user: user, conversation: thread, body: "and a toggle", metadata: {}, reply_to: ready.id,
      )
      MessageIntake.call(
        user: user, conversation: thread, body: "on the settings page", metadata: {}, reply_to: earlier.id,
      )

      expect(first).to have_been_requested
      expect(second).to have_been_requested
    end

    it "says there's nothing to send it to once the build is finished, and the familiar isn't asked" do
      build.update!(status: :finished)
      allow(FamiliarDeliverWorker).to receive(:deliver_after_commit)

      MessageIntake.call(
        user:         user,
        conversation: thread,
        body:         "one more thing",
        metadata:     {},
        reply_to:     build.message_id,
      )

      expect(thread.messages.last.body).to eq(
        "**dark mode**\nFinished, so there's no session left to send that to",
      )
      expect(FamiliarDeliverWorker).not_to have_received(:deliver_after_commit)
    end

    it "carries the images on a reply, even one with no words" do
      described_class.update_from_mini!(build, { "waiting_at" => Time.current.iso8601, "question" => "Which layout?" })
      asked = thread.messages.last
      blob = ActiveStorage::Blob.create_and_upload!(
        io: StringIO.new("png"), filename: "layout.png", content_type: "image/png",
      )
      allow(DescribeImageWorker).to receive(:enqueue_for)
      sent = stub_request(:post, %r{/familiar/builder\z}).with { |request|
        payload = JSON.parse(request.body)
        payload["text"] == "" && payload["attachments"].to_a.map { |image| image["filename"] } == ["layout.png"]
      }.to_return(status: 200, body: "{}")

      MessageIntake.call(
        user:                  user,
        conversation:          thread,
        body:                  "",
        metadata:              {},
        reply_to:              asked.id,
        attachment_signed_ids: [blob.signed_id],
      )

      expect(sent).to have_been_requested
      expect(build.reload.question).to be_nil
    end

    it "says so in the thread when the Mini can't take the answer" do
      described_class.update_from_mini!(build, { "waiting_at" => Time.current.iso8601, "question" => "Dark by default?" })
      asked = thread.messages.last
      stub_request(:post, %r{/familiar/builder\z}).to_return(status: 502)

      MessageIntake.call(user: user, conversation: thread, body: "yes", metadata: {}, reply_to: asked.id)

      expect(thread.messages.last.body).to include("Couldn't reach the Mini", "**dark mode**")
      expect(build.reload.question).to eq("Dark by default?")
    end

    it "is no longer open once the build is working again" do
      build.update!(question: "Dark by default?", asked_at: Time.current)

      described_class.report_sessions!(machine: :mini, sessions: [
        { "build_id" => build.id, "kind" => "builder", "working" => true },
      ])

      expect(described_class.asking(user)).to be_empty
    end

    it "isn't open on a build that's over" do
      build.update!(question: "Dark by default?", asked_at: Time.current, status: :finished)

      expect(described_class.asking(user)).to be_empty
    end
  end

  describe "a build that closes itself" do
    before { allow(Familiar::CompanionDelivery).to receive(:deliver_plain).and_call_original }

    it "finishes it and tells the thread why, and a later report from the Mini doesn't say it again" do
      build.update!(status: :running, question: "Dark by default?", asked_at: Time.current)

      described_class.update_from_mini!(build, { "closed_reason" => "Master already has dark mode." })
      described_class.update_from_mini!(build, { "status" => "finished" })

      expect(build.reload).to be_status_finished
      expect(build.question).to be_nil
      expect(Familiar::CompanionDelivery).to have_received(:deliver_plain).once.with(
        hash_including(text: "**dark mode**\nClosed itself: Master already has dark mode."),
      )
      expect(build.message.reload.body).to eq("**dark mode**\nClosed itself")
      expect(described_class.pending(user).values.flatten).not_to include(build)
    end
  end

  describe "the production scripts a build sent" do
    before {
      allow(Familiar::CompanionDelivery).to receive(:deliver_plain).and_call_original
      build.update!(status: :running)
    }

    let!(:script) {
      ProductionScripts.create!(
        user:          user,
        feature_build: build,
        title:         "Add the dark mode task",
        code:          "puts :ok",
        commit_sha:    "abc1234",
        edited_by:     :mini,
      )
    }
    let(:link) { Rails.application.routes.url_helpers.system_production_script_url(script) }

    it "links each one under the PR it's ready for review in" do
      described_class.update_from_mini!(build, { "pr_number" => 42, "pr_url" => "https://github.com/x/pull/42" })

      expect(Familiar::CompanionDelivery).to have_received(:deliver_plain).with(
        hash_including(
          text: a_string_including(
            "**dark mode**\nReady for review, with 1 production script to approve\n",
            "[PR #42](https://github.com/x/pull/42) · ",
            ")\n📜 Script: [Add the dark mode task](#{link}) (waiting on approval)",
          ),
        ),
      )
    end

    it "links each one when the build closes itself, leaving out the skipped ones" do
      skipped = ProductionScripts.create!(
        user:          user,
        feature_build: build,
        title:         "Set aside",
        code:          "puts :no",
        commit_sha:    "abc1234",
        edited_by:     :mini,
      )
      ProductionScripts.skip!(skipped)

      described_class.update_from_mini!(build, { "closed_reason" => "Only needed a script." })

      expect(Familiar::CompanionDelivery).to have_received(:deliver_plain).with(
        hash_including(
          text: "**dark mode**\nClosed itself, with 1 production script to approve: Only needed a script.\n" \
                "📜 Script: [Add the dark mode task](#{link}) (waiting on approval)",
        ),
      )
    end

    it "rewrites the label after each link as the script moves along" do
      described_class.update_from_mini!(build, { "pr_number" => 42, "pr_url" => "https://github.com/x/pull/42" })
      ready = thread.messages.reload.find { |message| message.body.include?("Ready for review") }

      script.update!(status: :approved)
      expect(ready.reload.body).to include("[Add the dark mode task](#{link}) (approved, waiting for its deploy)")

      script.update!(status: :succeeded)
      expect(ready.reload.body).to include("[Add the dark mode task](#{link}) (ran)")
      expect(ready.body).not_to include("waiting on approval")
    end
  end

  describe "a build's card as it moves along" do
    let(:pr) { { "pr_number" => 42, "pr_url" => "https://github.com/Rockster160/Portfolio/pull/42" } }

    before { allow(MacAgent).to receive(:builder).and_return(true) }

    def card
      build.message.reload.body.lines.second.strip
    end

    def report(working)
      described_class.report_sessions!(machine: :mini, sessions: [
        { "build_id" => build.id, "kind" => "builder", "working" => working },
      ])
    end

    it "says it's planning, then building, then waiting on its owner" do
      build.update!(status: :running)
      report(true)
      expect(card).to eq("Planning on the Mini")

      described_class.update_from_mini!(build, { "planned_at" => Time.current.iso8601 })
      expect(card).to eq("Building on the Mini")

      report(false)
      expect(card).to eq("Waiting on you")
    end

    it "follows its PR through review, the queue, the merge and the deploy" do
      build.update!(status: :running)
      described_class.update_from_mini!(build, pr)
      expect(card).to eq("Ready for review")

      build.update!(approved_at: Time.current, landing_at: 1.hour.ago)
      expect(card).to eq("Merging")

      build.update!(landing_at: nil)
      expect(card).to eq("Approved, in line to merge")

      build.update!(merge_sha: "abc1234")
      described_class.finished!(build, merged: true)
      expect(card).to eq("Merged, deploying")

      build.update!(deployed_at: Time.current)
      expect(card).to eq("Shipped")
    end

    it "says a PR closed without merging" do
      build.update!(status: :running, **pr.symbolize_keys)
      described_class.finished!(build, merged: false)

      expect(card).to eq("PR closed without merging")
    end
  end

  describe "the merge queue" do
    let(:landed) { [] }

    before {
      allow(Familiar::CompanionDelivery).to receive(:deliver_plain).and_call_original
      allow(MacAgent).to receive(:builder) { |action, build_id:, **|
        landed << build_id if action == :land
        true
      }
      build.update!(status: :running)
      described_class.update_from_mini!(build, { "pr_number" => 42, "pr_url" => "https://github.com/x/pull/42" })
    }

    def approve_on_github(state="approved")
      described_class.github!(:pull_request_review, {
        "action"       => "submitted",
        "pull_request" => pull_request,
        "review"       => { "user" => { "login" => "Rockster160" }, "state" => state, "body" => "" },
      })
    end

    it "puts a PR in line when it opens, and hands it the merge when it's approved on GitHub" do
      expect(MergeQueue.builds(user)).to eq([build])

      expect(approve_on_github).to eq(:approved)

      expect(landed).to eq([build.id])
      expect(build.reload.landing_at).to be_present
    end

    it "takes it out of line when changes are asked for" do
      build.update!(approved_at: Time.current)

      approve_on_github("changes_requested")

      expect(build.reload.approved_at).to be_nil
    end

    it "gives the turn back, and wants approving again, when the merge stops on a question" do
      approve_on_github

      described_class.update_from_mini!(build, { "waiting_at" => Time.current.iso8601, "question" => "Keep both?" })

      expect(build.reload).to have_attributes(landing_at: nil, approved_at: nil)
      expect(thread.messages.last.body).to include("Asking, reply to this to answer:\nKeep both?")
    end

    it "tells the owner when landing needs another review, and moves the line on" do
      approve_on_github

      described_class.update_from_mini!(build, { "rereview" => "Reworked the cache key to fit master's." })

      expect(build.reload).to have_attributes(landing_at: nil, approved_at: nil)
      expect(thread.messages.last.body).to include(
        "**dark mode**\nNeeds another review: Reworked the cache key to fit master's.\n" \
        "[PR #42](https://github.com/x/pull/42) · ",
      )
    end

    it "waits for a merge to be deployed and answering before handing out the next turn" do
      following = FeatureBuild.create!(
        user:      user,
        title:     "Next",
        request:   "next",
        status:    :running,
        pr_number: 43,
        pr_url:    "https://github.com/x/pull/43",
      )
      MergeQueue.enqueue!(following)
      approve_on_github
      MergeQueue.approve!(following)
      live = false
      allow(ProductionScripts).to receive(:deployed?).with("abc1234") { live }
      allow(MergeQueue).to receive(:site_up?).and_return(true)

      described_class.github!(:pull_request, {
        "action"       => "closed",
        "pull_request" => pull_request.merge("merged" => true, "merge_commit_sha" => "abc1234"),
      })
      expect(MergeQueue.deployed!).to be(true)

      expect(build.reload).to have_attributes(status: "finished", merge_sha: "abc1234")
      expect(landed).to eq([build.id])

      live = true
      expect(MergeQueue.deployed!).to be(false)

      expect(build.reload.deployed_at).to be_present
      expect(landed).to eq([build.id, following.id])
    end
  end

  describe "a PR the Mini's report never reached" do
    let(:landed) { [] }

    before {
      allow(Familiar::CompanionDelivery).to receive(:deliver_plain).and_call_original
      allow(MacAgent).to receive(:builder) { |action, build_id:, **|
        landed << build_id if action == :land
        true
      }
      build.update!(status: :running)
    }

    it "is recorded from GitHub's approval of it, which then hands it the merge" do
      described_class.github!(:pull_request_review, {
        "action"       => "submitted",
        "pull_request" => pull_request.merge("html_url" => "https://github.com/x/pull/42"),
        "review"       => { "user" => { "login" => "Rockster160" }, "state" => "approved", "body" => "" },
      })

      expect(build.reload).to have_attributes(pr_number: 42, pr_url: "https://github.com/x/pull/42")
      expect(MergeQueue.builds(user)).to eq([build])
      expect(landed).to eq([build.id])
    end

    it "is recorded from any later event on it, and lands an approval already given" do
      build.update!(approved_at: Time.current)

      described_class.github!(:pull_request, {
        "action"       => "synchronize",
        "pull_request" => pull_request.merge("html_url" => "https://github.com/x/pull/42"),
      })

      expect(build.reload.pr_url).to eq("https://github.com/x/pull/42")
      expect(landed).to eq([build.id])
    end

    it "takes back an approval already given when it's recorded from a review asking for changes" do
      build.update!(approved_at: Time.current)

      said = described_class.github!(:pull_request_review, {
        "action"       => "submitted",
        "pull_request" => pull_request.merge("html_url" => "https://github.com/x/pull/42"),
        "review"       => {
          "user"  => { "login" => "Rockster160" },
          "state" => "changes_requested",
          "body"  => "Keep the text size per device.",
        },
      })

      expect(said).to eq(:queued)
      expect(build.reload).to have_attributes(pr_number: 42, approved_at: nil, landing_at: nil)
      expect(build.feedback.last["text"]).to eq("Changes requested: Keep the text size per device.")
      expect(landed).to be_empty
    end

    it "is left to the Mini once it has been recorded" do
      described_class.update_from_mini!(build, { "pr_number" => 42, "pr_url" => "https://github.com/x/pull/42" })

      described_class.github!(:pull_request, {
        "action"       => "synchronize",
        "pull_request" => pull_request(number: 99).merge("html_url" => "https://github.com/x/pull/99"),
      })

      expect(build.reload).to have_attributes(pr_number: 42, pr_url: "https://github.com/x/pull/42")
    end
  end

  describe "a build in another repo" do
    let(:parkour) { "Rockster160/ParkourUtah" }
    let(:repository) { { "full_name" => parkour } }
    let(:portfolio_build) {
      FeatureBuild.create!(
        user:      user,
        title:     "Same number",
        request:   "same number",
        status:    :running,
        pr_number: 42,
        pr_url:    "https://github.com/Rockster160/Portfolio/pull/42",
      )
    }

    before {
      allow(MacAgent).to receive(:builder).and_return(true)
      build.update!(status: :running, repo: parkour)
      described_class.update_from_mini!(build, { "pr_number" => 42, "pr_url" => "https://github.com/#{parkour}/pull/42" })
      MergeQueue.enqueue!(portfolio_build)
    }

    it "stays out of the merge queue, and shows the repo on its card and its PR" do
      expect(build.reload.queue_position).to be_nil
      expect(MergeQueue.builds(user)).to eq([portfolio_build])
      expect(build.status_line).to include("Ready for review", "[ParkourUtah PR #42]")
      expect(build.pr_markdown).to eq("[ParkourUtah PR #42](https://github.com/#{parkour}/pull/42)")
    end

    it "finds its PR by repo, though Portfolio has one with the same number" do
      said = described_class.github!(:issue_comment, {
        "action"     => "created",
        "repository" => repository,
        "issue"      => { "number" => 42, "pull_request" => {} },
        "comment"    => { "user" => { "login" => "Rockster160" }, "body" => "Warmer light" },
      })

      expect(said).to eq(:queued)
      expect(build.reload.feedback.pluck("text")).to eq(["Comment: Warmer light"])
      expect(portfolio_build.reload.feedback).to be_empty
    end

    it "is approved on GitHub without being handed the merge" do
      described_class.github!(:pull_request_review, {
        "action"       => "submitted",
        "repository"   => repository,
        "pull_request" => pull_request,
        "review"       => { "user" => { "login" => "Rockster160" }, "state" => "approved", "body" => "" },
      })

      expect(build.reload).to have_attributes(landing_at: nil, approved_at: be_present)
      expect(described_class.stage(build, nil)).to eq("approved")
    end

    it "waits to be pulled once merged, without holding up Portfolio's deploys" do
      described_class.github!(:pull_request, {
        "action"       => "closed",
        "repository"   => repository,
        "pull_request" => pull_request(merged: true).merge("merge_commit_sha" => "abc1234"),
      })

      expect(build.reload).to have_attributes(status: "finished", merge_sha: "abc1234")
      expect(FeatureBuild.to_pull).to eq([build])
      expect(MergeQueue.deploying(user)).to be_empty
      expect(described_class.stage(build, nil)).to eq("merged, to pull")

      expect { described_class.pulled!(parkour, ["abc1234"]) }.to change {
        described_class.pending_count(user)
      }.by(-1)

      expect(FeatureBuild.to_pull).to be_empty
      expect(described_class.stage(build.reload, nil)).to eq("finished")
    end

    # The steps live in the PR; the card is what gets read.
    it "says it still needs setting up when its PR lists steps for after the merge" do
      body = "Adds the class schedule.\n\n## After merging\n\n1. Add the calendar key\n"
      described_class.github!(:pull_request, {
        "action"       => "closed",
        "repository"   => repository,
        "pull_request" => pull_request(merged: true).merge(
          "merge_commit_sha" => "abc1234",
          "body"             => body,
        ),
      })
      described_class.pulled!(parkour, ["abc1234"])

      expect(build.reload.status_line).to include("Shipped - needs setup, see the PR")
    end

    it "says plainly that it shipped when its PR asks nothing more" do
      described_class.github!(:pull_request, {
        "action"       => "closed",
        "repository"   => repository,
        "pull_request" => pull_request(merged: true).merge(
          "merge_commit_sha" => "abc1234",
          "body"             => "Done.",
        ),
      })
      described_class.pulled!(parkour, ["abc1234"])

      expect(build.reload.status_line).to include("Shipped")
      expect(build.status_line).not_to include("needs setup")
    end

    it "leaves Portfolio's open PRs alone when its master moves" do
      allow(FeatureBuildSyncWorker).to receive(:perform_async)

      said = described_class.github!(:push, { "ref" => "refs/heads/master", "repository" => repository })

      expect(said).to eq(:ignored)
      expect(FeatureBuildSyncWorker).not_to have_received(:perform_async)
    end
  end

  describe "a build in a repo with a deploy of its own" do
    let(:hass) { "Rockster160/hass-config" }
    let(:repository) { { "full_name" => hass } }

    before {
      allow(MacAgent).to receive(:builder).and_return(true)
      allow(FeatureBuildDeployWorker).to receive(:perform_async)
      allow(Familiar::CompanionDelivery).to receive(:deliver_plain).and_call_original
      build.update!(status: :running, repo: hass)
      described_class.update_from_mini!(build, { "pr_number" => 42, "pr_url" => "https://github.com/#{hass}/pull/42" })
    }

    def merge!(labels: [])
      described_class.github!(:pull_request, {
        "action"       => "closed",
        "repository"   => repository,
        "pull_request" => pull_request(merged: true).merge(
          "merge_commit_sha" => "abc1234",
          "labels"           => labels.map { |name| { "name" => name } },
        ),
      })
    end

    it "is handed the merge once approved on GitHub" do
      described_class.github!(:pull_request_review, {
        "action"       => "submitted",
        "repository"   => repository,
        "pull_request" => pull_request,
        "review"       => { "user" => { "login" => "Rockster160" }, "state" => "approved", "body" => "" },
      })

      expect(MacAgent).to have_received(:builder).with(:land, build_id: build.id)
      expect(described_class.stage(build.reload, nil)).to eq("merging")
    end

    it "deploys from its merge, restarting when its PR is labeled for it, with nothing to pull", :aggregate_failures do
      merge!(labels: ["restart"])

      expect(FeatureBuildDeployWorker).to have_received(:perform_async).with(build.id, true)
      expect(FeatureBuild.to_pull).to be_empty
      expect(described_class.pending_count(user)).to eq(0)
      expect(build.reload.status_line).to include("Merged, deploying")
    end

    it "reloads rather than restarts when its PR isn't labeled" do
      merge!

      expect(FeatureBuildDeployWorker).to have_received(:perform_async).with(build.id, false)
    end

    it "says it shipped once the deploy is done" do
      allow(HassDeploy).to receive(:call)
      merge!
      FeatureBuildDeployWorker.new.perform(build.id, true)

      expect(HassDeploy).to have_received(:call).with(user, restart: true)
      expect(build.reload.status_line).to include("Shipped")
    end

    it "says in its thread why a deploy that failed didn't go live", :aggregate_failures do
      allow(HassDeploy).to receive(:call).and_raise(HassDeploy::Failed, "automation.reload answered 500")
      merge!
      FeatureBuildDeployWorker.new.perform(build.id, false)

      expect(build.reload.status_line).to include("Merged, but it didn't go live: automation.reload answered 500")
      expect(Familiar::CompanionDelivery).to have_received(:deliver_plain).with(
        hash_including(text: include("didn't go live"), push_title: "Didn't go live: #{build.full_title}"),
      )
    end
  end

  describe "a PR's title" do
    it "leaves the build's own name alone" do
      build.update!(title: "Open links in a new tab")

      opened = pull_request.merge("title" => "Open every Familiar link outside the app")
      said = described_class.github!(:pull_request, { "action" => "opened", "pull_request" => opened })

      expect(said).to eq(:ignored)
      expect(build.reload.title).to eq("Open links in a new tab")
    end
  end

  describe "master moving" do
    before { allow(FeatureBuildSyncWorker).to receive(:perform_async) }

    it "has the Mini check open PRs against it" do
      build.update!(pr_url: "https://github.com/x/pull/42", pr_number: 42)

      expect(described_class.github!(:push, { "ref" => "refs/heads/master" })).to eq(:syncing)
      expect(FeatureBuildSyncWorker).to have_received(:perform_async)
    end

    it "is left alone for other branches, and when no build has a PR open" do
      build

      expect(described_class.github!(:push, { "ref" => "refs/heads/master" })).to eq(:ignored)
      build.update!(pr_url: "https://github.com/x/pull/42", pr_number: 42)
      expect(described_class.github!(:push, { "ref" => "refs/heads/byte/9-other" })).to eq(:ignored)
      expect(FeatureBuildSyncWorker).not_to have_received(:perform_async)
    end
  end

  describe ".start_from_request!" do
    let(:primary) { user.conversations.create!(mode: :familiar, last_message_at: Time.current) }
    let(:feature_request) {
      FeatureRequest.create!(user: user, title: "Repeating timers", body: "Every 30 minutes, a 10 minute break.")
    }

    before do
      allow(FeatureBuildStartWorker).to receive(:perform_async)
      allow(Conversation).to receive(:for_self_initiated).with(user).and_return(primary)
    end

    it "hands the title, body and notes to a build that speaks in the primary thread" do
      build = described_class.start_from_request!(feature_request, user: user, notes: "Keep it in Arcana")

      expect(build.request).to eq("Repeating timers\n\nEvery 30 minutes, a 10 minute break.\n\nNotes: Keep it in Arcana")
      expect(build.title).to eq("Repeating timers")
      expect(build.feature_request).to eq(feature_request)
      expect(build.conversation).to eq(primary)
      expect(primary.messages.last.body).to include("Starting a Feature Builder", "Repeating timers")
      expect(feature_request.reload).to be_status_planned
      expect(FeatureBuildStartWorker).to have_received(:perform_async).with(build.id, nil)
    end

    it "leaves the notes out when there aren't any" do
      build = described_class.start_from_request!(feature_request, user: user, notes: "  ")

      expect(build.request).not_to include("Notes:")
    end

    it "doesn't start a second build while one is going, but does after one failed" do
      first = described_class.start_from_request!(feature_request, user: user)

      expect(described_class.start_from_request!(feature_request.reload, user: user)).to be_nil

      first.update!(status: :failed)
      expect(described_class.start_from_request!(feature_request.reload, user: user)).to be_present
    end

    it "doesn't build something shipped or declined" do
      feature_request.update!(status: :declined)

      expect(described_class.start_from_request!(feature_request, user: user)).to be_nil
    end

    it "marks the request shipped when the build's PR is merged, and not when it's closed" do
      merged = described_class.start_from_request!(feature_request, user: user)
      stub_request(:post, %r{/familiar/builder\z}).to_return(status: 200, body: "{}")
      merged_pr = { "number" => 42, "head" => { "ref" => "byte/#{merged.id}-x" }, "merged" => true }

      closed_request = FeatureRequest.create!(user: user, title: "Other thing", body: "Something else")
      closed = described_class.start_from_request!(closed_request, user: user)
      closed_pr = { "number" => 43, "head" => { "ref" => "feature-builder/#{closed.id}-y" }, "merged" => false }

      described_class.github!(:pull_request, { "action" => "closed", "pull_request" => merged_pr })
      described_class.github!(:pull_request, { "action" => "closed", "pull_request" => closed_pr })

      expect(feature_request.reload).to be_status_shipped
      expect(closed_request.reload).to be_status_planned
      expect(closed_request).to be_buildable
    end

    # The builder found it already live, so another build would only find the
    # same thing.
    it "marks the request shipped when its build closes itself" do
      build = described_class.start_from_request!(feature_request, user: user)

      described_class.update_from_mini!(build, { "closed_reason" => "Already live in Arcana." })

      expect(feature_request.reload).to be_status_shipped
      expect(feature_request).not_to be_buildable
    end
  end

  describe "builds waiting on the owner" do
    def alert(step)
      BackgroundProcess.live_find(user, BuildAlerts.key_for(step))
    end

    def make(**attributes)
      FeatureBuild.create!(user: user, title: "Thing", request: "thing", status: :running, **attributes)
    end

    it "counts PRs still open, and not a plan it's building from" do
      make(planned_at: 1.hour.ago)
      going   = make(planned_at: 1.hour.ago)
      pr      = make(planned_at: 1.hour.ago, pr_url: "https://github.com/x/pull/1", pr_number: 1)
      make
      make(planned_at: 1.hour.ago, pr_url: "https://github.com/x/pull/2", status: :finished)

      described_class.report_sessions!(machine: :mini, sessions: [
        { "build_id" => going.id, "kind" => "builder", "working" => true },
      ])

      pending = described_class.pending(user)
      expect(pending.keys).to contain_exactly(:prs, :questions)
      expect(pending[:prs]).to eq([pr])
      expect(pending[:questions]).to be_empty
      expect(alert(:review)).to have_attributes(name: "PR to review", state: "waiting")
      expect(alert(:review).links.first["url"]).to eq(pr.pr_url)
    end

    it "counts builds whose sessions are waiting on an answer, before their plan or after" do
      asking  = make
      stuck   = make(planned_at: 1.hour.ago)
      working = make
      make

      described_class.report_sessions!(machine: :mini, sessions: [
        { "build_id" => asking.id, "kind" => "builder", "working" => false },
        { "build_id" => stuck.id, "kind" => "builder", "working" => false },
        { "build_id" => working.id, "kind" => "builder", "working" => true },
      ])

      expect(described_class.pending(user)[:questions]).to contain_exactly(asking, stuck)
      expect(alert(:asking)).to have_attributes(name: "2 builds asking you", state: "waiting")
      expect(alert(:asking).links.first["url"]).to end_with("/system/claude")
    end

    it "leaves out of the count a build a handoff carries" do
      handed = make(pr_url: "https://github.com/x/pull/3", pr_number: 3)
      Handoff.create!(user: user, name: "handoff-1", title: "Agenda", sha: "abc", feature_build: handed)
      make(pr_url: "https://github.com/x/pull/4", pr_number: 4)

      expect(described_class.pending_count(user)).to eq(1)
    end

    it "is not raised by a plan, and is raised by the PR until it closes" do
      allow(Familiar::CompanionDelivery).to receive(:deliver_plain)
      described_class.update_from_mini!(build, { "planned_at" => Time.current.iso8601 })
      expect(alert(:review)).to be_nil

      described_class.update_from_mini!(build, { "pr_number" => 42, "pr_url" => "https://github.com/x/pull/42" })
      expect(alert(:review).name).to eq("PR to review")
      stub_request(:post, %r{/familiar/builder\z}).to_return(status: 200, body: "{}")
      described_class.github!(:pull_request, { "action" => "closed", "pull_request" => pull_request })

      expect(alert(:review)).to be_nil
    end
  end

  describe ".stage" do
    let(:build) { FeatureBuild.new(title: "Thing", request: "thing", status: :running) }

    it "says where a build has got to" do
      expect(described_class.stage(build, nil)).to eq("running")
      expect(described_class.stage(build, { "working" => false })).to eq("waiting on you")
      expect(described_class.stage(build, { "working" => true })).to eq("planning")
      build.planned_at = Time.current
      expect(described_class.stage(build, { "working" => true })).to eq("building")
      expect(described_class.stage(build, { "working" => false })).to eq("waiting on you")
      build.pr_url = "https://github.com/x/pull/1"
      expect(described_class.stage(build, nil)).to eq("PR open")
      expect(described_class.stage(build, { "working" => true })).to eq("working")
      build.approved_at = Time.current
      expect(described_class.stage(build, nil)).to eq("approved")
      build.held = true
      expect(described_class.stage(build, nil)).to eq("held")
      build.assign_attributes(held: false, landing_at: Time.current)
      expect(described_class.stage(build, { "working" => true })).to eq("merging")
      build.status = :finished
      expect(described_class.stage(build, nil)).to eq("finished")
    end
  end

  describe ".valid_signature?" do
    before { DataStorage[described_class::SECRET_KEY] = "shh" }

    it "takes GitHub's signature over the exact body" do
      signature = "sha256=#{OpenSSL::HMAC.hexdigest("SHA256", "shh", "{}")}"

      expect(described_class.valid_signature?("{}", signature)).to be(true)
      expect(described_class.valid_signature?("{ }", signature)).to be(false)
    end

    it "refuses everything when no secret has been set" do
      DataStorage[described_class::SECRET_KEY] = nil
      signature = "sha256=#{OpenSSL::HMAC.hexdigest("SHA256", "", "{}")}"

      expect(described_class.valid_signature?("{}", signature)).to be(false)
    end
  end

  describe ".github!" do
    def owner_comment(body, number: 42)
      described_class.github!(:issue_comment, {
        "action"  => "created",
        "issue"   => { "number" => number, "pull_request" => {} },
        "comment" => { "user" => { "login" => "Rockster160" }, "body" => body },
      })
    end

    it "holds the owner's line comment for the session" do
      outcome = described_class.github!(:pull_request_review_comment, {
        "action"       => "created",
        "pull_request" => pull_request,
        "comment"      => {
          "id"   => 7,
          "user" => { "login" => "Rockster160" },
          "path" => "app/models/user.rb",
          "line" => 12,
          "body" => "Use a symbol here",
        },
      })

      expect(outcome).to eq(:queued)
      expect(build.reload.feedback.last["text"]).to include("app/models/user.rb:12", "Use a symbol here")
      expect(FeatureBuilderFeedbackWorker).to have_received(:perform_in).with(anything, build.id)
    end

    it "puts 👀 on the owner's comment as it arrives, and keeps its ids for the session" do
      allow(FeatureBuildReactionWorker).to receive(:perform_async)

      described_class.github!(:pull_request_review_comment, {
        "action"       => "created",
        "pull_request" => pull_request,
        "comment"      => {
          "id"      => 7,
          "node_id" => "PRRC_seven",
          "user"    => { "login" => "Rockster160" },
          "path"    => "app/models/user.rb",
          "line"    => 12,
          "body"    => "Use a symbol here",
        },
      })

      subject = { "id" => 7, "node_id" => "PRRC_seven" }
      expect(FeatureBuildReactionWorker).to have_received(:perform_async).with(build.id, [subject], "eyes")
      expect(build.reload.feedback.last).to include("subject" => subject)
      expect(build.feedback.last["text"]).to include("(comment 7)")
    end

    it "leaves a comment nothing will act on without a reaction" do
      allow(FeatureBuildReactionWorker).to receive(:perform_async)
      allow(MergeQueue).to receive(:approve!)
      build.update!(pr_number: 42)

      described_class.github!(:pull_request_review, {
        "action"       => "submitted",
        "pull_request" => pull_request,
        "review"       => {
          "id"      => 3,
          "node_id" => "PRR_three",
          "user"    => { "login" => "Rockster160" },
          "state"   => "approved",
          "body"    => "",
        },
      })
      build.update!(status: :finished)
      outcome = described_class.github!(:issue_comment, {
        "action"  => "created",
        "issue"   => { "number" => 42, "pull_request" => {} },
        "comment" => {
          "id"      => 9,
          "node_id" => "IC_nine",
          "user"    => { "login" => "Rockster160" },
          "body"    => "And this?",
        },
      })

      expect(outcome).to eq(:ignored)
      expect(FeatureBuildReactionWorker).not_to have_received(:perform_async)
    end

    it "finds a PR comment's build by its PR number, and says nothing in the thread" do
      build.update!(pr_number: 42)

      expect { owner_comment("One more thing") }.not_to(change { thread.messages.count })
      expect(build.reload.feedback.last["text"]).to include("One more thing")
    end

    it "ignores ByteSlime answering on its own PR" do
      build.update!(pr_number: 42)

      outcome = described_class.github!(:issue_comment, {
        "action"  => "created",
        "issue"   => { "number" => 42, "pull_request" => {} },
        "comment" => { "user" => { "login" => "ByteSlime" }, "body" => "Done." },
      })

      expect(outcome).to eq(:ignored)
      expect(build.reload.feedback).to be_empty
    end

    it "leaves PRs that aren't a build's alone" do
      outcome = described_class.github!(:pull_request_review, {
        "action"       => "submitted",
        "pull_request" => pull_request(ref: "some-feature", number: 9),
        "review"       => { "user" => { "login" => "Rockster160" }, "state" => "commented", "body" => "Hm" },
      })

      expect(outcome).to eq(:unknown)
    end

    it "passes a review on only when it has words or asks for changes" do
      review = ->(state, body) {
        described_class.github!(:pull_request_review, {
          "action"       => "submitted",
          "pull_request" => pull_request,
          "review"       => { "user" => { "login" => "Rockster160" }, "state" => state, "body" => body },
        })
      }

      expect(review.call("commented", "")).to eq(:ignored)
      expect(review.call("changes_requested", "")).to eq(:queued)
      expect(build.reload.feedback.last["text"]).to include("Changes requested")
    end

    it "ends the build on the Mini when its PR is merged" do
      finish = stub_request(:post, %r{/familiar/builder\z}).with(
        body: hash_including("action" => "finish", "build_id" => build.id, "merged" => true),
      ).to_return(status: 200, body: "{}")

      outcome = described_class.github!(:pull_request, {
        "action"       => "closed",
        "pull_request" => pull_request(merged: true),
      })

      expect(outcome).to eq(:finished)
      expect(finish).to have_been_requested
      expect(build.reload).to be_status_finished
    end

    it "keeps the build open and asks the Mini again later when it can't be told" do
      allow(FeatureBuildFinishWorker).to receive(:perform_in)

      outcome = described_class.github!(:pull_request, {
        "action"       => "closed",
        "pull_request" => pull_request(merged: true),
      })

      expect(outcome).to eq(:mini_unreachable)
      expect(build.reload).not_to be_status_finished
      expect(FeatureBuildFinishWorker).to have_received(:perform_in).with(anything, build.id, true)
    end
  end

  describe ".gather" do
    def comment(text, at:)
      travel_to(at) { described_class.feedback!(build, text) }
    end

    it "puts everything waiting into one prompt" do
      comment("First", at: 2.minutes.ago)
      comment("Second", at: 1.minute.ago)

      expect(described_class.gather(build.reload)).to include("- First", "- Second")
    end

    it "waits while the newest comment is still inside its quiet window" do
      comment("Just now", at: Time.current)

      expect(described_class.gather(build.reload)).to be_nil
    end
  end

  describe "the Mini's sessions" do
    let(:audit) { user.conversations.create!(name: DailyAudit::NAME, mode: :claude) }

    def chip
      BackgroundProcess.live_find(user, described_class::CHIP_KEY)
    end

    def report(*sessions)
      described_class.report_sessions!(machine: :mini, sessions: sessions)
    end

    def building
      BackgroundProcess.live_find(user, BuildAlerts.key_for(:building))
    end

    it "says what one working session is doing, and leaves builders to the build alerts" do
      report({ "conversation_id" => audit.id, "kind" => "turn", "working" => true })
      expect(chip.name).to eq("Auditing…")

      report({ "build_id" => 1, "kind" => "builder", "working" => true })
      expect(chip).to be_nil
      expect(building).to have_attributes(name: "Building…", state: "running")
    end

    it "counts several Claude sessions, apart from the builders" do
      other = user.conversations.create!(mode: :claude)
      report(
        { "build_id" => 1, "kind" => "builder", "working" => true },
        { "build_id" => 2, "kind" => "builder", "working" => true },
        { "conversation_id" => audit.id, "kind" => "turn", "working" => true },
        { "conversation_id" => other.id, "kind" => "turn", "working" => true },
      )

      expect(chip.name).to eq("2x Claude running")
      expect(building.name).to eq("2 building")
    end

    it "never puts the questions session on the chip" do
      report({ "kind" => "questions", "working" => true })
      expect(chip).to be_nil
    end

    it "leaves a build that's waiting on an answer off the chip" do
      report({ "build_id" => 1, "kind" => "builder", "working" => false })

      expect(chip).to be_nil
      expect(described_class.sessions.length).to eq(1)
    end

    it "clears the chip when nothing is left" do
      report({ "conversation_id" => audit.id, "kind" => "turn", "working" => true })
      report

      expect(chip).to be_nil
    end

    it "stops believing a report the Mini never followed up" do
      travel_to(10.minutes.ago) {
        report({ "conversation_id" => audit.id, "kind" => "turn", "working" => true })
      }

      expect(described_class.sessions).to be_empty
    end
  end

  describe "the pet's looks while builds are going" do
    def look(state)
      Omen.open_for(user, described_class::LOOKS.dig(state, :key))
    end

    def report(**session)
      described_class.report_sessions!(machine: :mini, sessions: [
        { "build_id" => build.id, "kind" => "builder", **session.stringify_keys },
      ])
    end

    def running!
      build.update!(status: :running)
    end

    before { thread }

    it "is at the laptop from the moment a build is asked for" do
      expect(build).to be_status_starting
      expect(look(:building)).to be_present
      expect(look(:building).expression).to eq("working")
    end

    it "keeps working until the Mini's report says otherwise" do
      report(working: true)
      running!
      described_class.refresh_needs_you!(user)

      expect(look(:building)).to be_present
    end

    it "lets go of it when the Mini couldn't start the build" do
      build
      allow(MacAgent).to receive(:builder).and_return(false)
      allow(FeatureBuilder::BranchName).to receive(:for).and_return("byte/1-dark-mode")
      allow(FeatureBuilder::Repos).to receive(:for).and_return(FeatureBuilder::Repos::PORTFOLIO)
      FeatureBuildStartWorker.new.perform(build.id)

      expect(look(:building)).to be_nil
    end

    it "holds the working face, low, while a builder is working" do
      running!
      report(working: true)

      expect(look(:building).face_for(:byte)).to eq("working")
      expect(look(:building).strength).to eq(20)
      expect(look(:building).strength).to be < Familiar::FaceStrength::MOOD
      expect(look(:building).groups).to be_blank
    end

    it "lets go once the build stops working" do
      running!
      report(working: true)
      report(working: false)

      expect(look(:building)).to be_nil
    end

    it "lets go once the build leaves the report" do
      running!
      report(working: true)
      described_class.report_sessions!(machine: :mini, sessions: [])

      expect(look(:building)).to be_nil
    end

    it "sends nothing new when the report hasn't changed" do
      running!
      report(working: true)
      allow(Familiar::Omens).to receive(:broadcast_outstanding!)

      report(working: true)

      expect(Familiar::Omens).not_to have_received(:broadcast_outstanding!)
    end

    it "isn't worn for a Claude session that isn't a build" do
      build.update!(status: :finished)
      described_class.report_sessions!(machine: :mini, sessions: [
        { "conversation_id" => thread.id, "kind" => "claude", "working" => true },
        { "kind" => "questions", "working" => true },
      ])

      expect(Omen.status_open.where(user: user, key: described_class::LOOK_KEYS)).to be_empty
    end

    it "thinks, a little stronger than working, while a build is asking something" do
      running!
      report(working: false)

      expect(look(:asking).expression).to eq("thinking")
      expect(look(:asking).strength).to be > described_class::LOOKS.dig(:building, :strength)
      expect(look(:asking).strength).to be < Familiar::FaceStrength::MOOD
    end

    it "stops thinking once the question is answered" do
      running!
      report(working: false)
      build.update!(question: "1. Which one?", asked_at: Time.current)
      allow(MacAgent).to receive(:builder).and_return(true)

      described_class.answer!(build, "the first")
      report(working: true)

      expect(look(:asking)).to be_nil
      expect(look(:building)).to be_present
    end

    it "looks pleased, weaker than the others, while a PR waits on a review" do
      running!
      build.update!(pr_url: "https://github.com/x/pull/42", pr_number: 42)
      report(working: false)

      expect(look(:reviewed).expression).to eq("accomplished")
      expect(look(:reviewed).face_for(:byte)).to eq("thumbs_up")
      expect(look(:reviewed).strength).to be < described_class::LOOKS.dig(:building, :strength)
      expect(look(:asking)).to be_nil
    end

    it "lets the PR go once it's approved, and once it's finished" do
      running!
      build.update!(pr_url: "https://github.com/x/pull/42", pr_number: 42)
      report(working: false)

      MergeQueue.approve!(build)
      expect(look(:reviewed)).to be_nil

      MergeQueue.unapprove!(build)
      expect(look(:reviewed)).to be_present

      described_class.finished!(build, merged: true)
      expect(look(:reviewed)).to be_nil
    end
  end

  describe "a build carrying on from a /q" do
    let(:quick) {
      allow(FeatureBuildStartWorker).to receive(:perform_async)
      FeatureBuilder::Quick.start!(user: user, conversation: thread, text: "start a workout at Lowes")
      FeatureBuild.last.tap { |built| built.update!(status: :running, title: "Automatic workout start reminder") }
    }

    before { allow(Familiar::CompanionDelivery).to receive(:notify) }

    def hand_over
      described_class.launch!(
        user: user, conversation: thread, request: "Change spell 49", title: "Workout auto-start", parent: quick,
      )
    end

    it "takes over the /q's card rather than posting one of its own, under the /q's name" do
      quick
      child = nil
      expect { child = hand_over }.not_to change(Message, :count)

      card = quick.message.reload
      expect(child.message).to eq(card)
      expect(card.body).to start_with("**Automatic workout start reminder**\nStarting a Feature Builder")
      expect(card.metadata["feature_build_id"]).to eq(child.id)
      expect(described_class.replied_to(user, card)).to eq(child)
    end

    it "says why it closed once, on the /q's card" do
      quick
      child = hand_over

      described_class.update_from_mini!(child, { "closed_reason" => "No code needed: sent script #10." })

      bodies = thread.messages.order(:id).map(&:body)
      expect(bodies.count { |body| body.include?("No code needed") }).to eq(1)
      expect(quick.message.reload.body).to eq("**Automatic workout start reminder**\nClosed itself")
      expect(bodies.last).to start_with("**Automatic workout start reminder**\nClosed itself: No code needed")
    end

    it "keeps the card on the newest session when the /q itself is repainted" do
      quick
      child = hand_over
      described_class.repaint!(quick)

      expect(quick.message.reload.body).to eq(child.status_line)
    end
  end

  describe "a brief quoting another session's link" do
    it "is given to the new session without it, so the Mini can't take it for the new one's own" do
      allow(FeatureBuildStartWorker).to receive(:perform_async)
      brief = "- [11450] Ready for review [Open it in Claude](https://claude.ai/code/session_01Gqbdx2aP8r)"

      built = described_class.launch!(user: user, conversation: thread, request: brief, title: "Lowes")

      expect(built.request).not_to include("claude.ai/code/session_")
      expect(built.request).to include("[Open it in Claude]((session link))")
    end
  end

  describe "a reply to a production script's card" do
    let(:script) {
      ProductionScripts.create!(
        user: user, feature_build: build, title: "Lowes key", code: "puts 1", commit_sha: "abc1234", edited_by: :mini,
      )
    }

    before { allow(Familiar::CompanionDelivery).to receive(:notify) }

    def reply_to(card, words)
      MessageIntake.call(
        user: user, conversation: thread, body: words, metadata: {}, reply_to: card.id,
      )
    end

    it "reaches the open session that wrote it, told which script it's about" do
      build.update!(status: :running)
      card = ProductionScripts::Card.post!(script)
      sent = stub_request(:post, %r{/familiar/builder\z}).with { |request|
        body = JSON.parse(request.body)
        body["build_id"] == build.id && body["text"].start_with?("About production script ##{script.id}, \"Lowes key\"") &&
          body["text"].include?("print WROTE instead")
      }.to_return(status: 200, body: "{}")

      reply_to(card, "print WROTE instead")

      expect(sent).to have_been_requested
    end

    it "opens a new session on the same card when the one that wrote it has closed, handed the script" do
      build.update!(status: :finished, closed_reason: "No code needed.", closed_itself: true)
      card = ProductionScripts::Card.post!(script)

      reply = reply_to(card, "print WROTE instead")

      resumed = FeatureBuild.last
      expect(resumed).to have_attributes(kind: "quick", parent: build)
      expect(resumed.request).to include("print WROTE instead", "production script ##{script.id}", "puts 1")
      expect(reply.reload.metadata["feature_build_id"]).to eq(resumed.id)
      expect(build.message.reload.body).to start_with("**dark mode**\nStarting a quick session")
    end

    it "replaces the script with what the new session sends under the same title" do
      build.update!(status: :finished)
      first_card = ProductionScripts::Card.post!(script)
      resumed = described_class.launch!(
        user: user, conversation: thread, request: "fix it", title: "dark mode", kind: :quick, parent: build,
      )

      expect(described_class.replaced_script(resumed, "Lowes key")).to eq(script)
      expect(described_class.replaced_script(resumed, "Something else")).to be_nil
      expect(described_class.replaced_script(build, "Lowes key")).to be_nil

      ProductionScripts.edit!(script, code: "puts 2", edited_by: :mini)
      described_class.script_sent!(script, updated: true)
      expect(first_card.reload.metadata["superseded"]).to be(true)
    end
  end
end

require "rails_helper"

RSpec.describe ProductionScripts do
  let(:user) { User.me }
  let(:head) { "a" * 40 }
  let(:unknown) { "0" * 40 }
  let(:script) {
    described_class.create!(user: user, title: "Fix it", code: "puts 1", commit_sha: head, edited_by: :mini)
  }

  # Asking git costs a subprocess per save, so everything but `.deployed?`
  # itself treats `head` as the only live commit.
  before {
    allow(ProductionScriptRunWorker).to receive(:perform_async)
    allow(described_class).to receive(:deployed?) { |sha| sha == head }
  }

  describe ".deployed?" do
    before { allow(described_class).to receive(:deployed?).and_call_original }

    it "knows a commit that is part of what's running from one that isn't" do
      expect(described_class.deployed?(`git -C #{Rails.root} rev-parse HEAD`.strip)).to be(true)
      expect(described_class.deployed?(unknown)).to be(false)
      expect(described_class.deployed?("not a sha")).to be(false)
    end
  end

  describe ".approve!" do
    it "runs it now when its commit is already deployed" do
      described_class.approve!(script, by: user)

      expect(script.reload).to be_status_approved
      expect(ProductionScriptRunWorker).to have_received(:perform_async).with(script.id)
    end

    it "holds it for the deploy that brings its commit in" do
      script.update!(commit_sha: unknown)

      described_class.approve!(script, by: user)

      expect(script.reload).to be_status_approved
      expect(ProductionScriptRunWorker).not_to have_received(:perform_async)
    end

    it "takes approval from the owner only" do
      expect { described_class.approve!(script, by: FactoryBot.create(:user)) }.to raise_error(ArgumentError)
      expect(script.reload).to be_status_pending
    end
  end

  describe ".run_deployed!" do
    it "runs the approved scripts the deploy brought in, and leaves the rest" do
      waiting = described_class.create!(user: user, title: "Later", code: "1", commit_sha: unknown, edited_by: :mini)
      [script, waiting].each { |each_script| each_script.update!(status: :approved) }
      unapproved = described_class.create!(user: user, title: "No", code: "1", commit_sha: head, edited_by: :mini)

      described_class.run_deployed!

      expect(ProductionScriptRunWorker).to have_received(:perform_async).with(script.id).once
      expect(ProductionScriptRunWorker).not_to have_received(:perform_async).with(waiting.id)
      expect(ProductionScriptRunWorker).not_to have_received(:perform_async).with(unapproved.id)
    end
  end

  describe "the hero chip" do
    def chip = BackgroundProcess.live_find(user, described_class::CHIP_KEY)

    it "counts the scripts whose commit is live and only need approving" do
      script
      described_class.create!(user: user, title: "Later", code: "1", commit_sha: unknown, edited_by: :mini)
      expect(chip.name).to eq("1 script to approve")
      expect(chip.links.first["url"]).to end_with("/system/production_scripts")

      described_class.create!(user: user, title: "Also", code: "2", commit_sha: head, edited_by: :mini)
      expect(chip.name).to eq("2 scripts to approve")
    end

    it "goes once nothing is left waiting on approval" do
      described_class.approve!(script, by: user)

      expect(chip).to be_nil
    end

    it "picks up a script after the deploy that brings its commit in" do
      waiting = described_class.create!(user: user, title: "Later", code: "1", commit_sha: unknown, edited_by: :mini)
      expect(chip).to be_nil

      allow(described_class).to receive(:deployed?).and_return(true)
      ProductionScriptsDeployedWorker.new.perform

      expect(chip.name).to eq("1 script to approve")
      described_class.skip!(waiting)
      expect(chip).to be_nil
    end
  end

  describe ".run!" do
    def finishing(output, success)
      allow(Open3).to receive(:capture2e).and_return([output, instance_double(Process::Status, success?: success, signaled?: false, exitstatus: success ? 0 : 1)])
    end

    it "runs an approved script once and keeps what it printed" do
      script.update!(status: :approved)
      finishing("WROTE thing\n", true)

      described_class.run!(script)
      described_class.run!(script)

      expect(Open3).to have_received(:capture2e).once
      expect(script.reload).to be_status_succeeded
      expect(script.output).to eq("WROTE thing\n")
      expect(script.exit_status).to eq(0)
    end

    it "records a script that fails, with what it said" do
      script.update!(status: :approved)
      finishing("RuntimeError: nope\n", false)

      described_class.run!(script)

      expect(script.reload).to be_status_failed
      expect(script.output).to include("nope")
    end

    def stopped_by(signal)
      pid = Process.spawn("sleep 10")
      Process.kill(signal, pid)
      Process.wait2(pid).last
    end

    it "runs a script again after the restart that stopped it part way" do
      script.update!(status: :approved, approved_at: 1.minute.ago)
      allow(Open3).to receive(:capture2e).and_return(["", stopped_by(:TERM)])

      described_class.run!(script)

      expect(script.reload).to be_status_approved
      expect(script.approved_at).to be_present
      expect(script.output).to include("restart")

      described_class.run_deployed!
      expect(ProductionScriptRunWorker).to have_received(:perform_async).with(script.id)
    end

    it "says which signal stopped a script that was killed" do
      script.update!(status: :approved)
      allow(Open3).to receive(:capture2e).and_return(["", stopped_by(:KILL)])

      described_class.run!(script)

      expect(script.reload).to be_status_failed
      expect(script.output).to include("SIGKILL")
    end

    it "never runs one that isn't approved" do
      allow(Open3).to receive(:capture2e)

      described_class.run!(script)

      expect(Open3).not_to have_received(:capture2e)
      expect(script.reload).to be_status_pending
    end
  end

  describe "editing" do
    it "takes the approval away, whoever edits it" do
      script.update!(status: :approved, approved_at: Time.current)

      described_class.edit!(script, code: "puts 2", edited_by: :owner)

      expect(script.reload).to be_status_pending
      expect(script.approved_at).to be_nil
      expect(script.edited_by).to eq("owner")
    end

    it "leaves a skipped script skipped" do
      script.update!(status: :skipped)

      described_class.edit!(script, code: "puts 2", edited_by: :mini)

      expect(script.reload).to be_status_skipped
    end

    it "refuses a change while it's running" do
      script.update!(status: :running)

      expect { described_class.edit!(script, code: "puts 2", edited_by: :mini) }.to raise_error(ActiveRecord::RecordInvalid)
    end
  end
end

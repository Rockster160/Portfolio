require "rails_helper"

RSpec.describe DailyAuditWorker do
  let(:user) { User.me }

  before do
    allow(Rails.env).to receive(:production?).and_return(true)
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(MacAgent).to receive(:reset_claude_session).and_return(true)
    allow(FamiliarDeliverWorker).to receive(:perform_async)
  end

  it "runs the audit, posting its prompt into the thread" do
    expect(DailyAudit).to receive(:run!).with(user).and_call_original

    expect { described_class.new.perform }.to change { DailyAudit.conversation(user).messages.count }.by(1)
  end

  # Ordinarily enqueued by the briefing turn; the cron entry is the backstop for
  # a day that never had one. Either way `already_ran?` is what stops a second
  # report, so the same worker running twice has to be harmless.
  it "posts nothing on a second run the same day" do
    described_class.new.perform

    counted = -> { DailyAudit.conversation(user).messages.count }

    expect { described_class.new.perform }.not_to change(counted, :call)
  end

  # The dev box runs the same cron schedule against its own database, where
  # `already_ran?` sees nothing, and the Mac reports into the PRODUCTION thread.
  context "when it is not production" do
    before { allow(Rails.env).to receive(:production?).and_return(false) }

    it "does not run the audit or post anything" do
      expect(DailyAudit).not_to receive(:run!)
      counted = -> { DailyAudit.conversation(user).messages.count }

      expect { described_class.new.perform }.not_to change(counted, :call)
    end
  end

  # The by-hand path goes straight to DailyAudit and is how a run gets
  # kicked from a console; only the SCHEDULED path is what fires twice.
  it "leaves kick! usable outside production" do
    allow(Rails.env).to receive(:production?).and_return(false)

    counted = -> { DailyAudit.conversation(user).messages.count }

    expect { DailyAudit.kick!(user) }.to change(counted, :call).by(1)
  end
end

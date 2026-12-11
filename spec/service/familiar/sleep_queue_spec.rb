require "rails_helper"

# Queue-while-sleeping: a Familiar turn sent during a usage-cap sleep is held
# (state :queued), cancellable, and drained in order when Familiar wakes.
RSpec.describe "Familiar sleep queue", type: :model do
  let(:user) { User.me }
  # Eager: SleepGuard fans out only across familiar conversations that already
  # exist, so the thread must be present before sleep_until! runs.
  let!(:conversation) { user.conversations.create!(name: :Familiar, mode: :familiar) }

  def http_ok
    Net::HTTPOK.new("1.1", "200", "OK")
  end

  before do
    allow(FamiliarWakeWorker).to receive(:perform_at)
    allow(FamiliarWakeWorker).to receive(:perform_async)
    allow(MonitorChannel).to receive(:broadcast_to)
  end

  describe "waking + draining" do
    it "clears sleep and delivers every queued turn oldest-first" do
      Familiar::SleepGuard.sleep_until!(user, 1.hour.from_now)
      first  = conversation.messages.create!(user: user, direction: :outbound, body: "one", state: :queued)
      second = conversation.messages.create!(user: user, direction: :outbound, body: "two", state: :queued)

      # Force the wake window into the past, then run the worker.
      conversation.update_column(:familiar_sleep_until, 1.minute.ago)
      delivered = []
      allow(Familiar::Oracle::Turn).to receive(:run!) { |m| delivered << m.body; true }
      allow(Familiar::Compactor).to receive(:should_compact?).and_return(false)

      FamiliarWakeWorker.new.perform(user.id)

      expect(conversation.reload.familiar_sleep_until).to be_nil
      expect(delivered).to eq(%w[one two])
      expect(first.reload).to be_sent
      expect(second.reload).to be_sent
    end

    it "no-ops if the user is still asleep (window extended)" do
      Familiar::SleepGuard.sleep_until!(user, 1.hour.from_now)
      conversation.messages.create!(user: user, direction: :outbound, body: "held", state: :queued)

      expect(MacAgent).not_to receive(:deliver)
      FamiliarWakeWorker.new.perform(user.id)
    end
  end

  describe "maybe_wake!" do
    it "kicks the wake worker once the window has passed" do
      conversation.update_column(:familiar_sleep_until, 1.minute.ago)
      expect(FamiliarWakeWorker).to receive(:perform_async).with(user.id)
      Familiar::SleepGuard.maybe_wake!(user)
    end

    it "leaves a still-asleep user alone" do
      conversation.update_column(:familiar_sleep_until, 1.hour.from_now)
      expect(FamiliarWakeWorker).not_to receive(:perform_async)
      Familiar::SleepGuard.maybe_wake!(user)
    end
  end
end

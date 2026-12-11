require "rails_helper"

RSpec.describe Familiar::TurnDispatcher do
  let(:user) { User.me }
  let!(:convo) { user.conversations.create!(mode: :familiar, name: "Familiar") }
  let(:message) {
    convo.messages.create!(user: user, direction: :outbound, state: :pending, body: "hi")
  }

  before do
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(Familiar::Compactor).to receive(:should_compact?).and_return(nil)
    allow(Familiar::Oracle::Turn).to receive(:run!).and_return(true)
  end

  it "marks the inbound message sent and runs the turn" do
    expect(described_class.deliver!(message)).to be(true)

    expect(message.reload).to be_sent
    expect(Familiar::Oracle::Turn).to have_received(:run!).with(message)
  end

  it "compacts first when the conversation has grown enough" do
    allow(Familiar::Compactor).to receive(:should_compact?).and_return(:hard)
    allow(Familiar::Compactor).to receive(:compact!)

    described_class.deliver!(message)

    expect(Familiar::Compactor).to have_received(:compact!).with(convo).ordered
    expect(Familiar::Oracle::Turn).to have_received(:run!).ordered
  end

  describe "settling held ideas" do
    before { allow(FamiliarIdeaSettleWorker).to receive(:perform_async) }

    # The end of a turn is the only place a topic change is visible: the reply
    # that answered the new subject has to exist before it reads as one.
    it "queues a settle after the turn, for the case where they've moved on" do
      described_class.deliver!(message)

      expect(FamiliarIdeaSettleWorker).to have_received(:perform_async).with(convo.id, false)
    end

    it "queues one that skips the check when a compaction has just truncated history" do
      allow(Familiar::Compactor).to receive(:should_compact?).and_return(:hard)
      allow(Familiar::Compactor).to receive(:compact!).and_return("a recap")

      described_class.deliver!(message)

      expect(FamiliarIdeaSettleWorker).to have_received(:perform_async).with(convo.id, true)
    end

    it "doesn't when the compaction failed and nothing was truncated" do
      allow(Familiar::Compactor).to receive(:should_compact?).and_return(:hard)
      allow(Familiar::Compactor).to receive(:compact!).and_return(nil)

      described_class.deliver!(message)

      expect(FamiliarIdeaSettleWorker).not_to have_received(:perform_async).with(convo.id, true)
    end

    it "never lets a queueing failure cost them their reply" do
      allow(FamiliarIdeaSettleWorker).to receive(:perform_async).and_raise(Redis::CannotConnectError)

      expect(described_class.deliver!(message)).to be(true)
      expect(message.reload).to be_sent
    end
  end

  it "marks the message failed when the turn blows up" do
    allow(Familiar::Oracle::Turn).to receive(:run!).and_raise("boom")

    expect(described_class.deliver!(message)).to be(false)
    expect(message.reload).to be_failed
  end

  describe "per-conversation serialization" do
    # The Mac used to serialize turns with a per-conversation mutex. Familiar now
    # runs in Rails with one Sidekiq job per turn, so the dispatcher has to
    # re-establish it — otherwise a follow-up turn seeded by check_weather (or a
    # person double-sending) builds history while the first turn is mid-reply.
    it "holds a per-conversation advisory lock while the turn runs, and releases it after", :aggregate_failures do
      held = nil
      allow(Familiar::Oracle::Turn).to receive(:run!) {
        held = Conversation.advisory_lock_exists?(described_class.lock_name(convo))
        true
      }

      described_class.deliver!(message)

      expect(held).to be(true)
      expect(Conversation.advisory_lock_exists?(described_class.lock_name(convo))).to be(false)
    end

    it "releases the lock even when the turn raises" do
      allow(Familiar::Oracle::Turn).to receive(:run!).and_raise("boom")

      described_class.deliver!(message)

      expect(Conversation.advisory_lock_exists?(described_class.lock_name(convo))).to be(false)
    end

    it "keys the lock per conversation so two threads never block each other" do
      other = user.conversations.create!(mode: :familiar, name: "Other")

      expect(described_class.lock_name(convo)).not_to eq(described_class.lock_name(other))
    end

    it "still runs the turn if the lock cannot be acquired, rather than dropping it" do
      # A wedged holder must not cost the person their reply.
      allow(Conversation).to receive(:with_advisory_lock_result)
        .and_return(instance_double(WithAdvisoryLock::Result, lock_was_acquired?: false, result: nil))

      described_class.deliver!(message)

      expect(Familiar::Oracle::Turn).to have_received(:run!).with(message)
      expect(message.reload).to be_sent
    end
  end

  # Familiar::Oracle::Turn#retry_seed! sends a seed round again a minute later when
  # the turn ended without the call it existed to make - often because it
  # asked a question. If the person answered in that minute, the retry would
  # redo the work.
  describe "a retry seed the person got to first" do
    let(:retry_seed) {
      convo.messages.create!(
        user:      user,
        direction: :outbound,
        state:     :pending,
        body:      "have another go",
        metadata:  { "retry_of" => 1, "hidden" => true, "kind" => "familiar_invocation" },
      )
    }

    it "stands down once they have answered, without leaving the seed pending", :aggregate_failures do
      seed = retry_seed
      convo.messages.create!(user: user, direction: :outbound, state: :sent, body: "Platform Team")

      expect(described_class.deliver!(seed)).to be(false)
      expect(Familiar::Oracle::Turn).not_to have_received(:run!)
      expect(seed.reload).to be_sent
    end

    it "runs when nobody came back to it" do
      expect(described_class.deliver!(retry_seed)).to be(true)
      expect(Familiar::Oracle::Turn).to have_received(:run!)
    end

    # Familiar's own reply is not somebody coming back to it, and neither is the
    # question that asked them something in the first place.
    it "runs when all that followed was the companion" do
      seed = retry_seed
      convo.messages.create!(user: user, direction: :inbound, state: :sent, body: "which role was that?")

      expect(described_class.deliver!(seed)).to be(true)
    end

    it "runs when all that followed was another hidden seed" do
      seed = retry_seed
      convo.messages.create!(
        user:      user,
        direction: :outbound,
        state:     :sent,
        body:      "mail arrived",
        metadata:  { "hidden" => true, "kind" => "familiar_invocation" },
      )

      expect(described_class.deliver!(seed)).to be(true)
    end

    # Only a retry stands down. An ordinary seed has nothing ahead of it that
    # could already have done its work.
    it "leaves a first-time seed alone" do
      seed = convo.messages.create!(
        user:      user,
        direction: :outbound,
        state:     :pending,
        body:      "mail arrived",
        metadata:  { "hidden" => true, "kind" => "familiar_invocation" },
      )
      convo.messages.create!(user: user, direction: :outbound, state: :sent, body: "Platform Team")

      expect(described_class.deliver!(seed)).to be(true)
    end
  end
end

# == Schema Information
#
# Table name: familiar_usages
#
#  id                   :bigint           not null, primary key
#  user_id              :bigint           not null
#  conversation_id :bigint
#  message_id      :bigint
#  kind                 :integer          default("turn"), not null
#  model                :string           not null
#  input_tokens         :integer          default(0), not null
#  cached_input_tokens  :integer          default(0), not null
#  output_tokens        :integer          default(0), not null
#  reasoning_tokens     :integer          default(0), not null
#  cost_micros          :bigint           default(0), not null
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#

require "rails_helper"

RSpec.describe FamiliarUsage do
  let(:user)  { create(:user) }
  let(:convo) { user.conversations.create!(mode: :familiar, name: "Familiar") }
  let(:message) {
    convo.messages.create!(user: user, direction: :inbound, state: :delivered, body: "hi")
  }

  def result(usage: FakeFamiliarClient::DEFAULT_USAGE, model: "gpt-5.4-mini")
    { ok: true, text: "hi", tool_calls: [], model: model, usage: usage }
  end

  describe ".record!" do
    it "stores the token breakdown and the computed cost" do
      row = described_class.record!(result, user: user, conversation: convo, message: message)

      expect(row).to have_attributes(
        kind:                "turn",
        model:               "gpt-5.4-mini",
        input_tokens:        1_000,
        cached_input_tokens: 800,
        output_tokens:       100,
        reasoning_tokens:    20,
      )
      # 200 fresh @ $0.75/M + 800 cached @ $0.075/M + 100 out @ $4.50/M
      expect(row.cost_micros).to eq(
        Familiar::Oracle::Pricing.cost_micros(FakeFamiliarClient::DEFAULT_USAGE, model: "gpt-5.4-mini"),
      )
    end

    it "records nothing when the call reported no usage" do
      expect {
        described_class.record!(result(usage: nil), user: user, message: message)
      }.not_to change(described_class, :count)
    end

    it "allows a compaction row with no message attached" do
      row = described_class.record!(result, user: user, kind: :compaction, conversation: convo)

      expect(row).to be_compaction
      expect(row.message_id).to be_nil
    end
  end

  describe ".rollup_for_message" do
    it "sums every call made while producing one reply" do
      2.times { described_class.record!(result, user: user, conversation: convo, message: message) }

      rollup = described_class.rollup_for_message(message)

      expect(rollup["calls"]).to eq(2)
      expect(rollup["input_tokens"]).to eq(2_000)
      expect(rollup["output_tokens"]).to eq(200)
      expect(rollup["cost_micros"]).to eq(described_class.where(message: message).sum(:cost_micros))
    end

    it "is nil for a message with no recorded calls" do
      expect(described_class.rollup_for_message(message)).to be_nil
    end
  end

  describe "where it was spent" do
    it "stamps the environment that made the call" do
      row = described_class.record!(result, user: user, message: message)

      expect(row.env).to eq("test")
      expect(described_class.billed).not_to include(row)
    end

    # The fake client invents its token counts, so the suite must not be able to
    # push a number at production that nobody was charged for.
    it "does not spool a suite run" do
      expect(Familiar::UsageSpool).not_to receive(:write)

      described_class.record!(result, user: user, message: message)
    end

    it "hands a real call to the spool" do
      allow(Familiar::UsageSpool).to receive_messages(spool?: true, origin_id: "spec-origin")
      allow(Familiar::UsageSpool).to receive(:write)

      row = described_class.record!(result, user: user, message: message)

      expect(Familiar::UsageSpool).to have_received(:write).with(
        hash_including(origin_uid: Familiar::UsageSpool.uid_for(row), cost_micros: row.cost_micros),
      )
    end
  end

  describe "reporting" do
    it "sums spend over a window, counting turns and compactions together" do
      described_class.record!(result, user: user, conversation: convo, message: message)
      described_class.record!(result, user: user, kind: :compaction, conversation: convo)
      old = described_class.record!(result, user: user, conversation: convo, message: message)
      old.update_column(:created_at, 40.days.ago)

      recent = described_class.where(user: user).since(30.days.ago)

      expect(recent.count).to eq(2)
      expect(recent.spend_micros).to eq(recent.sum(:cost_micros))
      expect(described_class.where(user: user).spend_micros).to be > recent.spend_micros
    end
  end

  describe "the dashboard's month bar" do
    let(:store) { ActiveSupport::Cache::MemoryStore.new }

    before do
      allow(Rails).to receive(:cache).and_return(store)
      allow(Rails.env).to receive(:production?).and_return(true)
      allow(SpendingRefreshWorker).to receive(:perform_in)
    end

    def row = FamiliarUsage.create!(user: user, model: "gpt-5.4-mini", cost_micros: 10)

    it "repaints once for everything written inside the minute" do
      3.times { row }

      expect(SpendingRefreshWorker).to have_received(:perform_in).once.with(FamiliarUsage::REFRESH_EVERY)
    end

    it "is left alone away from production, which has no Spending cell to feed" do
      allow(Rails.env).to receive(:production?).and_return(false)
      row

      expect(SpendingRefreshWorker).not_to have_received(:perform_in)
    end
  end

  describe "#cache_hit_rate" do
    it "reports the share of input served from the prompt cache, and zero when nothing was sent" do
      expect(described_class.record!(result, user: user, message: message).cache_hit_rate).to eq(0.8)

      row = described_class.record!(
        result(usage: { input_tokens: 0, cached_input_tokens: 0, output_tokens: 5, reasoning_tokens: 0 }),
        user: user, message: message,
      )

      expect(row.cache_hit_rate).to eq(0.0)
    end
  end
end

require "rails_helper"

RSpec.describe Familiar::CompanionDelivery do
  let(:user)  { User.me }
  let(:convo) { user.conversations.create!(mode: :familiar, name: "Familiar") }

  around { |ex| Sidekiq::Testing.fake! { ex.run } }

  before do
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(WebPushNotifications).to receive(:send_to_familiar)
  end

  def fire(seed)
    described_class.deliver_prompt(
      user:         user,
      conversation: convo,
      seed:         seed,
      metadata:     { kind: "familiar_invocation", hidden: true, source: "lookout" },
    )
  end

  describe "the frame on a self-initiated seed" do
    # Identical bodies let the model read a second firing as a repeat of the
    # first one already in history, so each firing carries its own stamp.
    it "makes two firings of the same seed distinguishable" do
      first  = travel_to(Time.zone.parse("2026-07-31 02:08")) { fire("The deploy just finished successfully.") }
      second = travel_to(Time.zone.parse("2026-07-31 02:54")) { fire("The deploy just finished successfully.") }

      expect(first.body).not_to eq(second.body)
      expect(second.body).to include("The deploy just finished successfully.")
    end

    it "stamps the clock in the person's own zone, not UTC" do
      message = travel_to(Time.zone.parse("2026-07-31 02:54 UTC")) { fire("put your Loops away") }

      expect(message.body).to include("8:54pm")
    end

    it "hands the turn off to Sidekiq rather than running it on the firing thread" do
      expect { fire("put your Loops away") }.to change(FamiliarDeliverWorker.jobs, :size).by(1)
    end
  end
end

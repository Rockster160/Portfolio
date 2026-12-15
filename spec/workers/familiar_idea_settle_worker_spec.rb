require "rails_helper"

RSpec.describe FamiliarIdeaSettleWorker do
  let(:user) { create(:user) }
  let(:conversation) {
    Conversation.create!(user: user, mode: :familiar, name: "test", last_message_at: Time.current)
  }

  describe "#perform" do
    it "settles the conversation it was handed, passing on whether the stretch is over" do
      expect(Familiar::IdeaDwell).to receive(:settle!).with(conversation, over: false)
      expect(Familiar::IdeaDwell).to receive(:settle!).with(conversation, over: true)

      described_class.new.perform(conversation.id)
      described_class.new.perform(conversation.id, true)
    end

    it "shrugs off a conversation that's since been deleted" do
      expect(Familiar::IdeaDwell).not_to receive(:settle!)

      expect { described_class.new.perform(-1) }.not_to raise_error
    end
  end
end

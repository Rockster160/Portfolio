require "rails_helper"

# A hearth (/hearth/:id) is a wall surface, not a chat thread. Like the kiosk it
# must never be where an unasked-for message lands — the morning briefing, a
# reminder, a relay — and it must stay out of the chat conversation list.
# Unlike the kiosk it is its own kind, picked out by an explicit flag, because
# the person's own primary thread carries chore groups too and can't be told
# apart by those.
RSpec.describe "Familiar hearth isolation" do
  let(:user) { create(:user) }

  # The hearth is the NEWER of the two on purpose: every picker orders by
  # last_message_at, so the hearth wins on recency the moment it is touched.
  let!(:phone) {
    user.conversations.create!(mode: :familiar, name: "Byte", last_message_at: 2.hours.ago)
  }
  let!(:hearth) {
    user.conversations.create!(
      mode: :familiar, name: "Kitchen", last_message_at: 1.minute.ago, metadata: { "hearth" => true },
    )
  }

  before { allow(MonitorChannel).to receive(:broadcast_to) }

  it "is caught by the hearth scopes and kept out of not_hearth" do
    expect(hearth.hearth?).to be(true)
    expect(user.conversations.hearth).to contain_exactly(hearth)
    expect(user.conversations.not_hearth).to contain_exactly(phone)
  end

  describe "where an unasked-for message goes" do
    it "picks the person's thread even when the hearth is newer" do
      expect(Conversation.for_self_initiated(user)).to eq(phone)
    end

    it "is never primary, and a hearth-only account has nowhere unasked-for to land" do
      phone.destroy!

      expect(Conversation.primary_for(user)).to be_nil
      expect(Conversation.for_self_initiated(user)).to be_nil
    end
  end

  it "keeps the morning briefing on the person's thread, not the hearth" do
    expect(Familiar::TodaySchedule.ensure!(user).conversation).to eq(phone)
  end
end

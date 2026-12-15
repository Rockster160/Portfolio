require "rails_helper"

RSpec.describe FeatureRequest do
  describe "#merge!" do
    let(:owner) { create(:user) }
    let(:keep) { described_class.create!(user: owner, title: "Flash game room light", body: "Purple, from a button.") }
    let(:other) { described_class.create!(user: owner, title: "Flash bathroom light", body: "Green, when the garage opens.") }

    before do
      allow(MonitorChannel).to receive(:broadcast_to)
      allow(WebPushNotifications).to receive(:send_to_familiar)
    end

    it "keeps one request holding both asks under the title given" do
      keep.merge!(other, title: "Flash a light a color")

      expect(described_class.exists?(other.id)).to be(false)
      expect(keep.reload).to have_attributes(
        title: "Flash a light a color",
        body:  "Purple, from a button.\n\nGreen, when the garage opens.",
      )
    end

    it "tells the card sent for the merged one where it went" do
      owner.conversations.create!(mode: :familiar, name: "Byte", last_message_at: Time.current)
      Familiar::FeatureRequests.notify_owner!(other)
      card = Message.find_by("metadata->>'feature_request_id' = ?", other.id.to_s)

      keep.merge!(other, title: "Flash a light a color")

      expect(card.reload.metadata["buttons_outcome"]).to eq("Merged into Flash a light a color")
    end

    it "leaves both alone when the merged one has a build" do
      FeatureBuild.create!(user: owner, feature_request: other, title: "Flash", repo: "Portfolio", request: "Flash")

      expect { keep.merge!(other, title: "Flash a light a color") }.to raise_error(ArgumentError, /has a build/)
      expect(keep.reload.title).to eq("Flash game room light")
      expect(described_class.exists?(other.id)).to be(true)
    end

    it "leaves both alone when one is already settled" do
      other.update!(status: :shipped)

      expect { keep.merge!(other, title: "Flash a light a color") }.to raise_error(ArgumentError, /only live/)
      expect(described_class.exists?(other.id)).to be(true)
    end
  end
end

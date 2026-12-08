require "rails_helper"

# A new feature request reaches the owner as a card: Approve, Open feature,
# and a reply that hands it to a Feature Builder.
RSpec.describe Buddy::FeatureRequests do
  let(:owner) { User.me }
  let(:eve)   { create(:user) }
  let!(:thread) {
    owner.byte_conversations.create!(mode: :buddy, name: "Byte", last_message_at: Time.current)
  }
  let(:request) {
    FeatureRequest.create!(
      user:  eve,
      title: "Repeating timers",
      body:  "Every 30 minutes, a 10 minute break.",
    )
  }
  let(:card) {
    described_class.notify_owner!(request)
    scope = thread.byte_messages
    scope.find_by("byte_messages.metadata->>'feature_request_id' = ?", request.id.to_s)
  }

  before do
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(WebPushNotifications).to receive(:send_to_byte)
    allow(FeatureBuildStartWorker).to receive(:perform_async)
  end

  def reply!(to, body)
    ByteMessageIntake.call(
      user:         owner,
      conversation: thread,
      body:         body,
      metadata:     {},
      reply_to:     to.id,
    )
  end

  describe "the card" do
    it "shows the request with Approve and a link to its row, waiting", :aggregate_failures do
      expect(card.body).to include("Repeating timers", "Every 30 minutes")
      expect(card.metadata["buttons"]).to contain_exactly(
        hash_including("label" => "Approve"),
        hash_including(
          "label" => "Open feature",
          "url"   => "/system/feature_requests#fr-#{request.id}",
        ),
      )
      expect(card.metadata["action_state"]).to eq("pending")
      action = ByteAction.find_by(request_id: card.metadata["action_request_id"])
      expect(action.expires_at).to be_nil
      expect(WebPushNotifications).to have_received(:send_to_byte)
    end

    it "says where the request stands once it's decided somewhere else" do
      card
      request.update!(status: :declined)

      expect(card.reload.metadata).to include(
        "action_state"    => "decided",
        "buttons_outcome" => "Declined",
      )
    end
  end

  describe "replying to the card" do
    it "starts a build from the request with the reply as its notes", :aggregate_failures do
      reply = reply!(card, "Keep it in Jil")

      build = FeatureBuild.last
      expect(build.feature_request).to eq(request)
      expect(build.request).to include("Repeating timers", "Notes: Keep it in Jil")
      expect(reply.reload.metadata["feature_build_id"]).to eq(build.id)
      expect(request.reload).to be_status_planned
      expect(card.reload.metadata["buttons_outcome"]).to eq("Approved ✓")
    end

    it "goes to the build already working on it, and so does a reply to that reply" do
      first = reply!(card, "Keep it in Jil")
      build = FeatureBuild.last
      build.update!(status: :running)
      more = stub_request(:post, %r{/byte/builder\z}).with(
        body: hash_including("action" => "message", "build_id" => build.id),
      ).to_return(status: 200, body: "{}")

      expect {
        reply!(card, "and a sound when the break ends")
        reply!(first, "a quiet one")
      }.not_to(change(FeatureBuild, :count))
      expect(more).to have_been_requested.twice
    end

    it "says plainly when there's nothing to build", :aggregate_failures do
      card
      request.update!(status: :shipped)

      expect { reply!(card, "build it") }.not_to(change(FeatureBuild, :count))
      expect(thread.byte_messages.last.body).to include("Repeating timers", "already shipped")
    end

    it "is only the owner's to build from" do
      expect(described_class.replied_to(eve, card)).to be_nil
    end
  end
end

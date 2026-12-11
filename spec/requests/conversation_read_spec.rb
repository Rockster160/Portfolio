require "rails_helper"

# Reading a thread is one event, not one per screen. Dismissing the same
# conversation on the phone, then the tablet, then the desk browser was the
# complaint; the second and third dismissals said nothing the first one hadn't.
RSpec.describe "Conversation read", type: :request do
  let(:user) { User.me }
  let(:conversation) { Conversation.create!(user: user, familiar_theme: :byte) }

  before do
    user.update!(password: "password123", password_confirmation: "password123")
    post login_path, params: { user: { username: user.username, password: "password123" } }
  end

  def broadcasts
    captured = []
    allow(MonitorChannel).to receive(:broadcast_to) { |_target, payload| captured << payload }
    post familiar_read_conversation_path(id: conversation.id)
    captured
  end

  # The record didn't change, so the conversation wire object stays out: a
  # device LOOKING at this thread must not redraw its header because another
  # one tapped into it.
  it "moves the read marker and tells every other device, with the new total", :aggregate_failures do
    payload = broadcasts.find { |p| p.dig(:data, :kind) == :conversation_read }

    expect(conversation.reload.last_read_at).to be_present
    expect(payload).to be_present
    expect(payload.dig(:data, :conversation_id)).to eq(conversation.id)
    expect(payload.dig(:data, :unread_total)).to eq(Conversation.unread_total_for(user))
    expect(payload[:data]).not_to have_key(:conversation)
  end

  it "says nothing about a conversation that isn't theirs" do
    other = Conversation.create!(user: create(:user), familiar_theme: :byte)

    post familiar_read_conversation_path(id: other.id)
    expect(response).to have_http_status(:not_found)
  end

  # Each push to the phone app waits on Apple, so the read answers first and
  # the phone hears from a job.
  it "tells the phone app from a job, and only when there is one", :aggregate_failures do
    allow(AppConversationReadWorker).to receive(:perform_async)
    allow(Apns).to receive(:deliver)

    post familiar_read_conversation_path(id: conversation.id)
    expect(AppConversationReadWorker).not_to have_received(:perform_async)

    device, = AppDevice.issue!(user, name: "Phone", apns_token: "cafe")
    device.update!(features: device.features + ["push"], permissions: { push: "granted" })
    post familiar_read_conversation_path(id: conversation.id)

    expect(AppConversationReadWorker).to have_received(:perform_async).with(user.id, conversation.id)
    expect(Apns).not_to have_received(:deliver)
  end

  # A push that only clears the badge shows nothing, and iOS revokes a
  # subscription for those — so a read reaches closed devices not at all.
  it "sends no push to a device that isn't running" do
    UserPushSubscription.create!(
      user: user, channel: :familiar, endpoint: "https://push/phone",
      p256dh: "k", auth: "a", registered_at: Time.current
    )
    allow(WebPush).to receive(:payload_send)

    post familiar_read_conversation_path(id: conversation.id)

    expect(WebPush).not_to have_received(:payload_send)
  end
end

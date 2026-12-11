require "rails_helper"

# Approve under a feature request's card plans it, and the card says so.
RSpec.describe "Feature request card", type: :request do
  let(:user) { User.me }
  let!(:conversation) { user.conversations.create!(mode: :familiar, name: "Byte") }
  let(:request_row) {
    FeatureRequest.create!(user: user, title: "Repeating timers", body: "Every 30 minutes.")
  }
  let(:card) {
    Message.find_by("messages.metadata->>'feature_request_id' = ?", request_row.id.to_s)
  }

  before do
    allow(WebPushNotifications).to receive(:send_to_familiar)
    user.update!(password: "password123", password_confirmation: "password123")
    Familiar::FeatureRequests.notify_owner!(request_row)
    post login_path, params: { user: { username: user.username, password: "password123" } }
  end

  def press!(value)
    post(
      conversation_action_respond_path(request_id: card.metadata["action_request_id"]),
      params: { value: value },
    )
  end

  it "plans the request and keeps the link to it under the card", :aggregate_failures do
    press!(1)

    expect(response).to have_http_status(:ok)
    expect(request_row.reload).to be_status_planned
    expect(card.reload.metadata).to include(
      "action_state"    => "decided",
      "buttons_outcome" => "Approved ✓",
    )
    expect(card.metadata["buttons"].pluck("label")).to include("Open feature")
  end

  it "doesn't take the link as a press" do
    press!(2)

    expect(response).to have_http_status(:unprocessable_entity)
    expect(request_row.reload).to be_status_open
  end
end

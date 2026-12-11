require "rails_helper"

# Pressing a button under a Familiar message: it invokes the button's scope once,
# and only for a button the message really offered.
RSpec.describe "Familiar message buttons", type: :request do
  let(:user) { User.me }
  let!(:conversation) { user.conversations.create!(mode: :familiar, name: "Familiar") }
  let(:action) { ConversationAction.find_by(user: user, talent_name: Familiar::MessageButtons::TALENT_NAME) }

  before do
    allow(WebPushNotifications).to receive(:send_to_familiar)
    allow(Arcana).to receive(:invoke).and_call_original
    user.update!(password: "password123", password_confirmation: "password123")
    Familiar::MessageButtons.send!(
      owner: user, users: [user], key: "door-open", text: "The door is open!",
      buttons: [{ label: "Close the door", invoke: "door", data: { "direction" => "close" } }]
    )
    post login_path, params: { user: { username: user.username, password: "password123" } }
  end

  def press!(value)
    post conversation_action_respond_path(request_id: action.request_id), params: { value: value }
  end

  it "invokes and settles the message" do
    press!(1)

    expect(response).to have_http_status(:ok)
    expect(Arcana).to have_received(:invoke).with(user, "door", hash_including("direction" => "close"), auth: :invoke)
    expect(action.reload).to be_decided
    expect(action.message.reload.metadata["buttons_outcome"]).to be_present
  end

  it "refuses a button the message never offered" do
    press!(7)

    expect(response).to have_http_status(:unprocessable_entity)
    expect(action.reload).to be_pending
    expect(Arcana).not_to have_received(:invoke).with(user, "door", anything, anything)
  end

  it "does nothing on a second press" do
    press!(1)
    press!(1)

    expect(response).to have_http_status(:conflict)
    expect(Arcana).to have_received(:invoke).with(user, "door", anything, auth: :invoke).once
  end
end

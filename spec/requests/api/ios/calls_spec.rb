require "rails_helper"

# A call on the Mac, asked about in the Buddy thread: the question waits there
# with a button per way of listening, and the answer goes back to the Mac.
RSpec.describe "Buddy app calls", type: :request do
  let(:user) { User.me }
  let!(:conversation) { user.byte_conversations.create!(mode: :buddy, name: "Byte") }
  let(:issued) { AppDevice.issue!(user, name: "Mac", apns_token: "beef") }
  let(:mac) { issued.first }
  let(:headers) { { "Authorization" => "Bearer #{issued.last}" } }
  let(:action) { ByteAction.find_by(user: user, tool_name: Buddy::CallAsk::TOOL_NAME) }

  before do
    allow(WebPushNotifications).to receive(:send_to_byte)
    allow(AppDevicePushWorker).to receive(:perform_async)
    allow(MonitorChannel).to receive(:broadcast_to)
  end

  def ask(call: "c-1", app: "Discord")
    post "/api/ios/calls", params: { app: app, call: call }, headers: headers, as: :json
  end

  def outcome
    action.byte_message.reload.metadata["buttons_outcome"]
  end

  it "asks in the thread, with a button per way of listening, and pushes the buttons", :aggregate_failures do
    ask

    expect(response).to have_http_status(:created)
    message = action.byte_message
    expect(message.byte_conversation).to eq(conversation)
    expect(message.body).to eq("Sounds like a call just started in Discord. Want me to listen?")
    expect(message.metadata["buttons"].pluck("label")).to eq(["Chat", "Notes", "Meeting", "Interview", "Not now"])
    expect(WebPushNotifications).to have_received(:send_to_byte).with(
      hash_including(data: hash_including(actions: include(hash_including(title: "Meeting", value: "meeting")))),
    )
  end

  it "sends a press in the thread back to the Mac that asked, and says what it chose", :aggregate_failures do
    ask
    user.update!(password: "password123", password_confirmation: "password123")
    post login_path, params: { user: { username: user.username, password: "password123" } }

    post byte_action_respond_path(request_id: action.request_id), params: { value: "meeting" }

    expect(response).to have_http_status(:ok)
    expect(outcome).to eq("Recording the meeting")
    expect(AppDevicePushWorker).to have_received(:perform_async).with(
      mac.id,
      { "call_answer" => "meeting", "call" => "c-1" },
    )
    expect(MonitorChannel).to have_received(:broadcast_to).with(
      user,
      hash_including(data: hash_including(kind: :call_answer, device_id: mac.id, call_answer: "meeting")),
    )
  end

  it "takes the answer from a notification's button", :aggregate_failures do
    ask

    said = AppDevices::Answer.call(user: user, data: { request_id: action.request_id, value: "not_now" })

    expect(said).to eq("Pressed Not now")
    expect(outcome).to eq("Not listening to this one")
    expect(AppDevicePushWorker).to have_received(:perform_async).with(mac.id, hash_including("call_answer" => "not_now"))
  end

  it "says the call ended when nobody answered, and leaves the buttons pressable no more", :aggregate_failures do
    ask

    post "/api/ios/calls/c-1/ended", headers: headers

    expect(response).to have_http_status(:no_content)
    expect(action.reload).not_to be_pending
    expect(outcome).to eq("The call in Discord ended")
  end

  it "leaves an answered question as it was when the call ends" do
    ask
    action.apply_decision!(value: "chat", source: :user)
    Buddy::CallAsk.tapped!(action, Buddy::CallAsk.button_for(action, "chat"), user)

    post "/api/ios/calls/c-1/ended", headers: headers

    expect(outcome).to eq("Listening: what you say comes here as messages")
  end

  it "says what was chosen when listening starts by hand on the Mac" do
    ask

    post "/api/ios/calls/c-1/answered", params: { style: "interview" }, headers: headers, as: :json

    expect(response).to have_http_status(:no_content)
    expect(action.reload).not_to be_pending
    expect(outcome).to eq("Recording the interview")
  end

  it "says so when listening starts by hand after Not now" do
    ask
    AppDevices::Answer.call(user: user, data: { request_id: action.request_id, value: "not_now" })

    post "/api/ios/calls/c-1/answered", params: { style: "notes" }, headers: headers, as: :json

    expect(outcome).to eq("Changed your mind: taking notes on the call")
  end

  describe "/listen" do
    before do
      mac.update!(platform: :macos, features: mac.features | ["calls"], permissions: { calls: "granted" })
      user.update!(password: "password123", password_confirmation: "password123")
      post login_path, params: { user: { username: user.username, password: "password123" } }
    end

    def slash(text)
      post "/byte/messages", params: { body: text, conversation_id: conversation.id }, as: :json
    end

    it "starts listening on the Mac in the style given, and says so", :aggregate_failures do
      slash("/listen meeting")

      expect(AppDevicePushWorker).to have_received(:perform_async).with(
        mac.id,
        { "call_answer" => "meeting", "call" => "manual" },
      )
      expect(conversation.byte_messages.last.body).to eq("Recording the meeting, on Mac.")
    end

    it "asks how to listen when no style is given, in the thread it was typed in", :aggregate_failures do
      slash("/listen")

      expect(action.byte_message.byte_conversation).to eq(conversation)
      expect(action.byte_message.body).to eq("How should I listen to the call?")
      expect(action.tool_input["call"]).to start_with("manual-")
    end

    it "says what's needed when no Mac has Calls on" do
      mac.update!(features: mac.features - ["calls"])

      slash("/listen notes")

      expect(conversation.byte_messages.last.body).to include("needs Calls on for a Mac")
    end
  end

  it "settles the last question when the same Mac asks about a new call" do
    ask(call: "c-1")
    first = action

    ask(call: "c-2", app: "Zoom")

    expect(first.reload).not_to be_pending
    expect(first.byte_message.reload.metadata["buttons_outcome"]).to eq("Another call started")
  end
end

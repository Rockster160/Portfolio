require "rails_helper"

# A call on the Mac, asked about in the Familiar thread: the question waits there
# with a button per way of listening, and the answer goes back to the Mac.
RSpec.describe "Familiar app calls", type: :request do
  let(:user) { User.me }
  let!(:conversation) { user.conversations.create!(mode: :familiar, name: "Byte") }
  let(:issued) { AppDevice.issue!(user, name: "Mac", apns_token: "beef") }
  let(:mac) { issued.first }
  let(:headers) { { "Authorization" => "Bearer #{issued.last}" } }
  let(:action) { ConversationAction.find_by(user: user, talent_name: Familiar::CallAsk::TALENT_NAME) }

  before do
    allow(WebPushNotifications).to receive(:send_to_familiar)
    allow(AppDevicePushWorker).to receive(:perform_async)
    allow(MonitorChannel).to receive(:broadcast_to)
  end

  def ask(call: "c-1", app: "Discord")
    post "/api/ios/calls", params: { app: app, call: call }, headers: headers, as: :json
  end

  def outcome
    action.message.reload.metadata["buttons_outcome"]
  end

  it "asks in the thread, with a button per way of listening, and pushes the buttons", :aggregate_failures do
    ask

    expect(response).to have_http_status(:created)
    message = action.message
    expect(message.conversation).to eq(conversation)
    expect(message.body).to eq("Sounds like a call just started in Discord. Want me to listen?")
    expect(message.metadata["buttons"].pluck("label")).to eq(["Chat", "Notes", "Meeting", "Interview", "Not now"])
    expect(WebPushNotifications).to have_received(:send_to_familiar).with(
      hash_including(data: hash_including(actions: include(hash_including(title: "Meeting", value: "meeting")))),
    )
  end

  it "sends a press in the thread back to the Mac that asked, and says what it chose", :aggregate_failures do
    ask
    user.update!(password: "password123", password_confirmation: "password123")
    sign_in(user)

    post conversation_action_respond_path(request_id: action.request_id), params: { value: "meeting" }

    expect(response).to have_http_status(:ok)
    expect(outcome).to start_with("Recording the meeting · since ")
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

  it "tells Arcana when a call starts and ends, naming the app", :aggregate_failures do
    allow(Arcana).to receive(:invoke).and_call_original

    ask
    post "/api/ios/calls/c-1/ended", headers: headers

    expect(Arcana).to have_received(:invoke).with(
      user,
      :call,
      { action: :started, app: "Discord", device: "Mac" },
      anything,
    )
    expect(Arcana).to have_received(:invoke).with(
      user,
      :call,
      { action: :ended, app: "Discord", device: "Mac" },
      anything,
    )
  end

  it "says when listening ran and for how long once the call ends" do
    travel_to(Time.zone.parse("2026-12-09 21:14:00 UTC")) {
      ask
      action.apply_decision!(value: "meeting", source: :user)
      Familiar::CallAsk.tapped!(action, Familiar::CallAsk.button_for(action, "meeting"), user)
    }
    expect(outcome).to eq("Recording the meeting · since 2:14 PM")

    travel_to(Time.zone.parse("2026-12-09 21:47:00 UTC")) {
      post "/api/ios/calls/c-1/ended", headers: headers
    }

    expect(outcome).to eq("Recorded the meeting · 2:14 PM–2:47 PM (33 min)")
  end

  it "says when it stopped when listening stops before the call, and only once" do
    ask
    action.apply_decision!(value: "notes", source: :user)
    Familiar::CallAsk.tapped!(action, Familiar::CallAsk.button_for(action, "notes"), user)

    post "/api/ios/calls/c-1/stopped", headers: headers
    stopped = outcome
    travel(10.minutes) { post "/api/ios/calls/c-1/ended", headers: headers }

    expect(stopped).to start_with("Took notes on the call · ")
    expect(outcome).to eq(stopped)
  end

  it "says what was chosen when listening starts by hand on the Mac" do
    ask

    post "/api/ios/calls/c-1/answered", params: { style: "interview" }, headers: headers, as: :json

    expect(response).to have_http_status(:no_content)
    expect(action.reload).not_to be_pending
    expect(outcome).to start_with("Recording the interview · since ")
  end

  it "says so when listening starts by hand after Not now" do
    ask
    AppDevices::Answer.call(user: user, data: { request_id: action.request_id, value: "not_now" })

    post "/api/ios/calls/c-1/answered", params: { style: "notes" }, headers: headers, as: :json

    expect(outcome).to start_with("Changed your mind: taking notes on the call · since ")
  end

  describe "the mic row in the omen strip" do
    def row
      Omen.status_open.find_by(user: user, key: "call_mic:#{mac.id}")
    end

    it "stands while the call does, saying which app is on the mic", :aggregate_failures do
      ask

      expect(row.body).to eq("🎙️ Discord is using the mic on Mac")
      expect(row.strip_wire["action"]).to eq("call_ask")

      post "/api/ios/calls/c-1/ended", headers: headers

      expect(row).to be_nil
    end

    it "asks again when tapped, even after Not now, and only the new question waits", :aggregate_failures do
      ask
      first = action
      AppDevices::Answer.call(user: user, data: { request_id: first.request_id, value: "not_now" })
      user.update!(password: "password123", password_confirmation: "password123")
      sign_in(user)

      post omen_act_path(row)

      asked = Message.find(response.parsed_body["message_id"])
      expect(asked.body).to eq("Sounds like a call just started in Discord. Want me to listen?")
      expect(ConversationAction.find_by(message: asked).talent_input["call"]).to eq("c-1")
      expect(ConversationAction.pending.where(talent_name: Familiar::CallAsk::TALENT_NAME).count).to eq(1)
    end
  end

  describe "/listen" do
    before do
      mac.update!(platform: :macos, features: mac.features | ["calls"], permissions: { calls: "granted" })
      user.update!(password: "password123", password_confirmation: "password123")
      sign_in(user)
    end

    def slash(text)
      post "/familiar/messages", params: { body: text, conversation_id: conversation.id }, as: :json
    end

    it "starts listening on the Mac in the style given, and says so", :aggregate_failures do
      slash("/listen meeting")

      expect(AppDevicePushWorker).to have_received(:perform_async).with(
        mac.id,
        { "call_answer" => "meeting", "call" => "manual" },
      )
      expect(conversation.messages.last.body).to eq("Recording the meeting, on Mac.")
    end

    it "asks how to listen when no style is given, in the thread it was typed in", :aggregate_failures do
      slash("/listen")

      expect(action.message.conversation).to eq(conversation)
      expect(action.message.body).to eq("How should I listen to the call?")
      expect(action.talent_input["call"]).to start_with("manual-")
    end

    it "says what's needed when no Mac has Calls on" do
      mac.update!(features: mac.features - ["calls"])

      slash("/listen notes")

      expect(conversation.messages.last.body).to include("needs Calls on for a Mac")
    end
  end

  it "settles the last question when the same Mac asks about a new call" do
    ask(call: "c-1")
    first = action

    ask(call: "c-2", app: "Zoom")

    expect(first.reload).not_to be_pending
    expect(first.message.reload.metadata["buttons_outcome"]).to eq("Another call started")
  end
end

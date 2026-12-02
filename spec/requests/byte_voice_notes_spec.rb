require "rails_helper"

# Notes taken out loud, as the voice session saves them.
RSpec.describe "Voice notes", type: :request do
  let(:user) { User.me }
  let!(:convo) {
    user.byte_conversations.create!(mode: :buddy, name: "Buddy", last_message_at: Time.current)
  }

  def sign_in
    user.update!(password: "password123", password_confirmation: "password123")
    host! "byte.example.com"
    post login_path, params: { user: { username: user.username, password: "password123" } }
  end

  def notes!(verb, **params)
    post "/byte/voice_notes/#{verb}", params: { session: "s-1", **params }, as: :json
    response.parsed_body
  end

  before {
    sign_in
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(BuddyVoiceNotesWorker).to receive(:perform_async)
  }

  it "saves each line, takes the last back, and sends the rest off to be summarized" do
    notes!(:add, conversation_id: convo.id, text: "Buy eggs")
    notes!(:add, conversation_id: convo.id, text: "buy milk")

    expect(notes!(:undo)).to eq("removed" => "buy milk")
    expect(notes!(:finish)).to eq("summarizing" => true)
    expect(BuddyVoiceNotesWorker).to have_received(:perform_async).once
  end

  it "hands back the notes as said, for the summary's Raw notes" do
    notes!(:add, conversation_id: convo.id, text: "Buy eggs")
    notes_id = convo.byte_messages.last.id

    get "/byte/voice_notes/#{notes_id}", as: :json

    expect(response.parsed_body["lines"]).to contain_exactly(hash_including("text" => "Buy eggs"))
  end

  it "never writes notes into a thread that isn't theirs" do
    other = User.create!(username: "someone", password: "password123", password_confirmation: "password123")
    theirs = other.byte_conversations.create!(mode: :buddy, name: "Theirs", last_message_at: Time.current)

    post "/byte/voice_notes/add", params: { session: "s-1", conversation_id: theirs.id, text: "hi" }, as: :json

    expect(response).to have_http_status(:not_found)
    expect(theirs.byte_messages.count).to eq(0)
  end
end

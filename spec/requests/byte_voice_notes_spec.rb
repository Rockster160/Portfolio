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

  it "keeps a line's words as it's being said, and its last words once it's done" do
    allow(BuddyInterviewTipWorker).to receive(:perform_async)
    line = { conversation_id: convo.id, line: "l-1", style: :interview }
    notes!(:add, **line, text: "Tell me about", partial: true)
    notes!(:add, **line, text: "Tell me about a system", partial: true)
    notes!(:add, **line, text: "Tell me about a system you scaled")

    expect(convo.byte_messages.sole.metadata["lines"].pluck("text")).to eq(
      ["Tell me about a system you scaled"],
    )
    expect(BuddyInterviewTipWorker).to have_received(:perform_async).twice
  end

  it "hands back the notes as said, with who said them, for the summary's Raw notes" do
    notes!(
      :add,
      conversation_id: convo.id,
      text:            "Welcome in. Thanks",
      runs:            [{ speaker: 2, text: "Welcome in." }, { speaker: 1, text: "Thanks" }],
      style:           :meeting,
    )
    notes_id = convo.byte_messages.last.id

    get "/byte/voice_notes/#{notes_id}", as: :json

    expect(response.parsed_body["lines"]).to contain_exactly(
      hash_including(
        "text" => "Welcome in. Thanks",
        "runs" => [
          { "speaker" => "Speaker 2", "text" => "Welcome in." },
          { "speaker" => "Speaker 1", "text" => "Thanks" },
        ],
      ),
    )
  end

  it "keeps a line whose thread is gone in their own Buddy thread, never in someone else's" do
    other = User.create!(username: "someone", password: "password123", password_confirmation: "password123")
    theirs = other.byte_conversations.create!(mode: :buddy, name: "Theirs", last_message_at: Time.current)

    post "/byte/voice_notes/add", params: { session: "s-1", conversation_id: theirs.id, text: "hi" }, as: :json

    expect(theirs.byte_messages.count).to eq(0)
    expect(convo.byte_messages.sole.metadata["lines"].pluck("text")).to eq(["hi"])
  end
end

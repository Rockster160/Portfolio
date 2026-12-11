require "rails_helper"

# The audio the phone records beside notes taken out loud, a piece at a time.
RSpec.describe "Familiar app voice notes audio", type: :request do
  let(:user) { User.me }
  let(:token) { AppDevice.issue!(user, name: "Phone").last }
  let!(:convo) {
    user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current)
  }
  let(:started) { 3.minutes.ago.change(usec: 0) }
  let(:sound) {
    file = Tempfile.new(["piece", ".m4a"])
    file.binmode
    file.write("not really audio")
    file.rewind
    file
  }

  before {
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(FamiliarInterviewTipWorker).to receive(:perform_async)
  }

  def send_piece(piece: "p-1", **extra)
    post "/api/ios/voice_audio",
      params:  {
        session:         "s-1",
        piece:           piece,
        started_at:      started.iso8601,
        duration:        60.0,
        conversation_id: convo.id,
        style:           :interview,
        file:            Rack::Test::UploadedFile.new(sound.path, "audio/mp4", original_filename: "p.m4a"),
        **extra,
      },
      headers: { "Authorization" => "Bearer #{token}" }
  end

  it "keeps a piece once however many times it's sent" do
    2.times { send_piece }

    expect(response).to have_http_status(:created)
    expect(VoiceNoteAudio.where(session: "s-1").sole).to have_attributes(
      user_id:    user.id,
      started_at: started,
      duration:   60.0,
    )
    expect(VoiceNoteAudio.sole.file).to be_attached
  end

  it "puts what the phone read off a piece nobody heard live into the notes, once" do
    2.times { send_piece(text: "So tell me about yourself") }

    notes = convo.messages.sole
    expect(notes.metadata["lines"]).to contain_exactly(
      hash_including("id" => "audio-p-1", "text" => "So tell me about yourself"),
    )
    expect(Time.zone.parse(notes.metadata["lines"].first["at"])).to eq(started)
    expect(notes.metadata["style"]).to eq("interview")
  end

  it "hands the pieces back with the raw notes, in the order recorded" do
    send_piece(piece: "p-2", started_at: 1.minute.ago.change(usec: 0).iso8601, text: "Thanks")
    send_piece(piece: "p-1")
    user.update!(password: "password123", password_confirmation: "password123")
    host! "familiar.example.com"
    post login_path, params: { user: { username: user.username, password: "password123" } }

    get "/familiar/voice_notes/#{convo.messages.sole.id}", as: :json

    audio = response.parsed_body["audio"]
    expect(audio.pluck("started_at").map { |at| Time.zone.parse(at) }).to eq(
      [started, 1.minute.ago.change(usec: 0)],
    )
    expect(audio.pluck("url")).to all(include("/rails/active_storage/"))
  end

  it "refuses a piece for someone else's session" do
    other = User.create!(username: "someone", password: "password123", password_confirmation: "password123")
    VoiceNoteAudio.create!(user: other, session: "s-1", piece: "p-1", started_at: started)

    send_piece

    expect(response).to have_http_status(:not_found)
  end
end

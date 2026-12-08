require "rails_helper"

# Recordings read in full on the Mini and posted back: the backstop for notes
# taken out loud, and a recording dropped on an interview.
RSpec.describe "Recording transcripts", type: :request do
  let(:user) { User.me }
  let(:token) { AppDevice.issue!(user, name: "Phone").last }
  let!(:convo) {
    user.byte_conversations.create!(mode: :buddy, name: "Buddy", last_message_at: Time.current)
  }
  let(:started) { 10.minutes.ago.change(usec: 0) }
  let(:client) { instance_double(Buddy::GPT::Client) }
  let(:relayed) { [] }
  let(:summaries) { [] }
  let(:mini) { { "X-Byte-Secret" => "secret" } }
  let(:interview) {
    [
      { speaker: 1, start: 0.4, end: 3.0, text: "Thanks for making the time. Tell me about yourself." },
      { speaker: 2, start: 3.5, end: 61.0, text: "I build automation tools in Rails, mostly background jobs." },
      { speaker: 1, start: 62.0, end: 66.0, text: "What was the hardest bug you ran into?" },
    ]
  }

  before do
    # Production signs S3 links; the Disk service under test can't make one
    # inside a request.
    allow_any_instance_of(ActiveStorage::Blob).to receive(:url) { |blob, **|
      "https://example.com/audio/#{blob.key}"
    }
    allow(ByteLocal).to receive(:valid_secret?) { |given| given == "secret" }
    allow(ByteLocal).to receive(:transcribe) { |payload| relayed << payload }
    allow(RecordingTranscriptRelayWorker).to receive(:perform_async) { |id, version|
      RecordingTranscriptRelayWorker.new.perform(id, version)
    }
    allow(BuddyVoiceNotesWorker).to receive(:perform_async) { |*args| summaries << args }
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(WebPushNotifications).to receive(:send_to_byte)
    allow(BuddyInterviewTipWorker).to receive(:perform_async)
    allow(TranscriptSpeakersWorker).to receive(:perform_async)
    allow(Buddy::GPT::Fallback).to receive(:reader).and_return(client)
    allow(client).to receive(:stream).and_return(ok: true, text: "**About the role**: backend")
  end

  def sound
    file = Tempfile.new(["piece", ".m4a"])
    file.binmode
    file.write("not really audio")
    file.rewind
    Rack::Test::UploadedFile.new(file.path, "audio/mp4", original_filename: "p.m4a")
  end

  def send_piece(piece, at, **extra)
    post "/api/ios/voice_audio",
      params:  {
        session:         "s-1",
        piece:           piece,
        started_at:      at.iso8601,
        duration:        60.0,
        conversation_id: convo.id,
        style:           :interview,
        file:            sound,
        **extra,
      },
      headers: { "Authorization" => "Bearer #{token}" }
  end

  def answer(transcript, segments, version: transcript.reload.version)
    post "/webhooks/transcriptions/#{transcript.id}",
      params:  { version: version, status: :done, result: { duration: 66, speakers: 2, segments: segments } },
      headers: mini,
      as:      :json
  end

  def notes
    convo.byte_messages.where("metadata ->> 'kind' = ?", Buddy::VoiceNotes::KIND)
  end

  # The interview of 3 Dec: an hour on the phone, and the live transcript
  # saved nothing. The recording was there the whole time.
  it "turns a recorded interview whose live transcript saved nothing into notes and a summary", :aggregate_failures do
    send_piece("p-1", started)
    send_piece("p-2", started + 60.seconds, last: 1)

    expect(notes).to be_empty
    transcript = RecordingTranscript.sole
    expect(relayed.last[:audio].pluck(:offset)).to eq([0, 60.0])

    answer(transcript, interview)
    expect(response).to have_http_status(:ok)

    made = notes.sole
    expect(made.metadata).to include("recording_id" => transcript.id, "style" => "interview")
    expect(summaries).to eq([[made.id, transcript.reload.version]])

    BuddyVoiceNotesWorker.new.perform(*summaries.last)
    reply = convo.byte_messages.where("metadata ->> 'notes_id' = ?", made.id.to_s).sole
    expect(reply.body).to include("About the role")
    expect(reply.metadata["from_recording"]).to be(true)
    expect(client).to have_received(:stream).with(
      hash_including(input: [hash_including(content: include("Speaker 2: I build automation tools"))]),
    )
  end

  it "replaces the summary written from the live lines with the one from the recording" do
    Buddy::VoiceNotes.add!(user: user, conversation: convo, session: "s-1", text: "Tell me", style: :interview)
    send_piece("p-1", started, last: 1)
    Buddy::VoiceNotes.summarize!(notes.sole)
    first = convo.byte_messages.where("metadata ->> 'notes_id' = ?", notes.sole.id.to_s).sole

    allow(client).to receive(:stream).and_return(ok: true, text: "From the whole recording")
    answer(RecordingTranscript.sole, interview)
    BuddyVoiceNotesWorker.new.perform(*summaries.last)

    expect(first.reload.body).to eq("From the whole recording")
    expect(convo.byte_messages.where("metadata ->> 'notes_id' = ?", notes.sole.id.to_s).count).to eq(1)
  end

  it "asks again with everything when a piece arrives after it asked, and drops the older answer" do
    send_piece("p-1", started, last: 1)
    transcript = RecordingTranscript.sole
    first = transcript.version
    send_piece("p-2", started + 60.seconds)

    expect(transcript.reload.version).to eq(first + 1)
    expect(relayed.last[:audio].length).to eq(2)

    answer(transcript, interview, version: first)
    expect(transcript.reload).to be_waiting
    expect(notes).to be_empty
  end

  it "asks for the recording when the notes finish, even with no line saved" do
    send_piece("p-1", started)
    expect(RecordingTranscript.count).to eq(0)

    Buddy::VoiceNotes.finish!(user: user, session: "s-1")

    expect(RecordingTranscript.sole).to have_attributes(session: "s-1", style: "interview")
    expect(relayed.length).to eq(1)
  end

  it "keeps a plain notes summary from the live lines when they already hold the recording" do
    words = "Buy eggs and call the plumber about the leak under the sink"
    Buddy::VoiceNotes.add!(user: user, conversation: convo, session: "s-1", text: words, style: :notes)
    post "/api/ios/voice_audio",
      params:  {
        session:         "s-1",
        piece:           "p-1",
        started_at:      started.iso8601,
        duration:        30.0,
        conversation_id: convo.id,
        style:           :notes,
        file:            sound,
        last:            1,
      },
      headers: { "Authorization" => "Bearer #{token}" }

    answer(RecordingTranscript.sole, [{ speaker: 1, start: 0, end: 5, text: words }])

    expect(summaries).to be_empty
  end

  it "hands the Mini everything still waiting, and only with the secret" do
    send_piece("p-1", started, last: 1)

    get "/webhooks/transcriptions/waiting"
    expect(response).to have_http_status(:unauthorized)

    get "/webhooks/transcriptions/waiting", headers: mini
    jobs = response.parsed_body["jobs"]
    expect(jobs.sole).to include("id" => RecordingTranscript.sole.id, "version" => 1)
    expect(jobs.sole["audio"].sole["url"]).to be_present
  end

  it "shows the recording under Raw notes" do
    send_piece("p-1", started, last: 1)
    answer(RecordingTranscript.sole, interview)
    user.update!(password: "password123", password_confirmation: "password123")
    host! "byte.example.com"
    post login_path, params: { user: { username: user.username, password: "password123" } }

    get "/byte/voice_notes/#{notes.sole.id}", as: :json

    recording = response.parsed_body["recording"]
    expect(recording["status"]).to eq("done")
    expect(recording["lines"].first).to include("speaker" => "Speaker 1", "text" => include("Tell me about yourself"))
    expect(Time.zone.parse(recording["lines"].first["said_at"])).to be_within(1).of(started + 0.4)
  end

  describe "a recording dropped on an interview" do
    let(:job) { user.job_applications.create!(company: "Bluestaq", role: "Senior Engineer") }

    before {
      user.update!(password: "password123", password_confirmation: "password123")
      post login_path, params: { user: { username: user.username, password: "password123" } }
    }

    it "goes to the Mini and comes back as a transcript with speakers and times", :aggregate_failures do
      post interview_transcripts_path(job),
        params: { job_transcript: { file: sound, title: "Hiring manager" } }

      expect(response).to redirect_to(interview_path(job))
      recording = RecordingTranscript.sole
      expect(recording).to have_attributes(kind: "upload", job_application_id: job.id)
      expect(relayed.sole[:audio].sole[:offset]).to eq(0)

      answer(recording, interview)

      transcript = job.transcripts.sole
      expect(transcript.title).to eq("Hiring manager")
      expect(transcript.turns.first).to include("speaker" => "Speaker 1", "at" => 0.4, "text" => include("Tell me"))
      expect(transcript.file).to be_attached
      expect(TranscriptSpeakersWorker).to have_received(:perform_async).with(transcript.id)
    end

    it "says on the panel that it's being transcribed until it's in" do
      post interview_transcripts_path(job), params: { job_transcript: { file: sound } }

      get interview_path(job)

      expect(response.body).to include("transcribing…")
    end
  end
end

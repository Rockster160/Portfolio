require "rails_helper"

RSpec.describe "Familiar app transcriptions", type: :request do
  let(:user) { User.me }
  let(:token) { AppDevice.issue!(user, name: "Watch").last }
  let(:headers) { { "Authorization" => "Bearer #{token}" } }
  let(:audio) {
    file = Tempfile.new(["voice", ".m4a"])
    file.write("not really audio")
    file.rewind
    Rack::Test::UploadedFile.new(file.path, "audio/mp4")
  }
  let(:transcriber) { instance_double(OpenAI::Audio) }

  before {
    allow(OpenAI::Client).to receive(:new).and_return(instance_double(OpenAI::Client, audio: transcriber))
  }

  it "gives back the words, heard with what came before, and counts what it cost", :aggregate_failures do
    allow(transcriber).to receive(:transcribe).and_return(
      "text"  => " buy  milk ",
      "usage" => { "input_tokens" => 120, "output_tokens" => 4 },
    )

    expect {
      post "/api/ios/transcriptions", params: { file: audio, prompt: "Remind me to" }, headers: headers
    }.to change { FamiliarUsage.voice_transcribe.count }.by(1)

    expect(response.parsed_body).to eq("text" => "buy milk")
    expect(transcriber).to have_received(:transcribe).with(
      parameters: hash_including(model: AppDevices::Transcribe::MODEL, prompt: "Remind me to"),
    )
  end

  it "says so when the words don't come back" do
    allow(transcriber).to receive(:transcribe).and_raise(Faraday::TimeoutError)

    post "/api/ios/transcriptions", params: { file: audio }, headers: headers

    expect(response).to have_http_status(:bad_gateway)
  end
end

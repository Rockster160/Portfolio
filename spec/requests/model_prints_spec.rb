require "rails_helper"

# The Mini slices a model and posts back where it is on the printer.
RSpec.describe "Model prints", type: :request do
  let(:user) { create(:user) }
  let(:conversation) { Conversation.create!(user: user, familiar_theme: :kumoko) }
  let(:headers) { { "X-Mac-Agent-Secret" => "secret" } }
  let(:model) {
    ModelPrints.create!(
      "clip.stl", "solid", user: user, conversation: conversation, timing: :queued, settings: { vase: true }
    )
  }

  before do
    allow(MacAgent).to receive(:valid_secret?) { |given| given == "secret" }
    allow(ModelPrintPlaceWorker).to receive(:perform_async)
    allow(WebPushNotifications).to receive(:send_to_familiar)
    allow_any_instance_of(ActiveStorage::Blob).to receive(:url).and_return("https://example.com/clip")
  end

  def answer(params)
    post "/webhooks/model_prints/#{model.id}", params: params, headers: headers, as: :json
  end

  it "takes the sliced file once", :aggregate_failures do
    2.times { answer({ status: :sliced, path: "clip-17M.gcode", seconds: 1020 }) }

    expect(model.reload).to have_attributes(status: "sliced", path: "clip-17M.gcode", seconds: 1020)
    expect(ModelPrintPlaceWorker).to have_received(:perform_async).with(model.id).once
  end

  it "tells them why it couldn't be sliced", :aggregate_failures do
    answer({ status: :failed, error: "it's too big" })

    expect(model.reload).to be_failed
    expect(conversation.messages.last.body).to eq("Couldn't print **clip**: it's too big")
  end

  it "lists what's still waiting for the Mini" do
    model
    get "/webhooks/model_prints/waiting", headers: headers

    expect(response.parsed_body["jobs"]).to eq([{
      "id"        => model.id,
      "name"      => "clip",
      "extension" => ".stl",
      "url"       => "https://example.com/clip",
      "settings"  => { "vase" => true },
    }])
  end

  it "refuses anyone without the secret" do
    get "/webhooks/model_prints/waiting"

    expect(response).to have_http_status(:unauthorized)
  end
end

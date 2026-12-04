require "rails_helper"

# A Claude session on the Mini handing a Jil change to the drafter
# (bin/jil-draft), so it arrives as a card to approve instead of a script.
RSpec.describe "Jil drafts from the Mini", type: :request do
  let(:user) { User.me }
  let!(:convo) {
    user.byte_conversations.create!(mode: :buddy, name: "Byte", last_message_at: Time.current)
  }
  let(:build) {
    FeatureBuild.create!(
      user: user, title: "Gone mode", request: "offer Gone", status: :running, byte_conversation: convo,
    )
  }
  let!(:task) { user.tasks.create!(name: "HASS Fan", code: "x = Global.return(\"ok\")::String") }

  before do
    allow(JilDraftWorker).to receive(:perform_async)
    allow(ByteLocal).to receive(:valid_secret?).and_return(false)
    allow(ByteLocal).to receive(:valid_secret?).with("shh").and_return(true)
  end

  it "starts a draft in the build's thread against the task it names", :aggregate_failures do
    post "/webhooks/byte/jil_drafts",
      params:  { build_id: build.id, task: "hass fan", request: "Return true or false, not the message." },
      as:      :json,
      headers: { "X-Byte-Secret" => "shh" }

    draft = JilDraft.last
    expect(response.parsed_body).to include("ok" => true, "id" => draft.id, "task_id" => task.id)
    expect(draft).to have_attributes(user: user, byte_conversation: convo, task: task, status: "drafting")
    expect(JilDraftWorker).to have_received(:perform_async).with(draft.id, a_string_including("Return true or false"))
    expect(task.reload.code).to include("\"ok\"")
  end

  it "keeps the branch's Jil schema only when it differs from the deployed one", :aggregate_failures do
    deployed = File.read(Jil::Validator.schema_path)
    branch   = "#{deployed}[Shelf]\n  #count(String:Item)::Numeric\n"
    [branch, deployed].each do |schema|
      post "/webhooks/byte/jil_drafts",
        params:  { build_id: build.id, request: "Count the drinks.", schema: schema },
        as:      :json,
        headers: { "X-Byte-Secret" => "shh" }
    end

    expect(JilDraft.order(:id).map(&:branch_schema)).to eq([branch, nil])
  end

  it "says so when there's no brief" do
    post "/webhooks/byte/jil_drafts", params: { build_id: build.id, request: " " }, as: :json, headers: { "X-Byte-Secret" => "shh" }

    expect(response).to have_http_status(:bad_request)
    expect(JilDraft.count).to eq(0)
  end

  it "is turned away without the Mini's secret" do
    post "/webhooks/byte/jil_drafts", params: { request: "make a task" }, as: :json

    expect(response).to have_http_status(:unauthorized)
    expect(JilDraft.count).to eq(0)
  end
end

require "rails_helper"

# A Claude session on the Mini handing an Arcana change to the drafter
# (bin/spell-draft), so it arrives as a card to approve instead of a script.
RSpec.describe "Spell drafts from the Mini", type: :request do
  let(:user) { User.me }
  let!(:convo) {
    user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current)
  }
  let(:build) {
    FeatureBuild.create!(
      user: user, title: "Gone mode", request: "offer Gone", status: :running, conversation: convo,
    )
  }
  let!(:spell) { user.spells.create!(name: "HASS Fan", code: "x = Universal.return(\"ok\")::String") }

  before do
    allow(ScribeWorker).to receive(:perform_async)
    allow(MacAgent).to receive(:valid_secret?).and_return(false)
    allow(MacAgent).to receive(:valid_secret?).with("shh").and_return(true)
  end

  it "starts a draft in the build's thread against the spell it names", :aggregate_failures do
    post "/webhooks/familiar/spell_drafts",
      params:  { build_id: build.id, spell: "hass fan", request: "Return true or false, not the message." },
      as:      :json,
      headers: { "X-Mac-Agent-Secret" => "shh" }

    draft = SpellDraft.last
    expect(response.parsed_body).to include("ok" => true, "id" => draft.id, "spell_id" => spell.id)
    expect(draft).to have_attributes(user: user, conversation: convo, spell: spell, status: "drafting")
    expect(ScribeWorker).to have_received(:perform_async).with(draft.id, a_string_including("Return true or false"))
    expect(spell.reload.code).to include("\"ok\"")
  end

  it "keeps the branch's Arcana schema only when it differs from the deployed one", :aggregate_failures do
    deployed = File.read(Arcana::Validator.schema_path)
    branch   = "#{deployed}[Shelf]\n  #count(String:Item)::Numeric\n"
    [branch, deployed].each do |schema|
      post "/webhooks/familiar/spell_drafts",
        params:  { build_id: build.id, request: "Count the drinks.", schema: schema },
        as:      :json,
        headers: { "X-Mac-Agent-Secret" => "shh" }
    end

    expect(SpellDraft.order(:id).map(&:branch_schema)).to eq([branch, nil])
  end

  it "says so when there's no brief" do
    post "/webhooks/familiar/spell_drafts", params: { build_id: build.id, request: " " }, as: :json, headers: { "X-Mac-Agent-Secret" => "shh" }

    expect(response).to have_http_status(:bad_request)
    expect(SpellDraft.count).to eq(0)
  end

  it "is turned away without the Mini's secret" do
    post "/webhooks/familiar/spell_drafts", params: { request: "make a spell" }, as: :json

    expect(response).to have_http_status(:unauthorized)
    expect(SpellDraft.count).to eq(0)
  end
end

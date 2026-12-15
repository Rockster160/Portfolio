require "rails_helper"

# The quick-action chips seed a Familiar turn with a prompt that names the context
# sections to read. A person without chores is never sent after the chore
# sections, since `get_context` won't offer them.
RSpec.describe Familiar::QuickActionsController, type: :controller do
  let(:user) { User.me }
  let(:conversation) { user.conversations.create!(mode: :familiar) }

  def seed(kind, **params)
    post(:create, params: { kind: kind, conversation_id: conversation.id, **params })
    conversation.messages.where("metadata ->> 'kind' = ?", "familiar_invocation").last&.body.to_s
  end

  before do
    allow(MacAgent).to receive(:deliver).and_return(nil)
    allow(FamiliarDeliverWorker).to receive(:perform_async)
    sign_in user
  end

  it "keeps the chore sections out of the seeds for a person without chores", :aggregate_failures do
    allow(Familiar::Features).to receive(:enabled?).and_call_original
    allow(Familiar::Features).to receive(:enabled?).with(user, :chores).and_return(false)

    suggest = seed("suggest")
    expect(suggest).not_to include("chores_pending_today", "chores_done_today", "chores_hot_picks")
    expect(suggest).to match(/1\. `today_agenda`/)
    expect(suggest).to include("stashed_ideas")
    expect(seed("affirmation")).not_to include("chores_done_today")
    expect(seed("suggest", category: "home")).not_to include("chores_pending_today")
  end

  it "leads the owner's seeds with the chore sections", :aggregate_failures do
    suggest = seed("suggest")
    expect(suggest).to include("chores_hot_picks")
    expect(suggest).to match(/1\. `chores_pending_today`/)
    expect(seed("affirmation")).to include("chores_done_today")
    expect(seed("suggest", category: "home")).to include("chores_pending_today")
  end

  it "lets anyone who can open Familiar arm the stash, and refuses everyone else" do
    eve = create(:user, id: 4)
    convo = eve.conversations.create!(mode: :familiar)
    sign_in eve

    post :create, params: { kind: :stash, category: :home, conversation_id: convo.id }

    expect(response).to be_successful
    expect(Familiar::Stash.armed_category(convo.reload)).to eq("home")

    sign_in create(:user)
    post :create, params: { kind: :stash, category: :home, conversation_id: convo.id }

    expect(response).to have_http_status(:forbidden)
  end
end

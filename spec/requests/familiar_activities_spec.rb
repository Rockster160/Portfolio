require "rails_helper"

RSpec.describe "Familiar activity", type: :request do
  let(:user) { User.me }
  let(:password) { "password123" }
  let(:convo) { Conversation.create!(user: user, mode: :familiar, name: "Kitchen") }

  before { allow(ActionEventNotifier).to receive(:notify) }

  def sign_in(as)
    as.update!(password: password, password_confirmation: password)
    post "/login", params: { user: { username: as.username, password: password } }
  end

  def logged(owner, name)
    ctx = Familiar::TalentContext.new(owner, conversation: (convo if owner == user))
    outcome = Familiar::Talents.dispatch(Familiar::Talents[:log_event], { name: name }, ctx)
    FamiliarActivity.find(outcome[:activity_id])
  end

  it "lists their own activity newest first and dispels one", :aggregate_failures do
    older = logged(user, "Sandbox coffee")
    newer = logged(user, "Sandbox tea")
    logged(create(:user), "Sandbox stranger")
    sign_in(user)

    get "/familiar/activity"
    expect(response).to have_http_status(:ok)
    expect(response.body.index("Sandbox tea")).to be < response.body.index("Sandbox coffee")
    expect(response.body).not_to include("Sandbox stranger")
    expect(response.body).to include(familiar_activity_dispel_path(older), familiar_activity_dispel_path(newer))

    post familiar_activity_dispel_path(newer)
    expect(response).to redirect_to(familiar_activities_path)
    expect(newer.reload.dispelled_at).to be_present
    expect(ActionEvent.where(user: user).pluck(:name)).to eq(["Sandbox coffee"])

    get "/familiar/activity", params: { dispellable: 1 }
    expect(response.body).not_to include(familiar_activity_dispel_path(newer))
  end

  it "does not dispel someone else's" do
    theirs = logged(create(:user), "Sandbox stranger")
    sign_in(user)

    post familiar_activity_dispel_path(theirs)

    expect(theirs.reload.dispelled_at).to be_nil
  end

  it "is closed to an account without Familiar" do
    sign_in(create(:user))

    get "/familiar/activity"

    expect(response).to have_http_status(:forbidden)
  end
end

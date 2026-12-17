require "rails_helper"

RSpec.describe "Feature roles", type: :request do
  let(:owner) { User.me }
  let(:person) { create(:user) }

  describe "the roles page" do
    before { sign_in(owner) }

    it "makes a role, sets its flags, and hands it to a person", :aggregate_failures do
      post system_feature_roles_path, params: { feature_role: { name: "Testers" } }, as: :json
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["html"]).to include("Testers")
      role = FeatureRole.find_by!(name: "Testers")

      patch system_feature_role_path(role), params: { feature_role: { flag: :invoke, held: true } }, as: :json
      expect(response.parsed_body["flags"]).to eq(["invoke"])

      post holders_system_feature_role_path(role), params: { username: person.username }, as: :json
      expect(response.parsed_body["username"]).to eq(person.username)
      expect(person.reload.feature?(:invoke)).to be(true)

      get system_feature_roles_path
      expect(response.body).to include("Testers", person.username)

      delete holder_system_feature_role_path(role, user_id: person.id), as: :json
      expect(person.reload.feature?(:invoke)).to be(false)
    end

    it "says why a flag that doesn't exist was refused" do
      role = FeatureRole.create!(name: "Testers")

      patch system_feature_role_path(role), params: { feature_role: { flag: :nope, held: true } }, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["message"]).to include("nope")
    end
  end

  it "is not there for anyone else" do
    sign_in(person)

    get "/system/feature_roles"
    post "/system/feature_roles", params: { feature_role: { name: "Mine" } }, as: :json

    expect(FeatureRole.count).to eq(0)
  end

  describe "the Invoke kind on the agenda" do
    let(:agenda) { create(:agenda, user: person) }

    before { sign_in(person) }

    def add_invocation
      post agenda_items_path, params: {
        agenda_item: {
          agenda_id:             agenda.id,
          name:                  "Morning",
          kind:                  :invocation,
          start_at:              1.hour.from_now.to_i,
          invocation_expression: "goodMorning",
        },
      }, as: :json
    end

    it "is refused without the flag" do
      add_invocation

      expect(response).to have_http_status(:forbidden)
      expect(AgendaItem.where(kind: :invocation)).to be_empty
    end

    it "is made with the flag" do
      role = FeatureRole.create!(name: "Testers", flags: [:invoke])
      UserFeatureRole.create!(user: person, feature_role: role)

      add_invocation

      expect(response).to have_http_status(:ok)
      expect(AgendaItem.where(kind: :invocation).count).to eq(1)
    end

    it "keeps the button off the page without the flag" do
      get agendas_path

      expect(response.body).to include(%(data-kind="task"))
      expect(response.body).not_to include(%(data-kind="invocation"))
    end
  end
end

require "rails_helper"

# Building a ritual from the panel. The fields come from the talent registry,
# and the server runs the same `Familiar::Rituals.sanitize` a ritual saved in
# conversation goes through - including each talent's own `confirm`, so a step
# naming a chore nobody has is refused rather than saved broken.
RSpec.describe "Building a ritual", type: :request do
  let(:user) { User.me }
  let!(:chore) { create(:chore, created_by_user: user, name: "Load Dishes", recurrence: { "freq" => "daily" }) }

  def sign_in
    user.update!(password: "password123", password_confirmation: "password123")
    host! "familiar.example.com"
    post login_path, params: { user: { username: user.username, password: "password123" } }
  end

  before { sign_in }

  def json = response.parsed_body

  describe "GET /familiar/rituals/talents" do
    before { get "/familiar/rituals/talents" }

    def talent(name) = json["talents"].find { |t| t["name"] == name }

    # `ritual_step: false` declares a talent whose whole value is one moment, and an
    # :object arg is a shape a field can't hold; neither is offered.
    it "offers the talents a ritual can replay, with each argument's type and need", :aggregate_failures do
      expect(response).to have_http_status(:ok)
      names = json["talents"].pluck("name")
      expect(names).to include("complete_chore")
      expect(names).not_to include("request_feature", "answer_summons")

      arg = talent("complete_chore")["args"].find { |a| a["key"] == "chore" }
      expect(arg).to include("type" => "string", "required" => true)
      expect(arg["description"]).to be_present

      # The descriptions are written for the model; one line is what fits in a list.
      blurbs = json["talents"].filter_map { |t| t["description"] }
      expect(blurbs.map(&:length).max).to be <= 140
    end

    # Seconds-or-minutes is offered as one duration field, and the optional
    # arguments fold away so a form reads as one decision rather than ten.
    it "turns a length into one duration field and folds the optional arguments", :aggregate_failures do
      args = talent("set_timer")["args"]
      expect(args.pluck("key")).to include("seconds")
      expect(args.pluck("key")).not_to include("minutes")
      expect(args.find { |a| a["key"] == "seconds" }).to include("type" => "duration", "unit" => "seconds")
      expect(args.find { |a| a["key"] == "break_minutes" }).to include("type" => "duration", "unit" => "minutes")

      expect(args.reject { |a| a["advanced"] }.pluck("key")).to eq(["seconds"])
      expect(args.select { |a| a["advanced"] }.pluck("key")).to include("label", "repeat", "stop_when", "break_minutes")
      expect(talent("complete_chore")["args"].reject { |a| a["advanced"] }.pluck("key")).to eq(["chore"])

      # Folding everything would leave a form with nothing on it.
      loose = json["talents"].find { |t|
        t["args"].any? && t["args"].none? { |a| a["required"] || %w[seconds minutes duration].include?(a["key"]) }
      }
      expect(loose["args"].select { |a| a["advanced"] }).to be_empty
    end
  end

  describe "POST /familiar/rituals with steps" do
    it "saves one built out of them" do
      post "/familiar/rituals", params: {
        name:  "Kitchen reset",
        steps: [{ talent_name: "complete_chore", payload: { chore: "Load Dishes" } }],
      }, as: :json

      expect(response).to have_http_status(:created)
      expect(Ritual.find(json["id"]).steps.first["talent_name"]).to eq("complete_chore")
    end

    it "takes several steps in the order they were added" do
      post "/familiar/rituals", params: {
        name:  "Wind down",
        steps: [
          { talent_name: "set_timer", payload: { seconds: 60, then_continue: true } },
          { talent_name: "complete_chore", payload: { chore: "Load Dishes" } },
        ],
      }, as: :json

      expect(response).to have_http_status(:created)
      expect(Ritual.find(json["id"]).steps.pluck("talent_name")).to eq(%w[set_timer complete_chore])
    end

    # The whole reason this goes through sanitize rather than straight into the
    # column: the talent's own `confirm` is what knows whether the name resolves,
    # and it says so in a sentence worth showing.
    it "refuses a step naming something that isn't there, in the talent's words" do
      post "/familiar/rituals", params: {
        name:  "Nope",
        steps: [{ talent_name: "complete_chore", payload: { chore: "Polish the Zeppelin" } }],
      }, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(json["errors"].join).to match(/zeppelin/i)
      expect(Ritual.where(name: "Nope")).to be_empty
    end

    it "refuses a talent that can't be replayed, a missing name, and a name already taken" do
      user.rituals.create!(
        name: "Kitchen reset", steps: [Ritual.step("complete_chore", { chore: "Load Dishes" })],
      )
      chore_step = { talent_name: "complete_chore", payload: { chore: "Load Dishes" } }

      [
        { name: "Nope", steps: [{ talent_name: "request_feature", payload: { title: "a", body: "b" } }] },
        { steps: [chore_step] },
        { name: "kitchen RESET", steps: [chore_step] },
      ].each do |params|
        expect { post "/familiar/rituals", params: params, as: :json }.not_to change(Ritual, :count)
        expect(response).to have_http_status(:unprocessable_entity), params.to_s
        expect(json["errors"]).to be_present
      end
    end

    # Wrapping an Arcana automation is the same endpoint and still works off a spell
    # id alone, since there is nothing to fill in.
    it "still wraps an Arcana automation as a one-step button" do
      spell = user.spells.create!(name: "Fan High", attunement: "fan-high", familiar_enabled: true, code: "")

      post "/familiar/rituals", params: { spell_id: spell.id }, as: :json

      expect(response).to have_http_status(:created)
      expect(Ritual.find(json["id"]).steps.first["talent_name"]).to eq("invoke_spell")
    end
  end

  describe "PATCH /familiar/rituals/:id/steps" do
    let!(:ritual) {
      user.rituals.create!(
        name:  "Kitchen reset",
        steps: [Ritual.step("complete_chore", { chore: "Load Dishes" })],
      )
    }

    it "appends a new step beside the ones already saved" do
      patch "/familiar/rituals/#{ritual.id}/steps", params: {
        steps: [
          { index: 0, count: 1 },
          { talent_name: "set_timer", payload: { seconds: 60, then_continue: true } },
        ],
      }, as: :json

      expect(response).to have_http_status(:ok)
      expect(ritual.reload.steps.pluck("talent_name")).to eq(%w[complete_chore set_timer])
    end

    it "puts a new step wherever it was sent" do
      patch "/familiar/rituals/#{ritual.id}/steps", params: {
        steps: [
          { talent_name: "set_timer", payload: { seconds: 60, then_continue: true } },
          { index: 0, count: 1 },
        ],
      }, as: :json

      expect(ritual.reload.steps.pluck("talent_name")).to eq(%w[set_timer complete_chore])
    end

    it "refuses a new step that doesn't resolve and leaves the ritual alone" do
      patch "/familiar/rituals/#{ritual.id}/steps", params: {
        steps: [
          { index: 0, count: 1 },
          { talent_name: "complete_chore", payload: { chore: "Polish the Zeppelin" } },
        ],
      }, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(ritual.reload.steps.length).to eq(1)
    end

    # A kept step rides through as it was stored and is never re-checked, so a
    # ritual that has gone stale can still be reordered and pruned.
    it "lets a stale ritual be rearranged" do
      stale = [
        Ritual.step("complete_chore", { chore: "Load Dishes" }),
        Ritual.step("complete_chore", { chore: "A Chore Nobody Has" }),
      ]
      # Past the model, deliberately: the point is a ritual that could not be
      # saved as it stands and still has to be rearrangeable.
      ritual.update_column(:steps, stale) # rubocop:disable Rails/SkipsModelValidations

      patch "/familiar/rituals/#{ritual.id}/steps", params: {
        steps: [{ index: 1, count: 1 }, { index: 0, count: 1 }],
      }, as: :json

      expect(response).to have_http_status(:ok)
      expect(ritual.reload.steps.map { |s| s.dig("payload", "chore") }).to eq(["A Chore Nobody Has", "Load Dishes"])
    end

    it "still refuses to empty one out" do
      patch "/familiar/rituals/#{ritual.id}/steps", params: { steps: [] }, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(ritual.reload.steps.length).to eq(1)
    end
  end
end

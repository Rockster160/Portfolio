require "rails_helper"

RSpec.describe "Summons search questions", type: :request do
  let(:user) { create(:user) }
  let!(:dragon) { user.action_events.create!(name: "Print", notes: "Dragon", timestamp: 1.day.ago) }
  let!(:benchy) { user.action_events.create!(name: "Print", notes: "Benchy", timestamp: 1.hour.ago) }
  let!(:fruit) { user.action_events.create!(name: "Food", notes: "Dragon fruit", timestamp: 1.hour.ago) }

  before { allow(::Arcana).to receive(:invoke).and_return(true) }

  describe "the box's search" do
    it "answers with the matches drawn from the question's templates" do
      sign_in(user)
      get search_summons_index_path(query: "action_events:print", term: "dragon", title: "**{notes}**"),
        headers: { "Accept" => "application/json" }

      expect(response).to have_http_status(:ok)
      results = response.parsed_body["results"]
      expect(results.pluck("id")).to eq([dragon.id])
      expect(results.first).to include("title" => "Dragon", "title_html" => "<strong>Dragon</strong>")
    end
  end

  describe "a search signed for someone else" do
    let(:owner) { create(:user) }
    let!(:theirs) { create(:box, user: owner, name: "Yoga Room") }
    let!(:mine) { create(:box, user: user, name: "Yoga Mat") }

    def search(query, as:)
      sign_in(user)
      get search_summons_index_path(query: query, term: "yoga", as: as), headers: { "Accept" => "application/json" }
      response.parsed_body["results"].pluck("title")
    end

    it "looks through the records of whoever it was signed for" do
      expect(search("boxes:", as: SummonsSearch.sign(owner, "boxes:"))).to eq(["Yoga Room"])
    end

    it "falls back to their own records for any other search" do
      expect(search("boxes:name:yoga", as: SummonsSearch.sign(owner, "boxes:"))).to eq(["Yoga Mat"])
      expect(search("boxes:", as: "forged")).to eq(["Yoga Mat"])
    end
  end

  describe "answering on the page" do
    let(:summons) {
      user.summonses.create!(question: "Printed", answer_type: :single, options: [
        { "type" => "search", "question" => "Which?", "query" => "action_events:print", "title" => "{notes}" },
        { "type" => "search", "question" => "Also", "query" => "action_events:print", "multiple" => true },
      ])
    }

    it "renders a search box carrying its settings" do
      sign_in(user)
      get summons_path(summons)

      expect(response.body).to include("summons-search-field", "action_events:print")
    end

    it "saves each pick as its id and the record's own title" do
      sign_in(user)
      patch summons_path(summons), params: {
        summons: {
          response: {
            "Which?" => { "id" => dragon.id, "title" => "made up" },
            "Also"   => [{ "id" => benchy.id, "title" => "x" }, { "id" => dragon.id, "title" => "y" }],
          },
        },
      }

      expect(summons.reload.response).to eq(
        "Which?" => { "id" => dragon.id, "title" => "Dragon" },
        "Also"   => [{ "id" => benchy.id, "title" => "Print" }, { "id" => dragon.id, "title" => "Print" }],
      )
    end

    it "drops a pick the question would never have offered" do
      sign_in(user)
      patch summons_path(summons), params: {
        summons: { response: { "Which?" => { "id" => fruit.id, "title" => "Dragon fruit" }, "Also" => "" } },
      }

      expect(summons.reload.response).to eq("Which?" => nil, "Also" => [])
    end
  end
end

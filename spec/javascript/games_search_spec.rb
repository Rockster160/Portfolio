require "rails_helper"

# The games search runs in the page as it's typed and on the server for a
# link, so the two have to find the same games.
RSpec.describe "Games search" do
  let(:user) { create(:user) }
  let(:template) {
    user.game_templates.create!(name: "Wingspan", aliases: ["Birds"], tags: ["chill", "engine building"])
  }
  let(:queries) { ["chill", "CHILL", "birds chill", "engine", "wing", "chill party", "", "  "] }

  let(:found) {
    JsRunner.eval_module(
      <<~JS,
        const { matchesQuery } = await import(#{Rails.root.join("app/javascript/src/pages/games/util.js").to_s.to_json});
        const texts = #{[template.name, *template.aliases, *template.tags].to_json};
        const queries = #{queries.to_json};
        process.stdout.write(JSON.stringify(queries.map((query) => matchesQuery(texts, query))));
      JS
    )
  }

  it "finds a game by the same words in the page as on the server" do
    expect(found).to eq(queries.map { |query| template.matches?(query) })
    expect(found).to eq([true, true, true, true, true, false, true, true])
  end
end

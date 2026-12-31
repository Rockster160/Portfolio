require "rails_helper"

RSpec.describe "Menu", type: :request do
  let(:user) { User.me }
  let(:json) { response.parsed_body }

  before { sign_in(user) }

  def dish(name, course: :entree, **attrs)
    MenuDish.create!(user: Menu.owner(user), name: name, course: course, **attrs)
  end

  it "renders the page with the board in it" do
    get "/menu"

    expect(response).to have_http_status(:ok)
    expect(response.body).to include('id="menu-bootstrap"')
  end

  it "adds a dish from a typed name" do
    post "/menu/dishes", params: { dish: { name: "  Salmon ", course: "entree" } }, as: :json

    expect(json).to include("name" => "Salmon", "course" => "entree", "meals" => ["dinner"])
  end

  it "keeps only the menu's own dishes in side groups" do
    salmon = dish("Salmon")
    rice = dish("Rice", course: :side)
    stranger = MenuDish.create!(user: create(:user), name: "Elsewhere", course: :side)

    groups = [[rice.id, stranger.id], [stranger.id]]
    patch "/menu/dishes/#{salmon.id}", params: { dish: { side_groups: groups } }, as: :json

    expect(json["side_groups"]).to eq([[rice.id]])
  end

  it "rolls a week of meals" do
    dish("Salmon", meals: %w[dinner])

    week = { scope: "week", date: "2026-12-20", start: "2026-12-20", days: 7 }
    post "/menu/roll", params: week, as: :json

    expect(json["days"].length).to eq(7)
    expect(json["days"].map { |day| day["meals"].first["dish_id"] }.uniq.compact.length).to eq(1)
  end

  it "puts a missing ingredient on the Pantry's list only when asked" do
    list = user.lists.create!(name: "Groceries")
    ListBuilder.create!(user: user, list: list, name: "Pantry", items: [{ name: "Rice", stock: 0 }])

    post "/menu/shopping", params: { name: "Rice" }, as: :json

    expect(json).to include("list_id" => list.id, "on_list" => true)
    expect(list.list_items.pluck(:name)).to include("Rice")
  end

  it "lists each ingredient once with why it's counted, and marks one" do
    dish("Salmon", ingredients: "2 Salmon fillets\n1 Lemon")
    dish("Tacos", ingredients: "1 lb Ground beef\n1 Lemon")

    patch "/menu/ingredients", params: { name: "Lemon", assume: "always" }, as: :json

    lemon = json["items"].find { |item| item["name"] == "Lemon" }
    expect(lemon).to include("dishes" => ["Salmon", "Tacos"], "on_hand" => true, "assume" => "always")
    expect(json["items"].pluck("name")).to eq(["Ground beef", "Lemon", "Salmon fillets"])
  end

  it "sets today's energy" do
    patch "/menu/energy", params: { energy: "low" }, as: :json

    expect(json["energy"]).to eq(1)
    expect(Energy.current(user)).to eq(1)
  end
end

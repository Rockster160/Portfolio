require "rails_helper"

RSpec.describe "Stock and meal pages' old addresses", type: :request do
  it "lives at /stock and /meals" do
    expect(list_builders_path).to eq("/stock")
    expect(list_builder_path("drinks")).to eq("/stock/drinks")
    expect(meal_builders_path).to eq("/meals")
    expect(meal_builder_path("food")).to eq("/meals/food")
  end

  it "sends a page from the old address to the same page at the new one", :aggregate_failures do
    get "/jarvis/list_builders/drinks?q=sprite"
    expect(response).to have_http_status(308)
    expect(response).to redirect_to("/stock/drinks?q=sprite")

    get "/jarvis/list_builders"
    expect(response).to redirect_to("/stock")

    get "/jarvis/list_builders/drinks.json"
    expect(response).to redirect_to("/stock/drinks.json")

    get "/jarvis/meal_builders/food?q=toast"
    expect(response).to have_http_status(308)
    expect(response).to redirect_to("/meals/food?q=toast")

    get "/jarvis/meal_builders"
    expect(response).to redirect_to("/meals")

    get "/jarvis/meal_builders/food/edit"
    expect(response).to redirect_to("/meals/food/edit")
  end

  it "keeps a write's method on its way to the new address", :aggregate_failures do
    patch "/jarvis/list_builders/drinks/update_stock", params: { stock: { "Sprite Zero" => 12 } }
    expect(response).to have_http_status(308)
    expect(response).to redirect_to("/stock/drinks/update_stock")

    patch "/jarvis/meal_builders/food", params: { meal_builder: { name: "Food" } }
    expect(response).to have_http_status(308)
    expect(response).to redirect_to("/meals/food")
  end
end

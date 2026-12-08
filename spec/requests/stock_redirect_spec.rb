require "rails_helper"

RSpec.describe "Stock pages' old address", type: :request do
  it "lives at /stock" do
    expect(list_builders_path).to eq("/stock")
    expect(list_builder_path("drinks")).to eq("/stock/drinks")
  end

  it "sends a page from the old address to the same page at the new one", :aggregate_failures do
    get "/jarvis/list_builders/drinks?q=sprite"
    expect(response).to have_http_status(308)
    expect(response).to redirect_to("/stock/drinks?q=sprite")

    get "/jarvis/list_builders"
    expect(response).to redirect_to("/stock")

    get "/jarvis/list_builders/drinks.json"
    expect(response).to redirect_to("/stock/drinks.json")
  end

  it "keeps a write's method on its way to the new address" do
    patch "/jarvis/list_builders/drinks/update_stock", params: { stock: { "Sprite Zero" => 12 } }

    expect(response).to have_http_status(308)
    expect(response).to redirect_to("/stock/drinks/update_stock")
  end
end

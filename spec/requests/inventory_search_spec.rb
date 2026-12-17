require "rails_helper"

# The search box in the Inventory app. It has to find a thing the way a person
# remembers it: part of a word, the other plural, a typo, a room plus a thing,
# or the handle printed on a label.
RSpec.describe "Inventory search", type: :request do
  let(:user) { create(:user) }
  let!(:garage) { create(:box, user: user, name: "Garage") }
  let!(:drawer) { create(:box, user: user, name: "Fastener Drawer", parent: garage) }
  let!(:nails) { create(:box, user: user, name: "Finishing Nails", parent: drawer) }
  let!(:hammer) { create(:box, user: user, name: "Claw Hammer", parent: garage, notes: "for nail pulling") }
  let!(:attic) { create(:box, user: user, name: "Attic") }
  let!(:lights) { create(:box, user: user, name: "Christmas Lights", parent: attic) }

  before { sign_in(user) }

  def search(q, **params)
    get inventory_boxes_path, params: { q: q, **params }, headers: { "ACCEPT" => "application/json" }
    expect(response).to have_http_status(:ok)
    response.parsed_body
  end

  def names(q, **params)
    search(q, **params)["data"].pluck("name")
  end

  it "finds a thing by part of its name, either plural, name before notes" do
    expect(names("nail")).to eq(["Finishing Nails", "Claw Hammer"])
    expect(names("NAILS")).to eq(["Finishing Nails", "Claw Hammer"])
    expect(names("finish")).to eq(["Finishing Nails"])
  end

  it "finds containers as well as the things in them" do
    expect(names("drawer")).to eq(["Fastener Drawer"])
  end

  it "narrows by the path without listing everything under a box" do
    expect(names("garage nails")).to eq(["Finishing Nails", "Claw Hammer"])
    expect(names("attic nails")).to be_empty
    expect(names("garage")).to eq(["Garage"])
  end

  it "searches only inside the chosen box when given one" do
    expect(names("nail", within: drawer.param_key)).to eq(["Finishing Nails"])
    expect(names("lights", within: garage.param_key)).to be_empty
  end

  it "finds a box by the handle on its label" do
    expect(names("##{lights.param_key.downcase}")).to eq(["Christmas Lights"])
  end

  it "offers the closest names, marked as a guess, when a typo matches nothing" do
    body = search("hamer")

    expect(body["near"]).to be(true)
    expect(body["data"].pluck("name")).to eq(["Claw Hammer"])
  end

  it "returns where each result lives, with links up the path" do
    row = search("finishing")["data"].first

    expect(row["hierarchy"]).to eq("Garage > Fastener Drawer > Finishing Nails")
    expect(row["hierarchy_ids"]).to eq([garage.param_key, drawer.param_key])
  end

  it "never shows another person's boxes" do
    create(:box, user: create(:user), name: "Roofing Nails")

    expect(names("nails")).not_to include("Roofing Nails")
  end

  it "offers a box's own page its trail to narrow by, and the whole inventory none" do
    get box_path(drawer.param_key)
    crumbs = JSON.parse(Nokogiri::HTML(response.body).at_css("#search-modal")["data-page-crumbs"])
    expect(crumbs).to eq([
      { "id" => garage.param_key, "name" => "Garage" },
      { "id" => drawer.param_key, "name" => "Fastener Drawer" },
    ])

    get inventory_path
    expect(Nokogiri::HTML(response.body).at_css("#search-modal")["data-page-crumbs"]).to eq("[]")
  end

  it "takes punctuation and wildcards as plain text" do
    expect(names("%")).to be_empty
    expect(names("nails!")).to eq(["Finishing Nails", "Claw Hammer"])
  end
end

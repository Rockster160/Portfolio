require "rails_helper"

# The Inventory app for somebody a box is shared with, and the Sharing section
# for its owner.
RSpec.describe "Inventory sharing", type: :request do
  let(:owner) { create(:user) }
  let(:viewer) { create(:user) }
  let(:editor) { create(:user) }

  let!(:garage) { create(:box, user: owner, name: "Garage") }
  let!(:shelf) { create(:box, user: owner, name: "Shelf", parent: garage) }
  let!(:gifts) { create(:box, user: owner, name: "Gifts", parent: garage) }
  let!(:attic) { create(:box, user: owner, name: "Attic") }
  let(:json) { { "ACCEPT" => "application/json" } }

  before {
    owner.contacts.create!(name: "Viewer", friend: viewer)
    owner.contacts.create!(name: "Editor", friend: editor)
    share(garage, viewer => :viewer, editor => :editor)
    share(gifts, {})
  }

  def share(box, levels)
    sharing = BoxSharing.new(Box.find(box.param_key))
    sharing.customize!
    [viewer, editor].each { |person| sharing.set!("", user_id: person.id) } if box.parent_key
    levels.each { |person, level| sharing.set!(level, user_id: person.id) }
  end

  def error
    response.parsed_body["error"]
  end

  context "when it's shared to view" do
    before { sign_in(viewer) }

    it "shows the shared box and leaves out what's hidden in it" do
      get inventory_path
      expect(response.body).to include("Garage")
      expect(response.body).not_to include("Attic")

      get inventory_box_path(garage.param_key)
      expect(response.body).to include("Shelf").and include("data-access=\"viewer\"")
      expect(response.body).not_to include("Gifts")

      get batch_inventory_boxes_path, params: { ids: [garage, gifts].map(&:param_key).join(",") }, headers: json
      expect(response.parsed_body["data"].transform_values { |rows| rows.pluck("name") }).to eq(garage.param_key => ["Shelf"])

      get inventory_boxes_path, params: { q: "gifts" }, headers: json
      expect(response.parsed_body["data"]).to be_empty
    end

    it "opens a shared box's link and not a hidden one's" do
      get box_path(shelf.param_key)
      expect(response).to have_http_status(:ok)

      [gifts, attic].each { |box|
        get box_path(box.param_key), headers: json
        expect(response).to have_http_status(:not_found)
        get inventory_box_path(box.param_key), headers: json
        expect(response).to have_http_status(:not_found)
      }
    end

    it "changes nothing" do
      placed = shelf.reload.sort_order
      post inventory_path, params: { name: "Mine", parent_key: shelf.param_key }, headers: json
      expect(error).to eq("You can only look at Shelf")
      patch inventory_path, params: { box_id: shelf.param_key, name: "Renamed" }, headers: json
      expect(error).to eq("You can only look at Shelf")
      delete inventory_path, params: { box_id: shelf.param_key }, headers: json
      expect(error).to eq("You can only look at Shelf")
      patch inventory_path, params: { parent_key: garage.param_key, child_ids: [shelf.param_key] }, headers: json
      delete remove_image_inventory_path, params: { box_id: shelf.param_key, image_id: 1 }, headers: json
      expect(error).to eq("You can only look at Shelf")

      expect(shelf.reload).to have_attributes(name: "Shelf", sort_order: placed)
      expect(Box.where(name: "Mine")).to be_empty
    end
  end

  context "when it's shared to edit" do
    before { sign_in(editor) }

    it "files into it as part of the owner's inventory" do
      post inventory_path, params: { name: "Rope", parent_key: shelf.param_key }, headers: json

      rope = Box.find_by!(name: "Rope")
      expect(rope).to have_attributes(user_id: owner.id, parent_key: shelf.param_key)
      expect(rope.access_for(viewer)).to eq(:viewer)
      expect(response.parsed_body["data"]).to include("access" => "editor")
      expect(response.parsed_body["data"].keys).not_to include("viewer_ids", "editor_ids", "own_sharing")
    end

    it "moves things around inside, and never out of what's shared" do
      hook = create(:box, user: owner, name: "Hook", parent: garage)
      patch inventory_path, params: { box_id: hook.param_key, parent_key: shelf.param_key }, headers: json
      expect(hook.reload.parent_key).to eq(shelf.param_key)

      patch inventory_path, params: { box_id: hook.param_key, parent_key: "" }, headers: json
      expect(error).to match(/\AOnly .+ can take Hook out to the top level\z/)
      patch inventory_path, params: { box_id: hook.param_key, parent_key: gifts.param_key }, headers: json
      expect(error).to eq("That box isn't in the inventory any more")
      mine = create(:box, user: editor, name: "My Box")
      patch inventory_path, params: { box_id: hook.param_key, parent_key: mine.param_key }, headers: json
      expect(error).to include("two people's inventories")

      expect(hook.reload.parent_key).to eq(shelf.param_key)
    end

    it "removes a box, unless something in it isn't theirs to remove" do
      delete inventory_path, params: { box_id: garage.param_key }, headers: json
      expect(error).to match(/\AOnly .+ can remove Garage\z/)
      expect(Box.exists?(gifts.param_key)).to be(true)

      delete inventory_path, params: { box_id: shelf.param_key }, headers: json
      expect(response).to have_http_status(:ok)
      expect(Box.exists?(shelf.param_key)).to be(false)
    end

    it "has no say in the sharing" do
      get inventory_box_sharing_path(garage.param_key), headers: json
      expect(response).to have_http_status(:not_found)
      patch inventory_box_sharing_path(garage.param_key), params: { user_id: viewer.id, permission: :editor }, headers: json
      expect(response).to have_http_status(:not_found)
      expect(garage.reload.access_for(viewer)).to eq(:viewer)
    end
  end

  context "when it's their own" do
    before { sign_in(owner) }

    def options_for(person)
      page = Nokogiri::HTML(response.body)
      page.css("select[data-user-id='#{person.id}'] option").pluck("value")
    end

    it "offers no more than the box it is in, and saves each change" do
      patch inventory_box_sharing_path(shelf.param_key), params: { match: false }
      expect(options_for(viewer)).to eq(["", "viewer"])
      expect(options_for(editor)).to eq(["", "viewer", "editor"])

      patch inventory_box_sharing_path(shelf.param_key), params: { user_id: editor.id, permission: :viewer }
      expect(shelf.reload.access_for(editor)).to eq(:viewer)

      patch inventory_box_sharing_path(shelf.param_key), params: { user_id: viewer.id, permission: :editor }
      expect(response).to have_http_status(:unprocessable_entity)
      expect(error).to eq("It can't be more open than Garage")

      patch inventory_box_sharing_path(shelf.param_key), params: { match: true }
      expect(shelf.reload.access_for(editor)).to eq(:editor)
    end

    it "takes an icon, and nothing that could run or phone home" do
      ["🔦", "ti-flame", "hicon:12", "data:image/webp;base64,AAAA"].each { |icon|
        patch inventory_path, params: { box_id: shelf.param_key, icon: icon }, headers: json
        expect(shelf.reload.icon).to eq(icon)
      }
      ["<svg onload='alert(1)'></svg>", "https://example.com/a.png", "javascript:alert(1)"].each { |icon|
        patch inventory_path, params: { box_id: shelf.param_key, icon: icon }, headers: json
        expect(response).to have_http_status(:unprocessable_entity)
        expect(error).to eq("Icon has to be an emoji, an icon or an image")
      }

      patch inventory_path, params: { box_id: shelf.param_key, icon: "" }, headers: json
      expect(shelf.reload.icon).to be_nil
    end

    it "shows somebody outside the household the picture of an uploaded icon" do
      home = ChoreHousehold.create!(name: "Home", owner_user: owner)
      upload = home.icons.create!(name: "Kit", uploaded_by_user: owner, image_data: "data:image/png;base64,AAAA")
      Box.find(shelf.param_key).update!(icon: "hicon:#{upload.id}")

      expect(Box.find(shelf.param_key).icon_for(owner.reload)).to eq("hicon:#{upload.id}")
      expect(Box.find(shelf.param_key).icon_for(viewer)).to eq(upload.image_data)
    end

    it "sets what the household gets by default" do
      housemate = create(:user)
      ChoreHousehold.create!(name: "Home", owner_user: owner).memberships.create!(user: housemate)
      get inventory_path
      expect(response.body).to include("default-sharing")
      expect(attic.reload.access_for(housemate)).to eq(:editor)

      patch default_sharing_inventory_path, params: { access: :viewer }, headers: json
      expect(response.parsed_body["data"]).to eq("access" => "viewer")
      expect(attic.reload.access_for(housemate)).to eq(:viewer)

      patch default_sharing_inventory_path, params: { access: :owner }, headers: json
      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "shares only with their household and contacts" do
      patch inventory_box_sharing_path(garage.param_key), params: { user_id: create(:user).id, permission: :viewer }
      expect(response).to have_http_status(:unprocessable_entity)
      patch inventory_box_sharing_path(garage.param_key), params: { user_id: viewer.id, permission: :owner }
      expect(response).to have_http_status(:unprocessable_entity)
    end
  end
end

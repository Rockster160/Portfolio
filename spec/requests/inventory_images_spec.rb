require "rails_helper"

# Photos on a box, in the Inventory app. They are put there through a familiar.
RSpec.describe "Inventory photos", type: :request do
  let(:user) { create(:user) }
  let!(:tote) { create(:box, user: user, name: "Camping Tote") }

  before { sign_in(user) }

  it "removes one photo and leaves the rest" do
    keep = tote.images.create!(user: user)
    keep.file.attach(io: StringIO.new("\xFF\xD8keep".b), filename: "keep.jpg", content_type: "image/jpeg")
    drop = tote.images.create!(user: user)
    drop.file.attach(io: StringIO.new("\xFF\xD8drop".b), filename: "drop.jpg", content_type: "image/jpeg")

    delete remove_image_inventory_path, params: { box_id: tote.param_key, image_id: drop.id },
      headers: { "ACCEPT" => "application/json" }

    expect(response).to have_http_status(:ok)
    expect(tote.reload.images.map(&:id)).to eq([keep.id])
  end

  it "says so rather than silently doing nothing when the photo isn't there" do
    delete remove_image_inventory_path, params: { box_id: tote.param_key, image_id: 999_999 },
      headers: { "ACCEPT" => "application/json" }

    expect(response).to have_http_status(:not_found)
  end

  it "does not take a photo off somebody else's box" do
    theirs = create(:box, user: create(:user), name: "Their Tote")
    image = theirs.images.create!(user: theirs.user)
    image.file.attach(io: StringIO.new("\xFF\xD8theirs".b), filename: "t.jpg", content_type: "image/jpeg")

    expect {
      delete remove_image_inventory_path, params: { box_id: theirs.param_key, image_id: image.id },
        headers: { "ACCEPT" => "application/json" }
    }.not_to change(BoxImage, :count)
  end
end

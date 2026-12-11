require "rails_helper"

RSpec.describe ListHtmlChannel, type: :channel do
  let(:user) { User.me }
  let(:list) { List.create!(name: "Before Bed Spec") }
  let(:item) { list.list_items.create!(name: "Dish washer set to delay") }

  before do
    UserList.create!(user: user, list: list, is_owner: true)
    allow(::Arcana).to receive(:invoke)
    stub_connection(current_user: user)
    subscribe(channel_id: "list_#{list.id}")
  end

  it "fires :removed when a box is ticked" do
    perform :receive, { "list_item" => { "id" => item.id, "checked" => true } }

    expect(item.reload.deleted?).to be(true)
    expect(::Arcana).to have_received(:invoke).with(
      user,
      :item,
      hash_including(id: item.id, action: :removed),
      hash_including(auth: :invoke),
    )
  end

  it "fires :added when a ticked box is unticked" do
    item.soft_destroy

    perform :receive, { "list_item" => { "id" => item.id, "checked" => false } }

    expect(item.reload.deleted?).to be(false)
    expect(::Arcana).to have_received(:invoke).with(
      user,
      :item,
      hash_including(id: item.id, action: :added),
      hash_including(auth: :invoke),
    )
  end

  it "refuses a subscription to a list the person isn't on" do
    other = List.create!(name: "Someone Else's Spec")

    subscribe(channel_id: "list_#{other.id}")

    expect(subscription).to be_rejected
  end

  it "changes nothing on an item from another list" do
    other = List.create!(name: "Someone Else's Spec")
    theirs = other.list_items.create!(name: "Not yours")

    perform :receive, { "list_item" => { "id" => theirs.id, "checked" => true } }

    expect(theirs.reload.deleted?).to be(false)
  end

  it "fires :changed when nothing left or joined the list" do
    perform :receive, { "list_item" => { "id" => item.id, "name" => "Renamed" } }

    expect(::Arcana).to have_received(:invoke).with(
      user,
      :item,
      hash_including(id: item.id, action: :changed),
      hash_including(auth: :invoke),
    )
  end
end

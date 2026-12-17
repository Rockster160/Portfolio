require "rails_helper"

RSpec.describe ListChanges do
  let(:user) { User.me }
  let(:list) {
    List.create!(name: "Groceries Spec").tap { |list|
      list.user_lists.create!(user: user, is_owner: true)
    }
  }

  before { allow(::Arcana).to receive(:invoke) }

  def list_change(**attrs)
    { uuid: SecureRandom.uuid, list_id: list.id, pressed_at: Time.current.iso8601(3) }.merge(attrs)
  end

  def apply(**attrs)
    described_class.apply!(user, list_change(**attrs))
  end

  it "adds once however many times the same change arrives", :aggregate_failures do
    add = list_change(kind: "add", name: "Milk")

    first = described_class.apply!(user, add)
    second = described_class.apply!(user, add)

    expect(first).to include(status: :applied)
    expect(second).to include(status: :applied, duplicate: true, item_id: first[:item_id])
    expect(list.list_items.where(name: "Milk").count).to eq(1)
  end

  it "ticks an item added offline by the uuid of its add" do
    add = list_change(kind: "add", name: "Bread")
    described_class.apply!(user, add)

    apply(kind: "check", item: "client:#{add[:uuid]}")

    expect(ListItem.with_deleted.find_by(list: list, name: "Bread")).to be_deleted
  end

  it "keeps a later tick from elsewhere over an older one arriving late", :aggregate_failures do
    item = list.list_items.create!(name: "Eggs")
    apply(kind: "uncheck", item: item.id.to_s, pressed_at: 1.minute.ago.iso8601(3))
    item.update!(deleted_at: Time.current)

    late = apply(kind: "uncheck", item: item.id.to_s, pressed_at: 10.minutes.ago.iso8601(3))

    expect(late).to include(status: :stale)
    expect(item.reload).to be_deleted
  end

  it "invokes the item scope a tick in the list page invokes" do
    item = list.list_items.create!(name: "Butter")

    apply(kind: "check", item: item.id.to_s)

    expect(::Arcana).to have_received(:invoke).with(
      user,
      :item,
      hash_including(id: item.id, action: :removed),
      hash_including(auth: :invoke),
    )
  end

  it "files a bracketed name under the list's section" do
    section = list.sections.create!(name: "Produce", color: "#00ff00")

    apply(kind: "add", name: "[Produce] Apples")

    expect(list.list_items.find_by(name: "Apples").section_id).to eq(section.id)
  end

  it "renames an item and leaves other fields alone", :aggregate_failures do
    item = list.list_items.create!(name: "Chese")

    apply(kind: "edit", item: item.id.to_s, field: "name", value: "Cheese")
    refused = apply(kind: "edit", item: item.id.to_s, field: "list_id", value: 1)

    expect(item.reload.name).to eq("Cheese")
    expect(refused).to include(status: :invalid)
  end

  it "answers missing for a list that isn't theirs, changing nothing", :aggregate_failures do
    other = List.create!(name: "Not Theirs Spec")
    item = other.list_items.create!(name: "Secret")

    answer = apply(list_id: other.id, kind: "check", item: item.id.to_s)

    expect(answer).to include(status: :missing)
    expect(item.reload).not_to be_deleted
  end

  it "moves the list's version, which is how a device knows its copy is behind" do
    expect {
      apply(kind: "add", name: "Jam")
    }.to(change { list.reload.version })
  end

  it "lets an item that came in through a change be deleted for good, and still knows the change", :aggregate_failures do
    add = list_change(kind: "add", name: "Eggs")
    item = ListItem.find(described_class.apply!(user, add)[:item_id])

    expect { item.destroy! }.not_to raise_error
    expect(described_class.apply!(user, add)).to include(duplicate: true, item_id: nil)
  end

  it "lets a list with changes be deleted" do
    apply(kind: "add", name: "Flour")

    expect { list.destroy! }.not_to raise_error
  end
end

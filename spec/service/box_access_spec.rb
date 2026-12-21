require "rails_helper"

# Who can open and change a box, worked out onto the boxes themselves.
RSpec.describe BoxAccess do
  # Private by default, so each example says what it shares.
  let(:owner) { create(:user, household_box_access: :hidden) }
  let(:housemate) { create(:user) }
  let(:kid) { create(:user) }
  let(:friend) { create(:user) }
  let(:stranger) { create(:user) }
  let!(:household) {
    ChoreHousehold.create!(name: "Home", owner_user: owner).tap { |home|
      home.memberships.create!(user: housemate)
      home.memberships.create!(user: kid)
    }
  }

  let!(:garage) { create(:box, user: owner, name: "Garage") }
  let!(:shelf) { create(:box, user: owner, name: "Shelf", parent: garage) }
  let!(:gifts) { create(:box, user: owner, name: "Gifts", parent: shelf) }

  before { owner.contacts.create!(name: "Pal", friend: friend) }

  def sharing(box)
    BoxSharing.new(Box.find(box.param_key).tap { |found| found.user.reload })
  end

  def share!(box, level, user_id: nil)
    sharing(box).tap(&:customize!).set!(level, user_id: user_id)
  end

  def level(box, user)
    Box.find(box.param_key).access_for(user)
  end

  def sent_to(user)
    messages = []
    allow(ActionCable.server).to receive(:broadcast) { |channel, data|
      messages << data if channel == "inventory_#{user.id}_channel"
    }
    yield
    messages
  end

  it "keeps a box private until it's shared, then opens everything in it" do
    expect([garage, shelf, gifts].map { |box| level(box, housemate) }).to all(be_nil)

    share!(garage, :viewer)
    share!(garage, :editor, user_id: friend.id)

    expect([garage, shelf, gifts].map { |box| level(box, housemate) }).to all(eq(:viewer))
    expect([garage, shelf, gifts].map { |box| level(box, friend) }).to all(eq(:editor))
    expect([garage, shelf, gifts].map { |box| level(box, owner) }).to all(eq(:owner))
    expect(level(gifts, stranger)).to be_nil
    expect(Box.visible_to(housemate)).to contain_exactly(garage, shelf, gifts)
    expect(Box.editable_by(housemate)).to be_empty
  end

  it "lets one person's setting beat the household's, both ways" do
    share!(garage, :viewer)
    share!(garage, :editor, user_id: housemate.id)
    share!(garage, :hidden, user_id: kid.id)

    expect(level(gifts, housemate)).to eq(:editor)
    expect(level(gifts, kid)).to be_nil

    share!(garage, "", user_id: kid.id)
    expect(level(gifts, kid)).to eq(:viewer)
  end

  describe "a box with its own sharing" do
    before { share!(garage, :editor) }

    it "starts from what already applied, and can only be tightened" do
      sharing(shelf).customize!
      expect(level(gifts, housemate)).to eq(:editor)

      sharing(shelf).set!(:viewer)
      sharing(shelf).set!(:hidden, user_id: kid.id)

      expect(level(garage, housemate)).to eq(:editor)
      expect([shelf, gifts].map { |box| level(box, housemate) }).to all(eq(:viewer))
      expect(level(garage, kid)).to eq(:editor)
      expect([shelf, gifts].map { |box| level(box, kid) }).to all(be_nil)
    end

    it "refuses more than the box it is in gives" do
      share!(garage, :viewer)
      sharing(shelf).customize!

      expect { sharing(shelf).set!(:editor) }.to raise_error(BoxAccess::Refused, /more open than Garage/)
      expect { sharing(shelf).set!(:editor, user_id: kid.id) }.to raise_error(BoxAccess::Refused)
      expect { sharing(shelf).set!(:viewer, user_id: friend.id) }.to raise_error(BoxAccess::Refused)
      expect(level(shelf, friend)).to be_nil
    end

    it "caps lines written straight to the table all the same" do
      share!(garage, :viewer)
      sharing(shelf).customize!
      BoxShare.create!(box: shelf, user: friend, permission: :editor)
      BoxShare.create!(box: shelf, user: kid, permission: :editor)

      expect(level(shelf, friend)).to be_nil
      expect(level(shelf, kid)).to eq(:viewer)
    end

    it "follows the outer box when that's tightened later" do
      sharing(shelf).customize!
      share!(garage, :viewer)
      expect(level(gifts, housemate)).to eq(:viewer)

      share!(garage, "")
      expect(level(gifts, housemate)).to be_nil
    end

    it "goes back to matching the box it is in" do
      sharing(shelf).customize!
      sharing(shelf).set!("")
      expect(level(gifts, housemate)).to be_nil

      sharing(shelf).match!
      expect(level(gifts, housemate)).to eq(:editor)
      expect(BoxShare.where(box_key: shelf.param_key)).to be_empty
    end
  end

  describe "things that move" do
    let!(:attic) { create(:box, user: owner, name: "Attic") }

    before { share!(garage, :editor) }

    it "takes on the new place, with everything inside" do
      Box.find(shelf.param_key).update!(parent_key: attic.param_key)
      expect([shelf, gifts].map { |box| level(box, housemate) }).to all(be_nil)

      Box.find(shelf.param_key).update!(parent_key: garage.param_key)
      expect([shelf, gifts].map { |box| level(box, housemate) }).to all(eq(:editor))

      Box.find(shelf.param_key).update!(parent_key: nil)
      expect([shelf, gifts].map { |box| level(box, housemate) }).to all(be_nil)
    end

    it "opens a new box as far as the one it's filed in" do
      sharing(shelf).customize!
      sharing(shelf).set!(:viewer)

      expect(level(create(:box, user: owner, parent: gifts), housemate)).to eq(:viewer)
      expect(level(create(:box, user: owner, parent: attic), housemate)).to be_nil
    end

    it "never loops a box into itself, or crosses into another inventory" do
      theirs = create(:box, user: friend, name: "Theirs")

      expect(Box.find(garage.param_key).update(parent_key: gifts.param_key)).to be(false)
      expect(Box.find(garage.param_key).update(parent_key: theirs.param_key)).to be(false)
      expect(build(:box, user: owner, parent_key: theirs.param_key)).not_to be_valid
    end

    it "tells nobody who lost access where it went" do
      messages = sent_to(housemate) {
        Box.find(shelf.param_key).update!(parent_key: attic.param_key)
      }

      expect(messages.to_s).not_to include("Attic")
      expect(messages).to include(a_hash_including(box: a_hash_including(param_key: shelf.param_key, deleted: true)))
    end
  end

  describe "the household changing" do
    before { share!(garage, :viewer) }

    it "opens for someone who joins and closes for someone who leaves" do
      household.memberships.create!(user: stranger)
      expect(level(gifts, stranger)).to eq(:viewer)

      household.memberships.find_by(user: stranger).destroy!
      expect(level(gifts, stranger)).to be_nil
    end

    it "closes when the owner leaves, and opens again when they're back" do
      household.memberships.find_by(user: owner).destroy!
      expect(level(gifts, housemate)).to be_nil

      household.memberships.create!(user: owner)
      expect(level(gifts, housemate)).to eq(:viewer)
    end
  end

  describe "the default" do
    before { owner.update!(household_box_access: :editor) }

    it "opens every box to the household until one is set differently" do
      expect([garage, shelf, gifts].map { |box| level(box, housemate) }).to all(eq(:editor))
      expect(level(garage, friend)).to be_nil
      expect(level(create(:box, user: owner, name: "Attic"), kid)).to eq(:editor)

      sharing(gifts).only_owner!
      owner.update!(household_box_access: :viewer)
      expect([garage, shelf].map { |box| level(box, housemate) }).to all(eq(:viewer))
      expect(level(gifts, housemate)).to be_nil

      owner.update!(household_box_access: :hidden)
      expect(Box.visible_to(housemate)).to be_empty
    end

    it "is what a box starts from when it's given sharing of its own" do
      sharing(garage).customize!
      expect(level(gifts, housemate)).to eq(:editor)

      share!(garage, :hidden, user_id: kid.id)
      expect([level(gifts, housemate), level(gifts, kid)]).to eq([:editor, nil])

      sharing(garage).match!
      expect(level(gifts, kid)).to eq(:editor)
    end

    it "opens to who joins, and closes both ways when someone leaves" do
      theirs = create(:box, user: stranger, name: "Theirs")
      household.memberships.create!(user: stranger)
      expect([level(garage, stranger), level(theirs, owner)]).to eq([:editor, :editor])

      household.memberships.find_by(user: stranger).destroy!
      expect([level(garage, stranger), level(theirs, owner)]).to eq([nil, nil])
    end

    it "marks only what differs from it" do
      mark = ->(box) { Box.find(box.param_key).sharing_mark_for(owner.reload) }
      expect([garage, shelf, gifts].map(&mark)).to all(be_nil)
      expect(Box.find(garage.param_key).shared_with_for(owner)).to eq("Household")

      share!(garage, :editor)
      share!(shelf, :hidden, user_id: kid.id)
      sharing(gifts).only_owner!
      expect([garage, shelf, gifts].map(&mark)).to eq([nil, :people, :private])
      expect(Box.find(shelf.param_key).sharing_mark_for(housemate)).to be_nil

      sent = sent_to(owner) { owner.update!(household_box_access: :hidden) }
      expect(mark.call(garage)).to eq(:household)
      expect(sent.filter_map { |data| data[:sharing] }.reduce(:merge)[garage.param_key]).to include(sharing: :household)
    end
  end

  it "puts a box's sharing back as it was" do
    share!(garage, :viewer)
    share!(garage, :hidden, user_id: kid.id)
    before = sharing(garage).snapshot.as_json

    sharing(garage).match!
    sharing(garage).put_back!(before)
    expect([level(gifts, housemate), level(gifts, kid)]).to eq([:viewer, nil])
  end

  it "sends an open page the top of what it gained or lost, and new levels" do
    gained = sent_to(housemate) { share!(garage, :viewer) }
    boxes = gained.filter_map { |data| data[:box] }
    expect(boxes.pluck(:param_key).uniq).to eq([garage.param_key])
    expect(boxes.last).to include(access: :viewer, owner_name: owner.first_name)
    expect(boxes.last.keys.map(&:to_s)).not_to include("viewer_ids", "editor_ids", "own_sharing")

    raised = sent_to(housemate) { share!(garage, :editor) }
    levels = raised.filter_map { |data| data[:access] }.first
    expect(levels).to eq([garage, shelf, gifts].to_h { |box| [box.param_key, :editor] })
  end

  it "answers for a whole inventory without a query per box" do
    share!(garage, :viewer)
    20.times { create(:box, user: owner, parent: gifts) }

    queries = 0
    counter = ->(*, payload) { queries += 1 unless payload[:name].in?(%w[SCHEMA TRANSACTION]) }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") {
      Box.visible_to(housemate).each { |box| box.access_for(housemate) }
    }
    expect(queries).to eq(1)

    queries = 0
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") {
      described_class.refresh!(owner.id, garage.param_key)
    }
    expect(queries).to be <= 8
  end
end

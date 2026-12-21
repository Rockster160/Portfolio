require "rails_helper"

RSpec.describe "Familiar inventory talents" do
  # The labelled boxes around the house and everything filed inside them. A box
  # and an item are the same kind of row, so filing, moving and removing are one
  # write each.
  let(:user) { create(:user) }
  let(:conversation) { Conversation.create!(user: user, familiar_theme: :byte) }

  let!(:basement)   { create(:box, user: user, name: "Basement") }
  let!(:tool_cubes) { create(:box, user: user, name: "Tool Cubes", parent: basement) }
  let!(:batteries)  { create(:box, user: user, name: "Batteries", parent: tool_cubes) }
  let!(:garage)     { create(:box, user: user, name: "Garage") }
  let!(:tote)       { create(:box, user: user, name: "Camping Tote", parent: basement) }
  let!(:stove)      { create(:box, user: user, name: "Camp Stove", parent: tote, notes: "the little green one") }

  def ctx
    Familiar::TalentContext.new(user, conversation: conversation)
  end

  def run(talent_name, payload)
    talent  = Familiar::Talents[talent_name]
    confirm = talent[:confirm].call(payload, ctx)
    [talent[:execute].call(payload.merge(confirm[:resolved] || {}), ctx), confirm]
  end

  def jpeg(name="shot.jpg")
    { io: StringIO.new("\xFF\xD8fake".b), filename: name, content_type: "image/jpeg" }
  end

  describe "search_inventory" do
    it "answers about the top level, and says where a thing actually is", :aggregate_failures do
      result, = run(:search_inventory, { inside: "everything" })
      expect(result[:inside]).to eq("the top level")
      expect(result[:items].map { |r| r.split(" · ").second }).to contain_exactly("Basement", "Garage")
      expect(result[:counts]).to eq(boxes: 3, items: 3)

      result, = run(:search_inventory, { query: "camp stove" })
      expect(result[:items].first).to include("Camp Stove", "in Basement > Camping Tote")
      expect(result[:total]).to eq(1)

      result, = run(:search_inventory, { inside: "camping tote" })
      expect(result[:inside]).to eq("Camping Tote")
      expect(result[:items].length).to eq(1)
    end

    it "finds nothing, including another household's boxes" do
      create(:box, user: create(:user), name: "Kayak")
      result, = run(:search_inventory, { query: "kayak" })

      expect(result[:items]).to be_empty
    end
  end

  describe "boxes somebody else shared" do
    let(:sharer) { create(:user) }
    let!(:shed) { create(:box, user: sharer, name: "Shed") }
    let!(:kayak) { create(:box, user: sharer, name: "Kayak", parent: shed) }
    let!(:secret) { create(:box, user: sharer, name: "Surprise", parent: shed) }

    def share!(level)
      sharer.contacts.find_or_create_by!(name: "Pal", friend: user)
      BoxSharing.new(Box.find(shed.param_key)).tap(&:customize!).set!(level, user_id: user.id)
      hidden = BoxSharing.new(Box.find(secret.param_key))
      hidden.customize!
      hidden.set!("", user_id: user.id)
    end

    it "finds them, says whose they are, and never mentions a hidden one" do
      share!(:viewer)

      found, = run(:search_inventory, { query: "kayak" })
      expect(found[:items].first).to include("in Shed", "view only")
      top, = run(:search_inventory, { inside: "everything" })
      expect(top[:items].join).to include("#{sharer.first_name}'s inventory", "holds 1 thing")
      inside, = run(:search_inventory, { inside: "shed" })
      expect(inside[:items].join).not_to include("Surprise")
      expect(run(:search_inventory, { query: "surprise" }).first[:items]).to be_empty
    end

    it "changes nothing it was only shared to view" do
      share!(:viewer)

      expect { run(:add_inventory_item, { item: "Paddle", inside: "shed" }) }.to raise_error(BoxAccess::Refused)
      expect { run(:edit_inventory_item, { item: "kayak", rename: "Canoe" }) }.to raise_error(BoxAccess::Refused)
      expect { run(:remove_inventory_item, { item: "kayak" }) }.to raise_error(BoxAccess::Refused)
    end

    it "files into one it can edit, and can't take things out of it" do
      share!(:editor)
      run(:add_inventory_item, { item: "Paddle", inside: "shed" })
      run(:add_inventory_item, { item: "Clip", inside: "shed > Bin", make_boxes: true })

      expect(sharer.boxes.where(name: %w[Paddle Bin Clip]).count).to eq(3)
      expect { run(:edit_inventory_item, { item: "kayak", into: "top" }) }.to raise_error(BoxAccess::Refused)
      expect { run(:edit_inventory_item, { item: "kayak", into: "garage" }) }.to raise_error(BoxAccess::Refused)
      expect { run(:remove_inventory_item, { item: "shed" }) }.to raise_error(BoxAccess::Refused)
    end

    it "puts a removed box back with its sharing" do
      share!(:editor)
      owned = Familiar::TalentContext.new(sharer, conversation: Conversation.create!(user: sharer, familiar_theme: :byte))
      talent = Familiar::Talents[:remove_inventory_item]
      payload = { item: "shed" }
      result = talent[:execute].call(payload.merge(talent[:confirm].call(payload, owned)[:resolved]), owned)
      expect(Box.visible_to(user)).not_to include(kayak)

      result[:reverts].each { |revert| Familiar::Reverter.call(revert) }
      expect(Box.find(kayak.param_key).access_for(user)).to eq(:editor)
      expect(Box.find(secret.param_key).access_for(user)).to be_nil
    end
  end

  describe "share_inventory_item" do
    let(:housemate) { create(:user, username: "Marlo") }
    let(:kid) { create(:user, username: "Pip") }

    before {
      home = ChoreHousehold.create!(name: "Home", owner_user: user)
      [housemate, kid].each { |person| home.memberships.create!(user: person) }
      user.reload
    }

    def access(box, person = housemate) = Box.find(box.param_key).access_for(person)

    def undo(result) = Familiar::Reverter.call(result[:revert].as_json)

    it "keeps a box to them, and unticks back to how it was", :aggregate_failures do
      result, = run(:share_inventory_item, { item: "camping tote", who: "nobody" })
      expect([access(tote), access(stove), access(basement)]).to eq([nil, nil, :editor])
      expect(run(:search_inventory, { query: "camping tote" }).first[:items].first).to include("shared with: only you")

      undo(result)
      expect(access(stove)).to eq(:editor)
      expect(Box.find(tote.param_key).own_sharing).to be(false)
    end

    it "sets one person or the household, and goes back to the default", :aggregate_failures do
      run(:share_inventory_item, { item: "camping tote", who: "Pip", access: "none" })
      expect([access(stove, kid), access(stove)]).to eq([nil, :editor])
      run(:share_inventory_item, { item: "camping tote", who: "household", access: "view" })
      expect([access(stove, kid), access(stove)]).to eq([nil, :viewer])
      run(:share_inventory_item, { item: "camping tote", access: "default" })
      expect(access(stove, kid)).to eq(:editor)
    end

    it "changes the default, and unticks that too" do
      result, = run(:share_inventory_item, { item: "default", who: "household", access: "none" })
      expect(access(garage)).to be_nil

      undo(result)
      expect(access(garage)).to eq(:editor)
    end

    it "says why it can't", :aggregate_failures do
      run(:share_inventory_item, { item: "basement", who: "household", access: "view" })
      expect { run(:share_inventory_item, { item: "camping tote", who: "household", access: "edit" }) }.to raise_error(BoxAccess::Refused, /more open than Basement/)
      expect { run(:share_inventory_item, { item: "camping tote", who: "Zed", access: "view" }) }.to raise_error(/nobody called Zed/)
      create(:box, user: housemate, name: "Craft Closet")
      expect { run(:share_inventory_item, { item: "craft closet", who: "nobody" }) }.to raise_error(BoxAccess::Refused, /only Marlo/)
    end
  end

  describe "icons" do
    it "takes an emoji, an upload's name or a word, and takes one off", :aggregate_failures do
      upload = ChoreHousehold.create!(name: "Home", owner_user: user).icons.create!(name: "Red Kit", uploaded_by_user: user, image_data: "data:image/png;base64,AAAA")
      user.reload

      result, = run(:edit_inventory_item, { item: "camp stove", icon: "🔥" })
      expect(stove.reload.icon).to eq("🔥")
      Familiar::Reverter.call(result[:revert])
      expect(stove.reload.icon).to be_nil

      run(:edit_inventory_item, { item: "camp stove", icon: "red kit" })
      expect(stove.reload.icon).to eq("hicon:#{upload.id}")
      run(:edit_inventory_item, { item: "camp stove", icon: "tent" })
      expect(stove.reload.icon).to be_present
      run(:edit_inventory_item, { item: "camp stove", icon: "none" })
      expect(stove.reload.icon).to be_nil
    end
  end

  describe "add_inventory_item" do
    it "files a thing into a named box, makes it a container, and takes it back out on dispel", :aggregate_failures do
      result, = run(:add_inventory_item, { item: "Headlamp", inside: "camping tote" })
      run(:add_inventory_item, { item: "Fire Extinguisher", inside: "garage" })

      added = user.boxes.find_by(name: "Headlamp")
      expect(added.parent_key).to eq(tote.param_key)
      expect(added.hierarchy).to eq("Basement > Camping Tote > Headlamp")
      expect(result[:where]).to eq("Basement > Camping Tote")
      expect(garage.reload.empty).to be(false)

      Familiar::Reverter.call(result[:revert])
      expect(user.boxes.find_by(name: "Headlamp")).to be_nil
    end

    it "links the thing it filed, in what it hands back and on its receipt", :aggregate_failures do
      result, = run(:add_inventory_item, { item: "Headlamp", inside: "camping tote" })
      page = Familiar::AppPages.url_for("/b/#{user.boxes.find_by(name: "Headlamp").param_key}")

      expect(result[:url]).to eq(page)
      receipt = Familiar::Talents[:add_inventory_item][:receipt].call(result, ctx)
      expect(receipt).to include("[Headlamp](#{page})")
    end

    it "names a box it had to make once on the receipt, without the handle", :aggregate_failures do
      result, = run(:add_inventory_item, { item: "Softener Salt", inside: "Pantry", make_boxes: true })
      receipt = Familiar::Talents[:add_inventory_item][:receipt].call(result, ctx)

      expect(receipt.scan("Pantry").size).to eq(1)
      expect(receipt).not_to include("#", "—", "made")
      expect(receipt).to end_with("in Pantry (new box) ✓")
    end

    it "refuses to invent a box that doesn't exist" do
      expect { run(:add_inventory_item, { item: "Skis", inside: "Ski Locker" }) }.to raise_error(/Ski Locker/)
    end

    # A has_many caches on first read, so a read after a write in the same turn
    # must not answer off the tree as it was before the turn started.
    it "can file something and then file into it in the same turn" do
      run(:add_inventory_item, { item: "Attic Bin", inside: "garage" })
      run(:add_inventory_item, { item: "Sleeping Bags", inside: "attic bin" })

      bags = Box.where(user: user).detect { |b| b.name == "Sleeping Bags" }
      expect(bags.hierarchy).to eq("Garage > Attic Bin > Sleeping Bags")
    end

    # A turn confirms every call before it runs any of them, so a box one call
    # makes isn't there yet when the next call is checked.
    it "makes a whole setup described at once, checked together and then run in order", :aggregate_failures do
      calls = [
        { item: "Black Nails", inside: "Desk > Tool Drawer", make_boxes: true },
        { item: "Wire Clips", inside: "Desk > Tool Drawer", notes: "4", make_boxes: true },
        { item: "Mini Kobalt Toolbox", inside: "Desk > Tool Drawer", make_boxes: true },
        { item: "Blue Marker", inside: "Desk > Tool Drawer > Mini Kobalt Toolbox > Top Drawer", make_boxes: true },
        { item: "Pencil", inside: "Desk > Tool Drawer > Mini Kobalt Toolbox > Top Drawer", make_boxes: true },
        { item: "Mini Tape Measure", inside: "Desk > Tool Drawer > Mini Kobalt Toolbox > Bottom Drawer", make_boxes: true },
      ]
      talent = Familiar::Talents[:add_inventory_item]
      confirmed = calls.map { |payload| payload.merge(talent[:confirm].call(payload, ctx)[:resolved]) }
      results = confirmed.map { |payload| talent[:execute].call(payload, ctx) }

      filed = Box.where(user: user).index_by(&:hierarchy)
      expect(filed.keys).to include(
        "Desk > Tool Drawer > Black Nails",
        "Desk > Tool Drawer > Wire Clips",
        "Desk > Tool Drawer > Mini Kobalt Toolbox > Top Drawer > Blue Marker",
        "Desk > Tool Drawer > Mini Kobalt Toolbox > Top Drawer > Pencil",
        "Desk > Tool Drawer > Mini Kobalt Toolbox > Bottom Drawer > Mini Tape Measure",
      )
      expect(Box.where(user: user, name: %w[Desk Tool\ Drawer Mini\ Kobalt\ Toolbox Top\ Drawer]).count).to eq(4)
      expect(filed["Desk > Tool Drawer > Wire Clips"].notes).to eq("4")
      expect(results.first[:made]).to eq(["Desk", "Tool Drawer"])
      expect(results.second[:made]).to be_empty
    end

    it "walks a path down through each box, so a drawer is the one in the box named before it" do
      desk = create(:box, user: user, name: "Desk")
      create(:box, user: user, name: "Top Drawer", parent: desk)
      toolbox = create(:box, user: user, name: "Toolbox", parent: garage)
      drawer = create(:box, user: user, name: "Top Drawer", parent: toolbox)

      run(:add_inventory_item, { item: "Pencil", inside: "Garage > Toolbox > Top Drawer" })

      expect(Box.where(user: user).find_by(name: "Pencil").parent_key).to eq(drawer.param_key)
    end

    it "names the missing step of a path when it isn't asked to make it" do
      expect {
        run(:add_inventory_item, { item: "Skis", inside: "Garage > Ski Locker" })
      }.to raise_error(/no "Ski Locker" inside Garage/)
      expect(Box.where(user: user, name: "Skis")).to be_empty
    end
  end

  describe "edit_inventory_item" do
    it "moves a thing, empties the box it left, and puts it back on dispel", :aggregate_failures do
      result, = run(:edit_inventory_item, { item: "Camp Stove", into: "garage" })

      expect(stove.reload.parent_key).to eq(garage.param_key)
      expect(stove.hierarchy).to eq("Garage > Camp Stove")
      expect(tote.reload.empty).to be(true)

      Familiar::Reverter.call(result[:revert])
      expect(stove.reload.parent_key).to eq(tote.param_key)
    end

    it "links the thing it changed, in what it hands back and on its receipt", :aggregate_failures do
      result, = run(:edit_inventory_item, { item: "Camp Stove", into: "garage" })
      page = Familiar::AppPages.url_for("/b/#{stove.param_key}")

      expect(result[:url]).to eq(page)
      receipt = Familiar::Talents[:edit_inventory_item][:receipt].call(result, ctx)
      expect(receipt).to include("[Camp Stove](#{page})")
    end

    it "takes a whole box and everything in it, and can move it to the top level", :aggregate_failures do
      run(:edit_inventory_item, { item: "Camping Tote", into: "garage" })
      expect(tote.reload.hierarchy).to eq("Garage > Camping Tote")
      expect(stove.reload.hierarchy).to eq("Garage > Camping Tote > Camp Stove")

      run(:edit_inventory_item, { item: "Camping Tote", into: "top" })
      expect(tote.reload.parent_key).to be_nil
      expect(tote.hierarchy).to eq("Camping Tote")
    end

    it "renames by a label's handle without touching where it lives", :aggregate_failures do
      run(:edit_inventory_item, { item: "##{stove.param_key}", rename: "Coleman Stove" })

      expect(stove.reload.name).to eq("Coleman Stove")
      expect(stove.parent_key).to eq(tote.param_key)
    end

    it "refuses to fold a box into itself or its contents, or to pick between two of a name", :aggregate_failures do
      create(:box, user: user, name: "Smellies", parent: garage)
      create(:box, user: user, name: "Smellies", parent: basement)

      expect { run(:edit_inventory_item, { item: "Camping Tote", into: "Camp Stove" }) }.to raise_error(RuntimeError)
      expect { run(:edit_inventory_item, { item: "Camping Tote", into: "camping tote" }) }.to raise_error(RuntimeError)
      expect { run(:edit_inventory_item, { item: "Smellies", into: "tool cubes" }) }.to raise_error(/more than one Smellies/)
      expect(tote.reload.parent_key).to eq(basement.param_key)
    end
  end

  describe "remove_inventory_item" do
    it "takes a thing out and empties its box" do
      run(:remove_inventory_item, { item: "Camp Stove" })

      expect(user.boxes.find_by(name: "Camp Stove")).to be_nil
      expect(tote.reload.empty).to be(true)
    end

    it "puts the whole branch back on dispel, keeping the label's handle", :aggregate_failures do
      key = tote.param_key
      result, = run(:remove_inventory_item, { item: "Camping Tote" })
      expect(user.boxes.where(name: ["Camping Tote", "Camp Stove"])).to be_empty

      result[:reverts].each { |revert| Familiar::Reverter.call(revert) }

      restored = user.boxes.find_by(name: "Camp Stove")
      expect(restored.hierarchy).to eq("Basement > Camping Tote > Camp Stove")
      expect(restored.notes).to eq("the little green one")
      expect(user.boxes.find_by(name: "Camping Tote").param_key).to eq(key)
    end

    it "refuses a branch too big to put back" do
      stub_const("Familiar::Inventory::REMOVE_CAP", 2)

      expect { run(:remove_inventory_item, { item: "Basement" }) }.to raise_error(RuntimeError)
      expect(user.boxes.find_by(name: "Basement")).to be_present
    end
  end

  describe "attach_inventory_image" do
    def photo_message(filename="tote.jpg")
      message = conversation.messages.create!(user: user, direction: :outbound, state: :sent, body: "here")
      message.files.attach(jpeg(filename))
      message
    end

    it "saves its own copy of the photo onto the box, and takes it off on dispel", :aggregate_failures do
      message = photo_message
      result, = run(:attach_inventory_image, { item: "camping tote", caption: "lids underneath" })

      expect(result[:count]).to eq(1)
      image = tote.reload.images.first
      expect(image.caption).to eq("lids underneath")
      expect(image.file).to be_attached

      # Its own copy, so clearing the thread can't blank it.
      blob = image.file.blob
      expect(blob.id).not_to eq(message.files.first.blob.id)
      message.destroy!
      expect(ActiveStorage::Blob.find_by(id: blob.id)).to be_present

      result[:reverts].each { |revert| Familiar::Reverter.call(revert) }
      expect(tote.reload.images).to be_empty
    end

    it "refuses when there's no photo rather than attaching nothing" do
      expect { run(:attach_inventory_image, { item: "camping tote" }) }.to raise_error(RuntimeError)
    end

    it "takes the id off a bracketed image" do
      older = photo_message("older.jpg")
      photo_message("newer.jpg")

      run(:attach_inventory_image, { item: "camping tote", message_id: older.id })

      expect(tote.reload.images.first.file.filename.to_s).to eq("older.jpg")
    end
  end

  describe "show_inventory_image" do
    it "puts the photos in the thread, or posts nothing when there are none", :aggregate_failures do
      result, = run(:show_inventory_image, { item: "camping tote" })
      expect(result[:photos]).to eq(0)
      expect(conversation.messages.count).to eq(0)

      image = tote.images.create!(user: user, caption: "packed")
      image.file.attach(jpeg)

      result, = run(:show_inventory_image, { item: "camping tote" })
      expect(result[:photos]).to eq(1)
      expect(conversation.messages.order(:id).last.files.count).to eq(1)
    end
  end

  it "gates every inventory talent on the :inventory feature", :aggregate_failures do
    user.update!(familiar_features: Familiar::Features::DEFAULT - [:inventory])
    Familiar::Talents.registry.keys.grep(/invent/).each { |name|
      expect(Familiar::Features.allows_talent?(user, Familiar::Talents[name])).to be(false), name.to_s
    }

    user.update!(familiar_features: Familiar::Features::DEFAULT)
    expect(Familiar::Features.allows_talent?(user, Familiar::Talents[:search_inventory])).to be(true)
  end
end

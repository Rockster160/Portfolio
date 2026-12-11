require "rails_helper"

# Hot links changed by talking to Familiar land in the same library the Hot links
# page edits, and every change unticks back off.
RSpec.describe "Familiar hot link talents" do
  let(:user) { create(:user) }
  let(:chat) {
    user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current)
  }
  let(:shower) {
    {
      "id"     => "shower-id",
      "title"  => "Shower",
      "icon"   => "drop.fill",
      "action" => { "kind" => "command", "value" => "log Shower" },
    }
  }
  let(:car) {
    {
      "id"     => "car-id",
      "title"  => "Car",
      "icon"   => "car.fill",
      "action" => { "kind" => "folder", "links" => [] },
    }
  }

  before {
    user.update!(hot_links: [shower, car])
    allow(AppDevicePushWorker).to receive(:perform_async)
  }

  def run(name, payload)
    talent = Familiar::Talents[name]
    normalized, errors = Familiar::Talents.validate_payload(talent, payload)
    raise errors.join(", ") if errors.any?

    ctx = Familiar::TalentContext.new(user, conversation: chat)
    resolved = normalized.merge(talent[:confirm].call(normalized, ctx)[:resolved])
    # The way a level-2 row reaches `execute`: through JSON and back.
    resolved = JSON.parse(resolved.to_json).symbolize_keys
    Interaction.start(user, source: :familiar) {
      talent[:execute].call(resolved, Familiar::TalentContext.new(user, conversation: chat))
    }
  end

  def dispel
    Dispel.call(user)
  end

  def titles
    user.reload.hot_links.pluck("title")
  end

  def link(title)
    user.reload.hot_links.find { |saved| saved["title"] == title }
  end

  describe "edit_hot_link" do
    it "adds one with a plain-word icon and a color name, on the watch, and dispels it" do
      run(:edit_hot_link, {
        title:   "Coffee",
        value:   "log coffee",
        icon:    "mug",
        color:   "red",
        show_on: "watch",
      })

      coffee = link("Coffee")
      expect(coffee["action"]).to eq("kind" => "command", "value" => "log coffee")
      expect(coffee.values_at("icon", "color")).to eq(["mug.fill", "#EF4444"])
      expect(AppDevices::HotLinkPlaces.call(user)[:watch].last).to eq(coffee["id"])

      dispel
      expect(titles).to eq(%w[Shower Car])
      expect(user.reload.hot_link_places).to eq({})
    end

    it "adds a new one that arrives naming itself, or naming nothing in quotes" do
      run(:edit_hot_link, { link: "Teeth", title: "Teeth", value: "log Teeth" })
      run(:edit_hot_link, { link: "\"\"", title: "Water", value: "log water" })

      expect(titles).to eq(%w[Shower Car Teeth Water])
    end

    it "renames one and keeps what it does" do
      run(:edit_hot_link, { link: "shower", title: "Rinse" })

      expect(titles).to eq(%w[Rinse Car])
      expect(link("Rinse")["action"]).to eq("kind" => "command", "value" => "log Shower")
    end

    it "removes one" do
      run(:edit_hot_link, { link: "Shower", remove: true })
      expect(titles).to eq(%w[Car])

      dispel
      expect(titles).to eq(%w[Shower Car])
    end

    it "runs a spell saved by its id, found by its name" do
      spell = Spell.create!(
        user:       user,
        name:       "Garage Door",
        attunement: "incant:garage",
        code:       "// noop",
        enabled:    true,
      )

      run(:edit_hot_link, { title: "Garage", kind: "spell", value: "garage door" })

      expect(link("Garage")["action"]).to include("kind" => "spell", "value" => spell.id.to_s)
    end

    it "toggles an item on a list it finds by name" do
      list = user.lists.create!(name: "Before Bed")

      run(:edit_hot_link, {
        title: "Fae toys",
        kind:  "list_toggle",
        value: "before bed",
        item:  "Fae toys",
      })

      expect(link("Fae toys")["action"]).to include(
        "kind"  => "list_toggle",
        "value" => list.id.to_s,
        "data"  => { "item" => "Fae toys" },
      )
    end

    it "adds a voice link that puts what's said on a list it finds by name" do
      list = user.lists.create!(name: "Todo")

      run(:edit_hot_link, { title: "Add todo", kind: "voice", send_as: "list", value: "todo" })

      expect(link("Add todo")["action"]).to include(
        "kind"    => "voice",
        "send_as" => "list_toggle",
        "value"   => list.id.to_s,
      )
    end

    it "puts a new one in a folder" do
      run(:edit_hot_link, { title: "Start Car", value: "start car", in_folder: "car" })

      expect(link("Car").dig("action", "links")).to eq([link("Start Car")["id"]])
    end

    it "takes an emoji or a symbol as its icon, and a symbol for the app icon's menu", :aggregate_failures do
      user.update!(hot_link_places: { "phone_menu" => ["shower-id"] })

      run(:edit_hot_link, { link: "Shower", icon: "🚿", symbol: "shower" })
      expect(link("Shower").values_at("icon", "instead")).to eq(["🚿", { "phone_menu" => { "icon" => "shower.fill" } }])

      run(:edit_hot_link, { link: "Shower", icon: "water" })
      expect(link("Shower").values_at("icon", "instead")).to eq(["drop.fill", nil])
      expect { run(:edit_hot_link, { link: "Shower", symbol: "star" }) }.to raise_error(/already a symbol/)
    end

    it "finds one of the household's uploads by its name" do
      household = ChoreHousehold.create!(name: "Home", owner_user: user)
      user.update!(chore_household: household)
      upload = household.icons.create!(
        name:             "Celsius Can",
        image_data:       "data:image/png;base64,iVBORw0KGgo=",
        uploaded_by_user: user,
      )

      run(:edit_hot_link, { link: "Shower", icon: "celsius can" })

      expect(link("Shower")["icon"]).to eq("hicon:#{upload.id}")
    end

    it "does something else on the watch, so a link that opens a page can go there", :aggregate_failures do
      run(:edit_hot_link, {
        title:         "Lists",
        kind:          "open",
        value:         "/lists",
        instead_kind:  "familiar",
        instead_value: "what's on my lists?",
        show_on:       "watch",
      })

      lists = link("Lists")
      expect(lists["instead"]).to eq("watch" => { "action" => { "kind" => "familiar", "value" => "what's on my lists?" } })
      expect(AppDevices::HotLinkPlaces.call(user)[:watch].last).to eq(lists["id"])
      expect(Familiar::HotLinks.does(user, lists)).to eq(
        "opens the page /lists; on the watch it messages Familiar \"what's on my lists?\"",
      )

      run(:edit_hot_link, { link: "Lists", instead_kind: "none" })
      expect(link("Lists")).not_to have_key("instead")
    end

    it "says a list that runs the link as it is needs nothing instead" do
      shower_elsewhere = { link: "Shower", instead_on: "watch", instead_kind: "familiar", instead_value: "hi" }

      expect { run(:edit_hot_link, shower_elsewhere) }.to raise_error(/runs a hot link that .* as it is/)
    end

    it "says what's missing instead of saving a link that can't run", :aggregate_failures do
      message = { title: "Hello", kind: "familiar" }
      odd_icon = { title: "Odd", value: "x", icon: "qzxv" }
      unknown = { link: "nothing like it", title: "X" }

      expect { run(:edit_hot_link, message) }.to raise_error(/needs a message/)
      expect { run(:edit_hot_link, odd_icon) }.to raise_error(/no icon/)
      expect { run(:edit_hot_link, unknown) }.to raise_error(/no hot link/)
      expect(titles).to eq(%w[Shower Car])
    end
  end

  describe "set_hot_link_places" do
    it "sets what the watch shows, in order, and dispels it" do
      user.update!(hot_link_places: { "watch" => ["car-id"] })

      run(:set_hot_link_places, { place: "watch", links: "Shower, Car" })
      expect(AppDevices::HotLinkPlaces.call(user.reload)[:watch]).to eq(%w[shower-id car-id])

      dispel
      expect(user.reload.hot_link_places).to eq("watch" => ["car-id"])
    end

    it "sets what one of their pages shows, by its name" do
      page = AppDevices::HotLinkPages.create!(user, "Kitchen Tablet")

      run(:set_hot_link_places, { place: "kitchen tablet", links: "Car, Shower" })

      expect(AppDevices::HotLinkPages.places(user.reload)[page["id"]]).to eq(%w[car-id shower-id])
    end

    it "refuses what the place can't run" do
      site = {
        "id"     => "web",
        "title"  => "Site",
        "action" => { "kind" => "url", "value" => "https://example.com" },
      }
      user.update!(hot_links: [shower, site])

      on_watch = { place: "watch", links: "Site" }

      expect { run(:set_hot_link_places, on_watch) }.to raise_error(/can't run Site/)
    end
  end

  describe "edit_hot_link_page" do
    def pages
      AppDevices::HotLinkPages.all(user.reload)
    end

    it "makes a page with links, says its address, renames it, and dispels it", :aggregate_failures do
      result = run(:edit_hot_link_page, { name: "Kitchen", links: "Shower, Car" })

      expect(Familiar::Talents[:edit_hot_link_page][:receipt].call(result, nil)).to eq(
        "Added the Kitchen page ✓ http://localhost:3141/hot_links/kitchen",
      )
      expect(pages.map { |page| page.values_at("name", "links") }).to eq([["Kitchen", %w[shower-id car-id]]])

      run(:edit_hot_link_page, { page: "kitchen", name: "Pantry" })
      expect(pages.pluck("name")).to eq(["Pantry"])

      dispel
      expect(pages.pluck("name")).to eq(["Kitchen"])
    end

    it "removes one and keeps the links that were on it", :aggregate_failures do
      AppDevices::HotLinkPages.create!(user, "Kitchen")

      run(:edit_hot_link_page, { page: "Kitchen", remove: true })

      expect(pages).to be_empty
      expect(titles).to eq(%w[Shower Car])
    end

    it "refuses a name another page has, and what a page can't run", :aggregate_failures do
      AppDevices::HotLinkPages.create!(user, "Kitchen")
      voice = { "id" => "say", "title" => "Say", "action" => { "kind" => "voice", "send_as" => "familiar" } }
      user.update!(hot_links: [shower, car, voice])

      expect { run(:edit_hot_link_page, { name: "kitchen" }) }.to raise_error(/already a page called/)
      expect { run(:edit_hot_link_page, { name: "Hall", links: "Say" }) }.to raise_error(/can't run Say/)
    end
  end
end

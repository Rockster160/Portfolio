require "rails_helper"

RSpec.describe "Familiar app hot links", type: :request do
  let(:user) { User.me }
  let!(:issued) { AppDevice.issue!(user, name: "Phone", apns_token: "cafe") }
  let(:headers) { { "Authorization" => "Bearer #{issued.last}" } }

  before { allow(AppDevicePushWorker).to receive(:perform_async) }

  it "keeps one list for the person, in order, and tells every phone", :aggregate_failures do
    second, = AppDevice.issue!(user, name: "Other phone")

    patch app_hot_links_path, params: {
      hot_links: {
        "0" => {
          title:  "Log water",
          icon:   "drop.fill",
          color:  "#22c55e",
          action: { kind: "command", value: "Log Water", inline: "false" },
        },
        "1" => {
          title:  "Take me to…",
          color:  "red",
          action: { kind: "prompt", send_as: "command", prefix: "Take me to ", inline: "true" },
        },
        "2" => { title: "", action: { kind: "command" } },
        "3" => { title: "Bad", action: { kind: "teleport" } },
      },
    }, headers: headers

    links = user.reload.hot_links
    expect(links.pluck("title")).to eq(["Log water", "Take me to…"])
    expect(links.first["action"]).to eq("kind" => "command", "value" => "Log Water", "inline" => false)
    expect(links.last["action"]).to eq("kind" => "prompt", "send_as" => "command", "prefix" => "Take me to ", "inline" => true)
    expect(links.last["icon"]).to eq("bolt.fill")
    expect(links.pluck("color")).to eq(["#22c55e", nil])
    expect(second.serialize[:hot_links]).to eq(links)
    expect(AppDevicePushWorker).to have_received(:perform_async).with(issued.first.id, { "settings" => true })
    expect(AppDevicePushWorker).to have_received(:perform_async).with(second.id, { "settings" => true })
  end

  it "refuses a hot link whose data isn't JSON, saying why", :aggregate_failures do
    patch app_hot_links_path, params: {
      hot_links: { "0" => { title: "Run it", action: { kind: "spell", value: "1", data: "{nope" } } },
    }, headers: headers

    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body["message"]).to include("isn't valid JSON")
    expect(user.reload.hot_links).to eq([])
  end

  it "lets a new link wait until it can run, but won't save a saved one broken", :aggregate_failures do
    patch app_hot_links_path, params: {
      hot_links: { "0" => { title: "Garage", action: { kind: "spell", value: "" } } },
    }, headers: headers
    expect(response.parsed_body["hot_links"]).to eq([])

    patch app_hot_links_path, params: {
      hot_links: { "0" => { id: "abc", title: "Garage", action: { kind: "spell", value: "" } } },
    }, headers: headers
    expect(response.parsed_body["message"]).to eq("Garage needs a spell")
  end

  it "shows each place's count, then the links, the new one last, closed", :aggregate_failures do
    user.update!(hot_links: [
      {
        id:     "abc",
        title:  "Log water",
        icon:   "drop.fill",
        color:  "#22c55e",
        action: { kind: "command", value: "Log" },
      },
    ])

    get app_hot_links_path, headers: headers

    page = Nokogiri::HTML(response.body)
    row = page.at_css("[data-hot-links-saved] [data-hot-link]")
    expect(row["style"]).to include("#22c55e")
    expect(row.at_css("[data-hot-link-summary-title]").text).to eq("Log water")
    expect(row.at_css("[data-hot-link-summary-kind]").text).to eq("Run a command")
    expect(row.at_css("[data-hot-link-editor]")["hidden"]).not_to be_nil
    new_row = page.css("[data-hot-links-saved] > [data-hot-link]").last
    expect(new_row["data-hot-link-new"]).not_to be_nil
    expect(new_row.at_css("[data-hot-link-editor]")["hidden"]).not_to be_nil
    expect([row, new_row].map { |each| each.css("[data-hot-link-duplicate]").size }).to eq([1, 0])
    expect(page.css("[data-place-toggle]").map(&:text).map(&:squish)).to eq(
      ["Phone menu 1 of 4", "Watch 1 of 20"],
    )
  end

  it "keeps the item a list toggle names" do
    patch app_hot_links_path, params: {
      hot_links: { "0" => { title: "Milk", action: { kind: "list_toggle", value: "7", item: " Milk " } } },
    }, headers: headers

    expect(user.reload.hot_links.first["action"]).to eq(
      "kind"  => "list_toggle",
      "value" => "7",
      "data"  => { "item" => "Milk" },
    )
  end

  it "keeps what a hold does apart from the tap, and waits on one not yet named", :aggregate_failures do
    patch app_hot_links_path, params: {
      hot_links: {
        "0" => {
          title:  "Shower",
          action: { kind: "command", value: "log Shower", inline: "false" },
          hold:   { kind: "invocation", value: "undo_shower", inline: "false" },
        },
        "1" => {
          title:  "Teeth",
          action: { kind: "command", value: "log Teeth", inline: "false" },
          hold:   { kind: "spell", value: "" },
        },
        "2" => {
          title:  "Car",
          action: { kind: "command", value: "start car", inline: "false" },
          hold:   { kind: "", value: "stop car" },
        },
      },
    }, headers: headers

    links = user.reload.hot_links
    expect(links.first["hold"]).to eq("kind" => "invocation", "value" => "undo_shower", "inline" => false)
    expect(links.first["action"]).to eq("kind" => "command", "value" => "log Shower", "inline" => false)
    expect(links.drop(1).pluck("hold")).to eq([nil, nil])
  end

  it "keeps a log's event and notes, its hold being the take-back, and a hold to run", :aggregate_failures do
    patch app_hot_links_path, params: {
      hot_links: {
        "0" => {
          title:  "Z",
          action: { kind: "log", value: " Z ", notes: "Chelsea" },
          hold:   { kind: "invocation", value: "undo_log name:Z" },
        },
        "1" => {
          title:       "Shower",
          hold_to_run: "true",
          action:      { kind: "log", value: "Shower" },
        },
        "2" => {
          title:       "Car",
          hold_to_run: "true",
          action:      { kind: "command", value: "start car" },
          hold:        { kind: "command", value: "stop car" },
        },
        "3" => {
          title:       "Ask",
          hold_to_run: "true",
          action:      { kind: "prompt", send_as: "familiar" },
        },
      },
    }, headers: headers

    links = user.reload.hot_links
    expect(links.first["action"]).to eq("kind" => "log", "value" => "Z", "notes" => "Chelsea")
    expect(links.pluck("hold")).to eq([nil, nil, nil, nil])
    expect(links.pluck("hold_to_run")).to eq([nil, true, true, nil])
  end

  it "keeps a folder's links in order, only ones the watch runs, never itself", :aggregate_failures do
    patch app_hot_links_path, params: {
      hot_links: {
        "0" => { id: "water", title: "Water", action: { kind: "command", value: "Log Water" } },
        "1" => { id: "agenda", title: "Agenda", action: { kind: "open", value: "/agenda" } },
        "2" => { id: "gas", title: "Gas", action: { kind: "familiar", value: "Got gas" } },
        "3" => {
          id:     "car",
          title:  "Car",
          icon:   "car.fill",
          action: { kind: "folder", links: ["gas", "car", "agenda", "gone", "water"] },
        },
      },
    }, headers: headers

    links = user.reload.hot_links
    expect(links.last["action"]).to eq("kind" => "folder", "links" => ["gas", "water"])
    expect(AppDevices::HotLinkPlaces.call(user)).to eq(
      phone_menu: ["water", "agenda", "gas"],
      watch:      ["water", "gas", "car"],
    )
    payload = issued.first.reload.serialize
    expect(payload[:hot_links].pluck("id")).to eq(["water", "agenda", "gas"])
    expect(payload[:hot_link_folders].pluck("id")).to eq(["car"])
  end

  it "keeps where a voice link sends, and gives it to the watch alone", :aggregate_failures do
    list = user.lists.create!(name: "Todo")
    patch app_hot_links_path, params: {
      hot_links: {
        "0" => { id: "water", title: "Water", action: { kind: "command", value: "Log Water" } },
        "1" => {
          id:     "say",
          title:  "Say",
          action: { kind: "voice", send_as: "familiar", value: "left over", prefix: "Note: " },
        },
        "2" => { id: "todo", title: "Todo", action: { kind: "voice", send_as: "list_toggle", value: list.id } },
      },
    }, headers: headers

    expect(user.reload.hot_links.pluck("action")).to eq([
      { "kind" => "command", "value" => "Log Water" },
      { "kind" => "voice", "send_as" => "familiar", "prefix" => "Note: " },
      { "kind" => "voice", "send_as" => "list_toggle", "value" => list.id.to_s },
    ])
    expect(AppDevices::HotLinkPlaces.call(user)).to eq(phone_menu: ["water"], watch: ["water", "say", "todo"])
    payload = issued.first.reload.serialize
    expect(payload[:hot_links].pluck("id")).to eq(["water"])
    expect(payload[:hot_link_folders]).to be_empty
    expect(payload[:hot_link_watch_only].pluck("id")).to eq(["say", "todo"])

    patch app_hot_links_path, params: {
      hot_links: { "0" => { id: "todo", title: "Todo", action: { kind: "voice", send_as: "list_toggle" } } },
    }, headers: headers
    expect(response.parsed_body["message"]).to eq("Todo needs a list")
  end

  it "keeps what each list does instead, picked in that list, and sends each place its own", :aggregate_failures do
    user.update!(hot_link_places: { "phone_menu" => ["say", "lists"], "watch" => ["lists", "say"] })
    patch app_hot_links_path, params: {
      hot_links: {
        "0" => { id: "lists", title: "Lists", action: { kind: "open", value: "/lists" } },
        "1" => { id: "say", title: "Say", action: { kind: "voice", send_as: "familiar" } },
      },
    }, headers: headers

    # Picked but not yet given something to do instead: on the Hot links
    # page, kept off the watch and the phone.
    expect(AppDevices::HotLinkPlaces.picked(user.reload)).to eq(phone_menu: ["say", "lists"], watch: ["lists", "say"])
    expect(AppDevices::HotLinkPlaces.call(user)).to eq(phone_menu: ["lists"], watch: ["say"])

    patch app_hot_link_instead_path,
      params:  { id: "lists", place: "watch", instead: { action: { kind: "familiar", value: "What's on my lists?" } } },
      headers: headers,
      as:      :json
    patch app_hot_link_instead_path,
      params:  { id: "say", place: "phone_menu", instead: { action: { kind: "prompt", placeholder: "Say what?" } } },
      headers: headers,
      as:      :json
    # One the menu runs as it is keeps nothing for it.
    patch app_hot_link_instead_path,
      params:  { id: "lists", place: "phone_menu", instead: { action: { kind: "familiar", value: "never" } } },
      headers: headers,
      as:      :json

    expect(response.parsed_body["places"]["watch"]).to eq(["lists", "say"])
    links = user.reload.hot_links.index_by { |link| link["id"] }
    expect(links.transform_values { |link| link["instead"] }).to eq(
      "lists" => { "watch" => { "action" => { "kind" => "familiar", "value" => "What's on my lists?" } } },
      "say"   => { "phone_menu" => { "action" => { "kind" => "prompt", "placeholder" => "Say what?" } } },
    )
    expect(AppDevices::HotLinkPlaces.call(user)).to eq(phone_menu: ["say", "lists"], watch: ["lists", "say"])

    payload = issued.first.reload.serialize
    expect(payload[:hot_links].to_h { |link| [link["id"], link.dig("action", "kind")] }).to eq(
      "lists" => "open", "say" => "prompt",
    )
    expect(payload[:hot_link_watch_only].to_h { |link| [link["id"], link.dig("action", "kind")] }).to eq(
      "lists" => "familiar", "say" => "voice",
    )
    expect(payload[:hot_links] + payload[:hot_link_watch_only]).to all(satisfy { |link| !link.key?("instead") })

    # Saving the library from its own rows keeps what each list picked.
    patch app_hot_links_path, params: {
      hot_links: { "0" => { id: "lists", title: "My lists", action: { kind: "open", value: "/lists" } } },
    }, headers: headers
    expect(user.reload.hot_links.first["instead"]).to eq(links["lists"]["instead"])
  end

  it "draws its own icon everywhere but the app icon's menu, which shows the symbol its list picked", :aggregate_failures do
    household = user.chore_household_membership&.chore_household
    household ||= ChoreHousehold.create!(name: "Home", owner_user: user)
    user.update!(chore_household: household)
    upload = household.icons.create!(
      name:             "Can",
      image_data:       "data:image/png;base64,iVBORw0KGgo=",
      uploaded_by_user: user,
    )
    patch app_hot_links_path, params: {
      hot_links: {
        "0" => { id: "coffee", title: "Coffee", icon: "", image: "☕", action: { kind: "familiar", value: "Coffee" } },
        "1" => { id: "can", title: "Can", image: "hicon:#{upload.id}", action: { kind: "familiar", value: "Can" } },
        "2" => { id: "gear", title: "Gear", image: "ti-fa-cog", action: { kind: "familiar", value: "Gear" } },
        "3" => { id: "mug", title: "Mug", icon: "mug.fill", image: "", action: { kind: "familiar", value: "Mug" } },
      },
    }, headers: headers
    patch app_hot_link_instead_path,
      params:  { id: "coffee", place: "phone_menu", instead: { icon: "cup.and.saucer.fill" } },
      headers: headers,
      as:      :json
    # A symbol is drawn by the menu itself, so it keeps nothing for it.
    patch app_hot_link_instead_path,
      params:  { id: "mug", place: "phone_menu", instead: { icon: "star.fill" } },
      headers: headers,
      as:      :json

    links = user.reload.hot_links
    expect(links.pluck("icon")).to eq(["☕", "hicon:#{upload.id}", "ti-fa-cog", "mug.fill"])
    expect(links.pluck("instead")).to eq([{ "phone_menu" => { "icon" => "cup.and.saucer.fill" } }, nil, nil, nil])

    payload = issued.first.reload.serialize
    phone = payload[:hot_links].to_h { |link| [link["id"], link.values_at("icon", "image")] }
    expect(phone).to include(
      "coffee" => ["cup.and.saucer.fill", "☕"],
      "gear"   => ["bolt.fill", "ti-fa-cog"],
      "mug"    => ["mug.fill", nil],
    )
    expect(phone["can"].last).to start_with("/hot_link_icons/")
    # The watch has no site icon font, so it gets a picture of the gear.
    expect(payload[:hot_link_watch_only].map { |link| [link["id"], link["image"]] }).to eq(
      [["gear", "/hot_link_icons/site/ti-fa-cog.png"]],
    )

    get phone["can"].last
    expect(response.media_type).to eq("image/png")
    expect(response.body.bytes.first(4)).to eq([0x89, 0x50, 0x4E, 0x47])
    expect(response.headers["Cache-Control"]).to include("public")

    get hot_link_site_icon_path("ti-fa-cog", format: :svg)
    expect(response.media_type).to eq("image/svg+xml")
    expect(Nokogiri::XML(response.body).at_css("path")["d"]).to start_with("M")

    get hot_link_icon_path("not-signed")
    expect(response).to have_http_status(:not_found)
  end

  it "refuses a pasted image too big to send to every phone" do
    big = "data:image/png;base64,#{"A" * AppDevices::HotLinkIcons::MAX_INLINE}"
    patch app_hot_links_path, params: {
      hot_links: { "0" => { title: "Big", image: big, action: { kind: "familiar", value: "Hi" } } },
    }, headers: headers

    expect(response.parsed_body["message"]).to eq("Big's icon is too big to keep on it - upload it instead")
  end

  it "saves a new folder with only a title, empty" do
    patch app_hot_links_path, params: {
      hot_links: { "0" => { title: "Car", action: { kind: "folder" } } },
    }, headers: headers

    expect(user.reload.hot_links.first["action"]).to eq("kind" => "folder", "links" => [])
  end

  it "draws a folder's picks as inputs that save with its row" do
    user.update!(hot_links: [
      { id: "gas", title: "Gas", action: { kind: "familiar", value: "Got gas" } },
      { id: "car", title: "Car", action: { kind: "folder", links: ["gas"] } },
    ])

    get app_hot_links_path, headers: headers

    rows = Nokogiri::HTML(response.body).css("[data-hot-links-saved] [data-hot-link]")
    folder = rows.reject { |row| row["data-hot-link-new"] }.last
    inputs = folder.css("[data-hot-link-folder] [data-folder-inputs] input")
    expect(inputs.map { |input| [input["name"], input["value"]] }).to eq(
      [["hot_links[1][action][links][]", "gas"]],
    )
  end

  it "has an image of every icon, so a browser shows the ones the phone does" do
    folder = Rails.root.join("app/assets/images/hot_link_symbols")
    missing = AppDevices::HotLinks::SYMBOLS.keys.reject { |name| folder.join("#{name}.png").exist? }

    expect(missing).to be_empty, "Run bin/hot_link_symbols to draw #{missing.join(", ")}"
  end

  describe "where each link shows" do
    def link(id, kind=:command)
      value = kind == :open ? "/agenda" : "Log #{id}"
      { id: id, title: id.to_s.capitalize, action: { kind: kind, value: value } }
    end

    before {
      links = [link(:water), link(:agenda, :open), *(1..5).map { |n| link(:"log#{n}") }]
      user.reload.update!(hot_links: links, hot_link_places: {})
    }

    it "shows the first that fit until a place is chosen for, and the watch skips pages" do
      expect(AppDevices::HotLinkPlaces.call(user.reload)).to eq(
        phone_menu: ["water", "agenda", "log1", "log2"],
        watch:      ["water", "log1", "log2", "log3", "log4", "log5"],
      )
    end

    it "keeps each place's own picks in its own order and tells every phone", :aggregate_failures do
      patch app_hot_link_places_path, params: { place: :watch, ids: ["log3", "water", "agenda"] },
        headers: headers, as: :json

      # The list keeps a link the watch can't run, to be given something to do
      # instead; the watch itself never gets it.
      expect(response.parsed_body["places"]["watch"]).to eq(["log3", "water", "agenda"])
      places = issued.first.reload.serialize[:hot_link_places]
      expect(places[:watch]).to eq(["log3", "water"])
      expect(places[:phone_menu].size).to eq(4)
      expect(AppDevicePushWorker).to have_received(:perform_async).with(issued.first.id, { "settings" => true })
    end

    it "lets a place be emptied, and refuses more than it holds", :aggregate_failures do
      patch app_hot_link_places_path, params: { place: :phone_menu, ids: [] }, headers: headers, as: :json
      expect(AppDevices::HotLinkPlaces.call(user.reload)[:phone_menu]).to eq([])

      ids = ["water", "log1", "log2", "log3", "log4"]
      patch app_hot_link_places_path, params: { place: :phone_menu, ids: ids }, headers: headers, as: :json
      expect(response.parsed_body["message"]).to eq("That holds 4 hot links")
    end

    it "drops a link from every place once it's removed from the library" do
      patch app_hot_link_places_path, params: { place: :watch, ids: ["log1", "water"] },
        headers: headers, as: :json
      user.reload.update!(hot_links: user.hot_links.reject { |saved| saved["id"] == "log1" })

      expect(AppDevices::HotLinkPlaces.call(user)[:watch]).to eq(["water"])
    end

    it "has no limit on the library itself" do
      links = (1..30).to_h { |n| [n.to_s, { title: "Link #{n}", action: { kind: "command", value: "x" } }] }
      patch app_hot_links_path, params: { hot_links: links }, headers: headers

      expect(user.reload.hot_links.size).to eq(30)
    end
  end
end

require "rails_helper"

RSpec.describe "Hot link pages", type: :request do
  let(:user) { User.me }
  let!(:issued) { AppDevice.issue!(user, name: "Phone") }
  let(:headers) { { "Authorization" => "Bearer #{issued.last}" } }
  let(:links) {
    [
      { id: "water", title: "Water", icon: "drop.fill", color: "#22c55e", action: { kind: "log", value: "Water" } },
      { id: "garage", title: "Garage", action: { kind: "invocation", value: "garage:direction:open" } },
      { id: "lists", title: "Lists", action: { kind: "open", value: "/lists" } },
      { id: "check", title: "Check in", action: { kind: "check_in", value: "mood" } },
      { id: "home", title: "Home", action: { kind: "folder", links: ["garage"] } },
    ]
  }

  before {
    allow(AppDevicePushWorker).to receive(:perform_async)
    allow(ActionEventNotifier).to receive(:notify)
    user.reload.update!(hot_links: links, hot_link_pages: [])
  }

  def page_named(name)
    AppDevices::HotLinkPages.find(user.reload, name.parameterize)
  end

  it "makes a page, renames it, and refuses a name another page has", :aggregate_failures do
    post hot_link_pages_path, params: { name: " Kitchen  wall " }, headers: headers, as: :json
    expect(response.parsed_body["page"]["name"]).to eq("Kitchen wall")
    expect(Nokogiri::HTML(response.parsed_body["html"]).at_css("[data-page-title]").text).to eq("Kitchen wall")

    post hot_link_pages_path, params: { name: "Garage" }, headers: headers, as: :json
    id = page_named("Garage")["id"]

    patch hot_link_page_path(id), params: { name: "kitchen WALL" }, headers: headers, as: :json
    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body["message"]).to eq("There's already a page called kitchen WALL")

    patch hot_link_page_path(id), params: { name: "Shed" }, headers: headers, as: :json
    expect(response.parsed_body["path"]).to eq("/hot_links/shed")
    expect(AppDevices::HotLinkPages.all(user.reload).pluck("name")).to eq(["Kitchen wall", "Shed"])

    delete hot_link_page_path(id), headers: headers
    expect(AppDevices::HotLinkPages.all(user.reload).pluck("name")).to eq(["Kitchen wall"])
  end

  it "saves a page's links as a place, keeping one it can't run for its list to mark", :aggregate_failures do
    page = AppDevices::HotLinkPages.create!(user, "Kitchen")

    patch app_hot_link_places_path,
      params:  { place: page["id"], ids: ["home", "check", "water", "lists"] },
      headers: headers,
      as:      :json

    expect(response.parsed_body["places"][page["id"]]).to eq(["home", "check", "water", "lists"])
    expect(AppDevicePushWorker).not_to have_received(:perform_async)
  end

  it "draws only the page's own links and what its folders open, with the last log time", :aggregate_failures do
    page = AppDevices::HotLinkPages.create!(user, "Kitchen")
    AppDevices::HotLinkPages.save_links!(user, page["id"], ["home", "water"])
    logged_at = 10.minutes.ago.change(usec: 0)
    ActionEvent.create!(user: user, name: "water", timestamp: logged_at)

    get hot_link_page_path("kitchen", format: :json), headers: headers

    body = response.parsed_body
    expect(body["links"]).to eq(["home", "water"])
    expect(body["library"].pluck("id")).to eq(["home", "water", "garage"])
    expect(Time.zone.parse(body["logged"]["water"])).to eq(logged_at)
    expect(body["icons"].keys).to contain_exactly("drop.fill", "bolt.fill")
    expect(body["press"]).to eq("/hot_links/kitchen/press")
  end

  it "gives each drink its own last log time, by what it was" do
    drinks = [["sprite", "Sprite Zero"], ["pepsi", "Pepsi Zero"]].map { |id, notes|
      { id: id, title: notes, action: { kind: "log", value: "Drink", notes: notes } }
    }
    user.update!(hot_links: links + drinks)
    page = AppDevices::HotLinkPages.create!(user, "Tesla")
    AppDevices::HotLinkPages.save_links!(user, page["id"], ["sprite", "pepsi"])
    sprite_at = 40.minutes.ago.change(usec: 0)
    ActionEvent.create!(user: user, name: "Drink", notes: "Sprite Zero", timestamp: sprite_at)
    ActionEvent.create!(user: user, name: "Drink", notes: "Cherry Coke", timestamp: 5.minutes.ago)

    get hot_link_page_path("tesla", format: :json), headers: headers

    logged = response.parsed_body["logged"].transform_values { |at| at && Time.zone.parse(at) }
    expect(logged).to eq("drink\nsprite zero" => sprite_at, "drink\npepsi zero" => nil)
  end

  it "draws each link as the page runs it, with its own icon", :aggregate_failures do
    page = AppDevices::HotLinkPages.create!(user, "Kitchen")
    other = AppDevices::HotLinkPages.create!(user, "Hall")
    user.update!(hot_links: links + [
      {
        id:      "say",
        title:   "Say",
        icon:    "🎙️",
        action:  { kind: "voice", send_as: "familiar" },
        instead: { page["id"] => { action: { kind: "prompt", placeholder: "Say what?" } } },
      },
      { id: "gear", title: "Gear", icon: "ti-fa-cog", action: { kind: "familiar", value: "Gear" } },
    ])
    AppDevices::HotLinkPages.save_links!(user, page["id"], ["say", "check", "gear"])
    AppDevices::HotLinkPages.save_links!(user, other["id"], ["say"])

    get hot_link_page_path("kitchen", format: :json), headers: headers

    library = response.parsed_body["library"].index_by { |link| link["id"] }
    expect(response.parsed_body["links"]).to eq(["say", "gear"])
    expect(library["say"]).to include("action" => { "kind" => "prompt", "placeholder" => "Say what?" }, "image" => "🎙️")
    expect(library["say"]).not_to have_key("instead")
    expect(library["gear"]["image"]).to eq("/hot_link_icons/site/ti-fa-cog.svg")

    # Each page picks its own: the other one hasn't.
    get hot_link_page_path("hall", format: :json), headers: headers
    expect(response.parsed_body["links"]).to eq([])
  end

  it "loads nothing but itself", :aggregate_failures do
    AppDevices::HotLinkPages.create!(user, "Kitchen")

    get hot_link_page_path("kitchen"), headers: headers

    html = Nokogiri::HTML(response.body)
    expect(html.at_css("title").text).to eq("Kitchen")
    expect(html.css("link[rel=stylesheet], script[src]")).to be_empty
    expect(html.at_css("link[rel='shortcut icon']")["href"]).to eq("/arcana_favicon/favicon.ico")
    expect(html.at_css("meta[name=apple-mobile-web-app-title]")["content"]).to eq("Kitchen")
  end

  it "is missing for a page that isn't theirs" do
    get hot_link_page_path("nowhere"), headers: headers

    expect(response).to have_http_status(:not_found)
  end

  it "runs a press once, however many times it arrives, with no phone behind it", :aggregate_failures do
    AppDevices::HotLinkPages.create!(user, "Kitchen")
    press = {
      uuid:       "6B1F0C55-2A9F-4E37-9A0F-55D2B1E1C0AA",
      kind:       "log",
      key:        "Water",
      pressed_at: 2.minutes.ago.iso8601,
    }

    2.times { post press_hot_link_page_path("kitchen"), params: press, headers: headers, as: :json }

    expect(response.parsed_body).to include("status" => "processed", "duplicate" => true)
    expect(user.action_events.where(name: "Water").count).to eq(1)
    submission = user.app_device_submissions.find_by!(uuid: press[:uuid].downcase)
    expect(submission.app_device).to be_nil
    expect(submission.source).to eq("hot_link_page")
  end

  it "invokes with the page it came from" do
    AppDevices::HotLinkPages.create!(user, "Kitchen")
    allow(Arcana).to receive(:invoke)

    post press_hot_link_page_path("kitchen"),
      params:  { uuid: SecureRandom.uuid, kind: "invocation", key: "garage:direction:open" },
      headers: headers,
      as:      :json

    expect(Arcana).to have_received(:invoke).with(
      user,
      "garage",
      hash_including(direction: "open", page: "Kitchen", source: "hot_link_page"),
      auth:    :invoke,
      auth_id: user.id,
    )
  end

  it "refuses what a page can't press, saying why" do
    AppDevices::HotLinkPages.create!(user, "Kitchen")

    post press_hot_link_page_path("kitchen"),
      params:  { uuid: SecureRandom.uuid, kind: "list_change", key: "1" },
      headers: headers,
      as:      :json

    expect(response.parsed_body).to eq("status" => "failed", "error" => "unknown kind list_change")
  end
end

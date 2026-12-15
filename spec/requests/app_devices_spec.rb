require "rails_helper"

RSpec.describe "Familiar app device settings", type: :request do
  let(:user) { User.me }
  let!(:issued) { AppDevice.issue!(user, name: "Phone", apns_token: "cafe") }
  let(:device) { issued.first }
  let(:headers) { { "Authorization" => "Bearer #{issued.last}" } }

  before { allow(AppDevicePushWorker).to receive(:perform_async) }

  it "keeps a permission feature off until the phone is allowed it", :aggregate_failures do
    patch app_device_path(device), params: { features: ["", "battery", "location"] }, headers: headers
    expect(device.reload.features).to eq(["battery"])

    device.update!(permissions: { location: "granted" })
    patch app_device_path(device), params: { features: ["", "battery", "location"] }, headers: headers
    expect(device.reload.features).to contain_exactly("battery", "location")
  end

  it "saves each option as its own type and tells the phone", :aggregate_failures do
    patch app_device_path(device), params: {
      preferences: {
        push_badges:             "false",
        location_mode:           "continuous",
        location_minimum_meters: "9000",
        push_channels:           ["", "familiar", "nonsense"],
        made_up:                 "1",
      },
    }, headers: headers

    expect(device.reload.preferences).to eq(
      "push_badges"             => false,
      "location_mode"           => "continuous",
      "location_minimum_meters" => 2000,
      "push_channels"           => ["familiar"],
    )
    expect(AppDevicePushWorker).to have_received(:perform_async).with(device.id, { "settings" => true })
  end

  it "saves one switch at a time and answers with what it saved", :aggregate_failures do
    json = headers.merge("Accept" => "application/json")

    patch app_device_path(device), params: { feature: :location, on: true }, headers: json, as: :json
    expect(response.parsed_body["features"]).not_to include("location")

    patch app_device_path(device), params: { feature: :battery, on: false }, headers: json, as: :json
    expect(device.reload.features).not_to include("battery")
    expect(device.features).to include("widgets")

    patch app_device_path(device), params: { preferences: { push_channels: [] } }, headers: json, as: :json
    expect(response.parsed_body.dig("preferences", "push_channels")).to eq([])
  end

  it "answers a test in place, saying why one wasn't sent", :aggregate_failures do
    json = headers.merge("Accept" => "application/json")
    allow(Apns).to receive(:deliver).and_return(Apns::Result.new(status: 0, reason: :NotConfigured))

    post test_push_app_device_path(device, kind: :alert), headers: json

    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body["message"]).to eq("Not sent: the server has no APNs key for this build")
  end

  it "keeps a select to its own choices" do
    patch app_device_path(device), params: { preferences: { location_mode: "teleport" } }, headers: headers

    expect(device.reload.preference(:location_mode)).to eq(:significant)
  end

  it "runs one of the phone's own tasks through a push", :aggregate_failures do
    post run_app_device_path(device, task: :sync_calendar), headers: headers
    expect(AppDevicePushWorker).to have_received(:perform_async).with(device.id, { "device_task" => "sync_calendar" })

    post run_app_device_path(device, task: :format_disk), headers: headers
    expect(flash[:alert]).to eq("Unknown task")
  end

  it "renders every feature, locking the ones waiting on a permission", :aggregate_failures do
    get app_device_path(device), headers: headers

    page = Nokogiri::HTML(response.body)
    expect(page.at("#feature-toggle-battery")["disabled"]).to be_nil
    expect(page.at("#feature-toggle-location")["disabled"]).to eq("disabled")
    expect(page.css("[data-familiar-allow]").to_a.pluck("data-familiar-allow")).to include("location", "health")
  end

  # Asked for before it's allowed, a feature waits instead of going back to
  # off, and switches on by itself at the first report that says it's allowed.
  describe "a permission feature asked for before it's allowed" do
    def report(**body)
      patch "/api/ios/device", params: body, headers: headers, as: :json
    end

    it "waits, then switches on by itself once the app reports it allowed", :aggregate_failures do
      report(permissions: { location: :undetermined }, turn_on: [:location])
      expect(device.reload.features).not_to include("location")
      expect(device.waiting_on).to eq(["location"])

      report(permissions: { location: :granted })
      expect(device.reload.features).to include("location")
      expect(device.waiting_on).to be_empty
    end

    it "waits when switched on from the page, and stops waiting when switched off", :aggregate_failures do
      json = headers.merge("Accept" => "application/json")

      patch app_device_path(device), params: { feature: :location, on: true }, headers: json, as: :json
      expect(response.parsed_body["waiting_on"]).to eq(["location"])

      patch app_device_path(device), params: { feature: :location, on: false }, headers: json, as: :json
      expect(device.reload.waiting_on).to be_empty
      report(permissions: { location: :granted })
      expect(device.reload.features).not_to include("location")
    end

    it "says why a switch didn't stay on" do
      device.update!(permissions: { live_activities: "unavailable" })
      json = headers.merge("Accept" => "application/json")

      patch app_device_path(device), params: { feature: :live_activities, on: true }, headers: json, as: :json

      expect(response.parsed_body["refused"]).to eq("Phone can't run this.")
    end

    it "says nothing more when a switch stayed on" do
      json = headers.merge("Accept" => "application/json")

      patch app_device_path(device), params: { feature: :battery, on: true }, headers: json, as: :json

      expect(response.parsed_body).not_to have_key("refused")
    end

    it "shows as on, saying where to allow it, with a way to check again", :aggregate_failures do
      device.update!(waiting_on: ["location"], permissions: { location: "denied" })

      get app_device_path(device), headers: headers

      page = Nokogiri::HTML(response.body)
      expect(page.at("#feature-location")["data-familiar-waiting"]).not_to be_nil
      expect(page.at("#feature-toggle-location")["checked"]).to eq("checked")
      expect(page.at("#feature-toggle-location")["disabled"]).to be_nil
      expect(page.at("#feature-location [data-familiar-permission-note]").text).to eq("Waiting for permission")
      expect(page.at("#feature-location [data-familiar-waiting-hint]").text).to include("set to Always")
      expect(page.at("#feature-location label [data-familiar-waiting-hint]")).to be_nil
      expect(page.at("#feature-location [data-familiar-allow]").text).to eq("Check again")
    end
  end

  it "leaves out what the device can't run at all" do
    device.update!(permissions: { live_activities: "unavailable" })

    get app_device_path(device), headers: headers

    expect(Nokogiri::HTML(response.body).at("#feature-live_activities")).to be_nil
  end

  it "opens to a chat or a hearth this person has, and Familiar otherwise", :aggregate_failures do
    chat = user.conversations.create!(mode: :familiar, name: "Errands")
    hearth = user.conversations.create!(mode: :familiar, name: "Chores", metadata: { hearth: true })
    theirs = create(:user).conversations.create!(mode: :familiar, name: "Not yours")
    json = headers.merge("Accept" => "application/json")

    get app_device_path(device), headers: headers
    picker = Nokogiri::HTML(response.body).at("select[name='preferences[opens_to]']")
    choices = picker.css("option").pluck("value")
    expect(choices).to include("", "chat:#{chat.id}", "hearth:#{hearth.id}")

    opens_to = { preferences: { opens_to: "hearth:#{hearth.id}" } }
    patch app_device_path(device), params: opens_to, headers: json, as: :json
    expect(response.parsed_body.dig("preferences", "opens_to")).to eq("hearth:#{hearth.id}")

    opens_to = { preferences: { opens_to: "chat:#{theirs.id}" } }
    patch app_device_path(device), params: opens_to, headers: json, as: :json
    expect(device.reload.preference(:opens_to)).to eq("")
  end

  it "opens the only phone there is without the app's cookie" do
    get app_settings_path, headers: headers

    expect(response).to redirect_to(app_device_path(device))
  end

  it "does not show someone else's phone" do
    other, = AppDevice.issue!(create(:user), name: "Theirs")

    get app_device_path(other), headers: headers

    expect(response).not_to have_http_status(:ok)
  end

  describe "a Lists device" do
    let(:lists_device) { AppDevice.issue!(user, app: :lists, name: "Lists phone").first }

    it "shows only what Lists has, and its long-press menu in order", :aggregate_failures do
      user.lists.create!(name: "Groceries")
      hardware = user.lists.create!(name: "Hardware")
      user.user_lists.find_by(list: hardware).update!(menu_position: 0)

      get app_device_path(lists_device), headers: headers

      page = Nokogiri::HTML(response.body)
      expect(page.css("[id^='feature-toggle-']").pluck("value")).to eq(["push", "widgets"])
      expect(page.css("[name='preferences[push_channels][]']")).to be_empty
      expect(response.body).not_to include("Hot links", "Test unread count")
      menu = page.at("[data-lists-menu]")
      expect(menu["data-lists-menu"]).to eq("/lists/menu")
      expect(JSON.parse(menu["data-ids"])).to eq([hardware.id])
      expect(JSON.parse(menu["data-lists"]).pluck("name")).to include("Groceries", "Hardware")
    end

    it "can't switch on a feature Lists doesn't have", :aggregate_failures do
      lists_device.update!(permissions: { location: "granted" })
      json = headers.merge("Accept" => "application/json")

      patch app_device_path(lists_device), params: { feature: :location, on: true }, headers: json, as: :json
      patch app_device_path(lists_device), params: { feature: :battery, on: true }, headers: json, as: :json

      expect(lists_device.reload.features).to eq(["widgets"])
    end

    it "opens to a list this person has, all lists, or where it was left", :aggregate_failures do
      groceries = user.lists.create!(name: "Groceries")
      theirs = List.create!(name: "Not Theirs")
      json = headers.merge("Accept" => "application/json")

      get app_device_path(lists_device), headers: headers
      picker = Nokogiri::HTML(response.body).at("[data-lists-opens-to]")
      expect(JSON.parse(picker["data-fixed"]).pluck("value")).to eq(["", "lists"])
      expect(JSON.parse(picker["data-lists"]).pluck("id")).to include(groceries.id)
      expect(picker.at("[data-opens-search]")["value"]).to eq("Where it was left")

      opens_to = { preferences: { opens_to: "list:#{groceries.id}" } }
      patch app_device_path(lists_device), params: opens_to, headers: json, as: :json
      expect(response.parsed_body.dig("preferences", "opens_to")).to eq("list:#{groceries.id}")

      opens_to = { preferences: { opens_to: "list:#{theirs.id}" } }
      patch app_device_path(lists_device), params: opens_to, headers: json, as: :json
      expect(lists_device.reload.preference(:opens_to)).to eq("")
    end

    it "offers the icon count only while it opens to a list", :aggregate_failures do
      groceries = user.lists.create!(name: "Groceries")

      get app_device_path(lists_device), headers: headers
      expect(Nokogiri::HTML(response.body).at("[data-list-badge-row]")["hidden"]).not_to be_nil

      lists_device.configure!(preferences: { opens_to: "list:#{groceries.id}", list_badge: "1" })
      get app_device_path(lists_device), headers: headers

      page = Nokogiri::HTML(response.body)
      expect(page.at("[data-list-badge-row]")["hidden"]).to be_nil
      expect(page.at("#preference-list_badge")["checked"]).to eq("checked")
      expect(page.at("[data-opens-search]")["value"]).to eq("Groceries")
    end

    it "leaves a Familiar device's page as it was" do
      get app_device_path(device), headers: headers

      expect(Nokogiri::HTML(response.body).at("[data-lists-menu], [data-lists-opens-to]")).to be_nil
    end
  end

  # The TestFlight link the device page offers, set once by an admin.
  describe "the install link" do
    def headers_for(user)
      { "Authorization" => "Bearer #{AppDevice.issue!(user, name: "Phone").last}" }
    end

    it "is set by an admin and offered from then on", :aggregate_failures do
      link = "https://testflight.apple.com/join/AbCd1234"

      patch install_link_app_devices_path, params: { install_url: link }, headers: headers_for(User.me)

      expect(response).to redirect_to(app_devices_path)
      expect(AppDevice.install_url).to eq(link)
    end

    it "takes only an https link" do
      patch install_link_app_devices_path, params: { install_url: "http://example.com" }, headers: headers_for(User.me)

      expect(AppDevice.install_url).to be_nil
    end

    it "can't be changed by someone who isn't an admin" do
      patch install_link_app_devices_path, params: { install_url: "https://example.com" }, headers: headers_for(create(:user))

      expect(AppDevice.install_url).to be_nil
    end
  end
end

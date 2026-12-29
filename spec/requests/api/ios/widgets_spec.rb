require "rails_helper"

RSpec.describe "Familiar app widgets", type: :request do
  let(:user) { User.me }
  let(:token) { AppDevice.issue!(user, name: "Phone", widget_push_token: "w1", features: ["widgets"]).last }
  let(:headers) { { "Authorization" => "Bearer #{token}" } }

  it "draws a list with its unchecked items" do
    list = user.lists.create!(name: "Groceries")
    list.list_items.create!(name: "Milk")
    list.list_items.create!(name: "Eggs").update!(deleted_at: Time.current)

    get "/api/ios/widgets/list/#{list.id}", headers: headers

    expect(response.parsed_body).to include("name" => "Groceries", "items" => [hash_including("name" => "Milk")])
  end

  it "draws a hearth's pet with its face picture and its color, not a bare expression", :aggregate_failures do
    hearth = user.conversations.create!(
      mode:            :familiar,
      name:            "Home",
      last_message_at: Time.current,
      metadata:        { "hearth" => true },
    )

    get "/api/ios/widgets/hearth/#{hearth.id}", headers: headers

    pet = response.parsed_body["pets"].first
    expect(pet["image_url"]).to match(%r{/familiar/byte/face_\w+.*\.png})
    expect(pet["color"]).to eq(Familiar::Themes.for(:byte)[:color])
  end

  it "shows a panel a spell wrote, with its SVG as a PNG url", :aggregate_failures do
    allow(AppWidgetReloadWorker).to receive(:perform_in)
    token
    ::Arcana.cast(
      user,
      <<~ARCANA,
        panel = Widget.set("Garage Door", {
          kTitle = Keyval.new("title", "Garage")::Keyval
          kSvg = Keyval.new("svg", "<svg xmlns='http://www.w3.org/2000/svg' width='10' height='10'><rect width='10' height='10' fill='red'/></svg>")::Keyval
        })::Hash
      ARCANA
    )

    get "/api/ios/widgets/panels/garage_door", headers: headers
    expect(response.parsed_body).to include("title" => "Garage", "key" => "garage_door")
    expect(response.parsed_body["svg_image_url"]).to include("/api/ios/widgets/panels/garage_door/svg.png?v=")
    expect(AppWidgetReloadWorker).to have_received(:perform_in).with(5.seconds, user.id)
  end

  it "rasterizes a panel's SVG" do
    user.app_panels.create!(key: "dot", content: { svg: "<svg xmlns='http://www.w3.org/2000/svg' width='10' height='10'><rect width='10' height='10'/></svg>" })

    get "/api/ios/widgets/panels/dot/svg.png", params: { width: 40 }, headers: headers

    expect(response.media_type).to eq("image/png")
  end

  it "keeps a merge to the keys it names" do
    allow(AppWidgetReloadWorker).to receive(:perform_in)
    user.app_panels.create!(key: "door", content: { title: "Door", value: "Closed" })
    ::Arcana.cast(
      user,
      <<~ARCANA,
        panel = Widget.merge("door", {
          kValue = Keyval.new("value", "Open")::Keyval
        })::Hash
      ARCANA
    )

    expect(user.app_panels.find_by(key: "door").content).to eq("title" => "Door", "value" => "Open")
  end

  it "lists what's in progress with when each began and ends", :aggregate_failures do
    allow(AppWidgetReloadWorker).to receive(:perform_in)
    started = user.action_events.create!(
      name:      "PrintStart",
      notes:     "game_tray",
      data:      { estimated_seconds: 1380 },
      timestamp: 5.minutes.ago,
    ).timestamp

    get "/api/ios/widgets/progress", headers: headers

    item = response.parsed_body["items"].find { |candidate| candidate["title"] == "game_tray" }
    expect(Time.zone.parse(item["starts_at"])).to eq(started.change(usec: 0))
    expect(Time.zone.parse(item["ends_at"])).to eq(started.change(usec: 0) + 1380.seconds)
  end

  describe "the agenda" do
    let(:agenda) { create(:agenda, user: user) }

    # Items a few hours out have to land on the same day, whenever this runs.
    before { travel_to(Time.current.in_time_zone(user.timezone).noon) }

    def titles(query={})
      get "/api/ios/widgets/agenda", params: query, headers: headers
      response.parsed_body["items"].pluck("title")
    end

    it "filters with the agenda page's search, recurring occurrences included" do
      later = 2.hours.from_now
      create(:agenda_item, agenda: agenda, name: "Standup", kind: :event, start_at: later, end_at: later + 15.minutes)
      create(:agenda_item, agenda: agenda, name: "Lunch", kind: :event, start_at: later, end_at: later + 1.hour)
      create(:agenda_item, agenda: agenda, name: "Pay rent", kind: :task, start_at: later)
      tomorrow = Time.current.in_time_zone(user.timezone).to_date + 1
      create(:agenda_schedule, agenda: agenda, name: "Water plants", kind: :task, starts_on: tomorrow)

      expect(titles(q: "is:event -name:lunch", days: 3)).to eq(["Standup"])
      expect(titles(q: "plants", days: 3)).to eq(["Water plants", "Water plants"])
      expect(titles(days: 1)).to contain_exactly("Standup", "Lunch", "Pay rent")
    end

    it "leaves out what the agenda page hides and what's already over" do
      hidden = create(:agenda, user: user)
      create(:agenda_item, agenda: hidden, name: "Hidden thing", start_at: 1.hour.from_now)
      create(:agenda_item, agenda: agenda, name: "Done already", kind: :event, start_at: 3.hours.ago, end_at: 2.hours.ago)
      create(:agenda_item, agenda: agenda, name: "Still coming", start_at: 1.hour.from_now)
      AgendaPreference.for(user).update!(hidden_agenda_ids: [hidden.id])

      expect(titles(days: 1)).to eq(["Still coming"])
    end

    it "sends when and how to leave for an item with a trip, and nothing for one without", :aggregate_failures do
      start = 3.hours.from_now.change(usec: 0)
      create(
        :agenda_item,
        agenda:   agenda,
        name:     "Dentist",
        start_at: start,
        metadata: { travel: { leave_at: (start - 40.minutes).to_i, travel_minutes: 35 } },
      )
      create(:agenda_item, agenda: agenda, name: "Call mom", start_at: start)

      get "/api/ios/widgets/agenda", params: { days: 1 }, headers: headers

      items = response.parsed_body["items"].index_by { |item| item["title"] }
      expect(Time.zone.parse(items["Dentist"]["leave_at"])).to eq(start - 40.minutes)
      expect(items["Dentist"]["travel_by"]).to eq("car")
      expect(items["Call mom"]).not_to have_key("leave_at")
    end
  end
end

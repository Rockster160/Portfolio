require "rails_helper"

RSpec.describe "Familiar app submissions", type: :request do
  let(:user) { User.me }
  let(:device_and_token) { AppDevice.issue!(user, name: "Phone", features: ["battery", "health"]) }
  let(:device) { device_and_token.first }
  let(:headers) { { "Authorization" => "Bearer #{device_and_token.last}" } }

  before do
    allow(Arcana).to receive(:invoke).and_call_original
    allow(WebPushNotifications).to receive(:send_to)
  end

  def submit(**body)
    post "/api/ios/submissions", params: { id: SecureRandom.uuid, source: "test", **body }, headers: headers, as: :json
  end

  describe "two copies of one press arriving together" do
    it "answers the later one with the first one's result", :aggregate_failures do
      id = SecureRandom.uuid
      AppDeviceSubmission.create!(
        app_device: device,
        user:       user,
        uuid:       id,
        kind:       "invocation",
        key:        "ios_battery",
        status:     "processed",
        pressed_at: Time.current,
      )
      # The later copy looked before the first had saved, and saves after it has.
      looked = false
      allow(AppDeviceSubmission).to(receive(:find_by).and_wrap_original { |original, *args|
        next original.call(*args) if looked

        looked = true
        nil
      })

      post "/api/ios/submissions", params: {
        id:   id,
        kind: "invocation",
        key:  "ios_battery",
        data: { level: 100 },
      }, headers: headers, as: :json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include("duplicate" => true)
      expect(Arcana).not_to have_received(:invoke)
    end
  end

  describe "a command" do
    it "runs once with the time it was pressed, however many times it arrives", :aggregate_failures do
      allow(Incantation).to receive(:speak).and_return("Logged Water")
      id = SecureRandom.uuid
      pressed = "2026-11-20T07:02:00.000-07:00"

      2.times {
        post "/api/ios/submissions", params: {
          id: id, kind: "command", text: "Log Water", pressed_at: pressed
        }, headers: headers, as: :json
      }

      expect(Incantation).to have_received(:speak).once.with(user, "Log Water", at: Time.zone.parse(pressed))
      expect(response.parsed_body).to include("duplicate" => true, "response" => "Logged Water", "status" => "processed")
      expect(AppDeviceSubmission.where(uuid: id).count).to eq(1)
    end

    it "files a log at the press time when the words name none" do
      user.update!(role: :admin)
      submit(kind: "command", text: "Log Water", pressed_at: "2026-11-20T07:02:00-07:00")

      expect(ActionEvent.last).to have_attributes(name: "Water", timestamp: Time.zone.parse("2026-11-20T14:02:00Z"))
    end

    it "lets words that carry a time keep it" do
      submit(kind: "command", text: "Log Coffee at 6am", pressed_at: "2026-11-20T09:00:00-07:00")

      expect(ActionEvent.last.timestamp.in_time_zone(user.timezone).hour).to eq(6)
    end
  end

  describe "a press that waited for its answer" do
    before { allow(Incantation).to receive(:speak).and_return("Opening") }

    it "is refused, not run, when it arrives after the phone gave up on it", :aggregate_failures do
      id = SecureRandom.uuid
      submit(id: id, kind: "command", text: "Open the garage", wait: true, pressed_at: 2.minutes.ago.iso8601)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.parsed_body["error"]).to start_with("Not run: it arrived 2 minutes")
      expect(Incantation).not_to have_received(:speak)
      expect(AppDeviceSubmission.where(uuid: id)).to be_none
    end

    it "still runs when sent later on purpose, without waiting" do
      submit(kind: "command", text: "Open the garage", pressed_at: 2.minutes.ago.iso8601)

      expect(Incantation).to have_received(:speak)
    end

    it "runs when it arrives in time" do
      submit(kind: "command", text: "Open the garage", wait: true, pressed_at: 5.seconds.ago.iso8601)

      expect(response.parsed_body).to include("status" => "processed", "response" => "Opening")
    end
  end

  describe "an invocation" do
    it "invokes with the press time and device" do
      submit(kind: "invocation", key: "ios_hot_link", data: { name: "Garage" }, pressed_at: "2026-11-20T07:02:00-07:00")

      expect(Arcana).to have_received(:invoke).with(
        user, "ios_hot_link", hash_including(name: "Garage", device: "Phone", pressed_at: "2026-11-20T07:02:00-07:00"),
        auth: :invoke, auth_id: user.id
      )
    end

    it "reads a Shortcut's attunement-shaped string as a scope and its data", :aggregate_failures do
      submit(kind: "invocation", key: "garage:direction:open")
      submit(kind: "invocation", key: "complete-chore name:\"8oz Water\" notes:\"Ice Water\"")
      submit(kind: "invocation", key: "garage:direction:open", data: { direction: "close" })

      expect(Arcana).to have_received(:invoke).with(
        user, "garage", hash_including(direction: "open"), auth: :invoke, auth_id: user.id
      )
      expect(Arcana).to have_received(:invoke).with(
        user, "complete-chore", hash_including(name: "8oz Water", notes: "Ice Water"), anything
      )
      expect(Arcana).to have_received(:invoke).with(
        user, "garage", hash_including(direction: "close"), anything
      )
      expect(response.parsed_body).to include("response" => "Sent garage")
    end

    it "writes the battery where the dashboard reads it" do
      submit(kind: "invocation", key: "ios_battery", data: { device: "phone", level: 42, charging: true })

      expect(user.crystals.dig(:battery, :phone)).to include(value: 42, charging: true)
      expect(user.crystals.dig(:battery, :phone)).not_to have_key(:full)
    end

    it "marks a battery full when the device says so, whatever its level" do
      submit(kind: "invocation", key: "ios_battery", data: { device: "mac", level: 79, state: "full" })

      expect(user.crystals.dig(:battery, :mac)).to include(value: 79, full: true)
    end

    it "files a reading that doesn't name its device under the kind of device that sent it" do
      device.update!(platform: :macos)
      submit(kind: "invocation", key: "ios_battery", data: { level: 64, charging: false })

      expect(user.crystals.dig(:battery, :mac)).to include(value: 64)
    end

    it "fires ios_battery naming the device the reading is for, not the app that sent it" do
      device.update!(name: "Roccos MBP", platform: :macos)
      submit(kind: "invocation", key: "ios_battery", data: { device: "watch", name: "Apple Watch", level: 90 })
      submit(kind: "invocation", key: "ios_battery", data: { level: 64 })

      expect(Arcana).to have_received(:invoke).with(
        user, "ios_battery", hash_including(device: "watch", level: 90, device_id: device.id), anything
      )
      expect(Arcana).to have_received(:invoke).with(
        user, "ios_battery", hash_including(device: "mac", level: 64), anything
      )
    end

    it "tells travel which saved place a geofence crossing belongs to" do
      data = { kind: "region", action: "arrived", place: "Herriman", place_id: "105", lat: 40.48, lng: -112.0 }
      submit(kind: "invocation", key: "ios_location", data: data)

      expect(Arcana).to have_received(:invoke).with(
        user, :trytravel, hash_including(action: "arrived", via: :geofence, place_id: "105"), anything
      )
    end

    it "leaves travel and the last known position to the phone when a Mac crosses a saved place" do
      device.update!(platform: :macos)
      allow(TravelResolver).to receive(:ping)
      allow(LocationCache).to receive(:set)
      data = { kind: "region", action: "departed", place: "Home", place_id: "1", lat: 40.49, lng: -112.02 }
      submit(kind: "invocation", key: "ios_location", data: data)
      submit(kind: "invocation", key: "ios_location", data: data.merge(kind: "move").except(:action))

      expect(Arcana).not_to have_received(:invoke).with(user, :trytravel, anything, anything)
      expect(TravelResolver).not_to have_received(:ping)
      expect(LocationCache).not_to have_received(:set)
    end

    it "hands travel a move that says nothing about arriving or leaving, without a trip" do
      allow(TravelResolver).to receive(:ping)
      move = { kind: "move", lat: 40.48, lng: -112.0, speed: 12.5, accuracy: 30 }
      taken = 1.day.ago.change(usec: 0)
      submit(kind: "invocation", key: "ios_location", data: move, pressed_at: taken.iso8601)

      expect(TravelResolver).to have_received(:ping).with(
        user,
        [40.48, -112.0],
        speed:    12.5,
        accuracy: 30,
        at:       taken,
      )
      expect(Arcana).not_to have_received(:invoke).with(user, :trytravel, anything, anything)
    end

    it "fires ios_charging when the plug changes, and only then" do
      changes = []
      allow(Arcana).to receive(:invoke) { |_user, scope, payload, **|
        changes << payload.slice(:device, :charging) if scope.to_s == "ios_charging"
      }

      [false, false, true, true, false].each { |charging|
        submit(kind: "invocation", key: "ios_battery", data: { device: "watch", level: 80, charging: charging })
      }

      expect(changes).to eq([{ device: "watch", charging: true }, { device: "watch", charging: false }])
    end

    it "leaves the dashboard alone when the device says not to" do
      device.update!(preferences: { battery_writes_dashboard: false })
      submit(kind: "invocation", key: "ios_battery", data: { level: 42 })

      expect(user.crystals.get(:battery)).to be_empty
    end

    it "logs a workout as a Workout event once, however often HealthKit sends it", :aggregate_failures do
      workout = {
        uuid:             "w-1",
        type:             "running",
        started_at:       "2026-11-20T06:00:00-07:00",
        duration_minutes: 31.5,
        calories:         402.4,
        distance_miles:   3.1,
      }
      submit(kind: "invocation", key: "ios_workout", data: workout)
      submit(kind: "invocation", key: "ios_workout", data: workout)

      events = user.action_events.where(name: "Workout")
      expect(events.count).to eq(1)
      expect(events.first.data).to include("Calories" => 402, "Duration" => 32, "Distance" => 3.1, "Type" => "running")
    end

    # Health sends its whole history once, and much of it was already logged by
    # hand at the end of the workout, with no Health id to recognise it by.
    it "fills in a workout already logged by hand rather than logging it again", :aggregate_failures do
      logged = user.action_events.create!(
        name:      "Workout",
        notes:     "Climbing",
        timestamp: Time.zone.parse("2024-08-27T04:37:24Z"),
        data:      { "Calories" => "1080", "Distance" => "" },
      )

      submit(kind: "invocation", key: "ios_workout", data: {
        uuid:             "w-climb",
        type:             "mixed_cardio",
        name:             "Mixed Cardio",
        started_at:       "2024-08-27T02:13:32Z",
        ended_at:         "2024-08-27T04:37:20Z",
        duration_minutes: 143.8,
        calories:         1072,
        distance_miles:   0.4,
      })

      expect(user.action_events.where(name: "Workout").count).to eq(1)
      expect(logged.reload).to have_attributes(notes: "Climbing")
      expect(logged.data).to include(
        "Calories"     => "1080",
        "Distance"     => 0.4,
        "Duration"     => 144,
        "workout_uuid" => "w-climb",
      )
    end

    # A hand log's duration was typed, in whatever format, and often wrong (a
    # mile split saved as the whole run); the Watch's is measured.
    it "takes Health's duration over the one typed by hand, in whole minutes", :aggregate_failures do
      logged = user.action_events.create!(
        name:      "Workout",
        notes:     "Mile Run",
        timestamp: Time.zone.parse("2025-07-17T00:47:00Z"),
        data:      { "Calories" => 155, "Duration" => "0:08:34", "duration" => "00:00:00" },
      )

      submit(kind: "invocation", key: "ios_workout", data: {
        uuid: "w-run", type: "running", name: "Running", started_at: "2025-07-17T00:46:33Z",
        duration_minutes: 15.6, calories: 160
      })

      expect(logged.reload.data).to include("Duration" => 16, "Calories" => 155)
      expect(logged.data).not_to have_key("duration")
      expect(logged.notes).to eq("Mile Run")
    end

    it "titles a hand log that has none with the workout Health recorded" do
      logged = user.action_events.create!(name: "Workout", notes: "", timestamp: Time.zone.parse("2022-01-04T15:16:05Z"))

      submit(kind: "invocation", key: "ios_workout", data: {
        uuid: "w-mixed", type: "mixed_cardio", name: "Mixed Cardio", started_at: "2022-01-04T15:02:15Z",
        duration_minutes: 53.9, calories: 542
      })

      expect(logged.reload.notes).to eq("Mixed Cardio")
    end

    # The Workout Calorie Tracker asks about any Workout logged without
    # Calories, and a workout from Health is never one to ask about.
    it "takes a Health workout with no calorie reading as zero rather than leaving it open" do
      submit(kind: "invocation", key: "ios_workout", data: {
        uuid: "w-short", type: "workout", started_at: "2025-08-23T22:35:36Z", duration_minutes: 0.2
      })

      expect(user.action_events.find_by(name: "Workout").data).to include("Calories" => 0)
    end

    it "matches each of two back-to-back sessions to its own log", :aggregate_failures do
      first = user.action_events.create!(name: "Workout", notes: "Beat Saber", timestamp: Time.zone.parse("2024-08-25T04:05:28Z"))
      second = user.action_events.create!(name: "Workout", notes: "Beat Saber", timestamp: Time.zone.parse("2024-08-25T05:13:48Z"))

      submit(kind: "invocation", key: "ios_workout", data: {
        uuid: "w-a", started_at: "2024-08-25T04:05:23Z", ended_at: "2024-08-25T04:23:23Z", calories: 137
      })
      submit(kind: "invocation", key: "ios_workout", data: {
        uuid: "w-b", started_at: "2024-08-25T04:31:27Z", ended_at: "2024-08-25T05:18:33Z", calories: 341
      })

      expect(user.action_events.where(name: "Workout").count).to eq(2)
      expect(first.reload.data).to include("workout_uuid" => "w-a")
      expect(second.reload.data).to include("workout_uuid" => "w-b")
    end

    it "still logs a Health workout with no hand-logged one near it" do
      user.action_events.create!(name: "Workout", notes: "Hike", timestamp: Time.zone.parse("2024-08-25T09:00:00Z"))

      submit(kind: "invocation", key: "ios_workout", data: {
        uuid: "w-run", started_at: "2024-08-25T14:00:00Z", ended_at: "2024-08-25T14:30:00Z", calories: 300
      })

      expect(user.action_events.where(name: "Workout").count).to eq(2)
    end

    it "invokes once per change of a batched contact sync and stores none of them", :aggregate_failures do
      submit(kind: "invocation", key: "ios_contacts", data: {
        action:  "batch",
        changes: [
          { action: "added", contact: { id: "CN-1", name: "Eve", phones: ["(801) 555-0100"] } },
          { action: "added", contact: { id: "CN-2", name: "Kevin", emails: ["k@example.com"] } },
        ],
      })
      submit(kind: "invocation", key: "ios_contacts", data: {
        action: "updated", contact: { id: "CN-1", name: "Eve", nickname: "Evie" }
      })

      expect(user.contacts.where(apple_contact_id: ["CN-1", "CN-2"])).to be_empty
      expect(Arcana).to have_received(:invoke).with(user, "ios_contacts", anything, anything).exactly(3).times
    end

    it "saves a shared place as a new contact with its address" do
      submit(kind: "invocation", key: "ios_contacts", data: {
        action: "added", save: true, contact: { name: "Taco Spot", street: "1 Main St", lat: 40.5, lng: -111.9 }
      })

      contact = user.contacts.find_by(name: "Taco Spot")
      expect(contact.addresses.first).to have_attributes(street: "1 Main St", lat: 40.5, lng: -111.9, primary: true)
    end
  end

  describe "a list tick" do
    let(:list) { user.lists.create!(name: "Groceries") }

    it "checks an item and adds a new one", :aggregate_failures do
      item = list.list_items.create!(name: "Milk")

      submit(kind: "list_toggle", key: list.id.to_s, data: { item_id: item.id, checked: true })
      expect(item.reload).to be_deleted

      submit(kind: "list_toggle", key: list.id.to_s, text: "Eggs")
      expect(ListItem.where(list_id: list.id).pluck(:name)).to include("Eggs")
    end

    it "toggles the item a hot link names, adding it when the list doesn't have it", :aggregate_failures do
      item = list.list_items.create!(name: "Milk")

      submit(kind: "list_toggle", key: list.id.to_s, data: { item: "milk" })
      expect(item.reload).to be_deleted

      submit(kind: "list_toggle", key: list.id.to_s, data: { item: "Milk" })
      expect(item.reload).not_to be_deleted

      submit(kind: "list_toggle", key: list.id.to_s, data: { item: "Bread" })
      expect(ListItem.where(list_id: list.id).pluck(:name)).to include("Bread")
    end
  end

  describe "a Lists app change" do
    let(:list) { user.lists.create!(name: "Groceries") }

    it "adds once though the page already sent the same change", :aggregate_failures do
      change_id = SecureRandom.uuid
      change = { uuid: change_id, list_id: list.id, kind: "add", name: "Milk" }
      ListChanges.apply!(user, change)

      post "/api/ios/submissions", params: {
        id: change_id, kind: "list_change", key: list.id.to_s, data: change
      }, headers: headers, as: :json

      expect(response.parsed_body).to include("status" => "processed")
      expect(ListItem.where(list_id: list.id, name: "Milk").count).to eq(1)
    end

    it "checks off an item ticked on the List widget, under the submission's own uuid" do
      item = list.list_items.create!(name: "Eggs")
      change = { list_id: list.id, kind: "check", item: item.id.to_s, pressed_at: Time.current.iso8601 }

      post "/api/ios/submissions", params: {
        id: SecureRandom.uuid, kind: "list_change", key: list.id.to_s, data: change
      }, headers: headers, as: :json

      expect(item.reload).to be_deleted
    end
  end

  describe "a log" do
    let(:pressed) { 1.hour.ago.change(usec: 0) }

    it "files the event at the press with its notes, and invokes what's attuned to events", :aggregate_failures do
      submit(kind: "log", key: "Z", text: "Chelsea", pressed_at: pressed.iso8601)

      expect(user.action_events.last).to have_attributes(name: "Z", notes: "Chelsea", timestamp: pressed)
      expect(Arcana).to have_received(:invoke).with(user, :event, having_attributes(name: "Z"), any_args)
    end

    it "takes back the newest log of that name from the minutes before the hold", :aggregate_failures do
      older = user.action_events.create!(name: "Shower", timestamp: pressed - 2.minutes)
      newer = user.action_events.create!(name: "Shower", timestamp: pressed - 1.minute)

      submit(kind: "unlog", key: "shower", pressed_at: pressed.iso8601)

      expect(response.parsed_body).to include("status" => "processed", "response" => "Took back shower")
      expect(ActionEvent.exists?(newer.id)).to be(false)
      expect(ActionEvent.exists?(older.id)).to be(true)
    end

    it "takes back only the log with its notes, when it has them", :aggregate_failures do
      sprite = user.action_events.create!(name: "Drink", notes: "Sprite Zero", timestamp: pressed - 2.minutes)
      pepsi = user.action_events.create!(name: "Drink", notes: "Pepsi Zero", timestamp: pressed - 1.minute)

      submit(kind: "unlog", key: "Drink", text: "Sprite Zero", pressed_at: pressed.iso8601)

      expect(ActionEvent.exists?(sprite.id)).to be(false)
      expect(ActionEvent.exists?(pepsi.id)).to be(true)
    end

    it "drops only the log its early take-back was for, by its notes" do
      submit(kind: "unlog", key: "Drink", text: "Sprite Zero", pressed_at: (pressed + 1.minute).iso8601)
      submit(kind: "log", key: "Drink", text: "Pepsi Zero", pressed_at: pressed.iso8601)
      submit(kind: "log", key: "Drink", text: "Sprite Zero", pressed_at: (pressed + 30.seconds).iso8601)

      expect(user.action_events.where(name: "Drink").pluck(:notes)).to eq(["Pepsi Zero"])
    end

    it "never takes back one from before the window" do
      old = user.action_events.create!(name: "Shower", timestamp: pressed - 6.minutes)

      submit(kind: "unlog", key: "Shower", pressed_at: pressed.iso8601)

      expect([response.parsed_body["status"], ActionEvent.exists?(old.id)]).to eq(["failed", true])
    end

    it "drops a log whose take-back arrived first, and only that one", :aggregate_failures do
      submit(kind: "unlog", key: "Shower", pressed_at: (pressed + 1.minute).iso8601)
      submit(kind: "log", key: "Shower", pressed_at: pressed.iso8601)
      submit(kind: "log", key: "Shower", pressed_at: (pressed + 30.seconds).iso8601)

      expect(user.action_events.where(name: "Shower").pluck(:timestamp)).to eq([pressed + 30.seconds])
      expect(AppDeviceSubmission.find_by(kind: "unlog").status).to eq("processed")
    end
  end

  describe "a Live Activity button pressed with no signal" do
    around { |example| Sidekiq::Testing.fake! { example.run } }
    before { allow(AppTimerPushWorker).to receive(:perform_async) }

    it "pauses and cancels the timer once it lands", :aggregate_failures do
      timer = Familiar::Timers.create!(user: user, seconds: 600, label: "Pasta")

      submit(kind: "timer", key: timer.id.to_s, text: "pause")
      expect(timer.reload).to be_paused

      submit(kind: "timer", key: timer.id.to_s, text: "cancel")
      expect(timer.reload.archived_at).to be_present
    end
  end

  describe "an answer" do
    it "answers a summons from a notification button and completes it", :aggregate_failures do
      summons = user.summonses.create!(question: "Feeling?", options: [{ type: "choices", question: "Mood", choices: ["Good", "Meh"] }])

      submit(kind: "answer", data: { summons_id: summons.id, question: "Mood", value: "Good" })

      expect(summons.reload.response).to eq("Mood" => "Good")
      expect(Arcana).to have_received(:invoke).with(user, :summons, summons, anything)
      expect(Arcana).to have_received(:invoke).with(user, :ios_notification_action, hash_including(summons_id: summons.id), anything)
    end

    it "sends the rest of a prefilled form as it stood when one question is tapped" do
      summons = user.summonses.create!(question: "Who did: Puppy Fed?", options: [
        { type: "chips", question: "Who did it?", choices: ["Rockster160", "Alchemibluum"] },
        { type: "datetime", question: "When?", default: "2026-12-17T08:52" },
        { type: "text", question: "What did she eat?", default: "chicken" },
        { type: "text", question: "How much?" },
      ])

      submit(kind: "answer", data: { summons_id: summons.id, question: "Who did it?", value: "Alchemibluum", prefilled: true })

      expect(summons.reload.response).to eq(
        "Who did it?"       => "Alchemibluum",
        "When?"             => "2026-12-17T08:52",
        "What did she eat?" => "chicken",
      )
    end
  end

  describe "a Familiar message" do
    it "goes into the primary conversation and reads back its reply", :aggregate_failures do
      conversation = user.conversations.create!(mode: :familiar, name: "Byte")
      allow(MessageIntake).to(receive(:call).and_wrap_original { |_original, **args|
        conversation.messages.create!(user: user, direction: :outbound, state: :sent, body: args[:body])
      })

      submit(kind: "familiar", text: "hey")
      body = response.parsed_body
      message_id = body["message_id"]
      expect(MessageIntake).to have_received(:call).with(hash_including(conversation: conversation, body: "hey"))

      conversation.messages.create!(
        user: user, direction: :inbound, state: :delivered, body: "Hi!", metadata: { in_reply_to: message_id },
      )
      get "/api/ios/submissions/#{body["id"]}", headers: headers
      expect(response.parsed_body["response"]).to eq("Hi!")
    end
  end

  it "refuses an unknown kind without recording it" do
    submit(kind: "teleport")

    expect(response).to have_http_status(:unprocessable_entity)
    expect(AppDeviceSubmission.count).to eq(0)
  end

  it "records a failure on the row instead of raising" do
    submit(kind: "spell", key: "999999")

    expect(response.parsed_body).to include("status" => "failed")
  end
end

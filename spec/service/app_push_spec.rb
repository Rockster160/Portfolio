require "rails_helper"

RSpec.describe AppPush do
  let(:user) { User.me }
  let(:device) {
    AppDevice.issue!(user, name: "Phone", apns_token: "abc", features: ["push", "actionable_notifications"]).first
  }
  let(:sent) { [] }

  before do
    device
    allow(Apns).to receive(:deliver) { |**args|
      sent << args
      Apns::Result.new(status: 200)
    }
  end

  it "turns a web push payload into an alert with the badge, tag and link" do
    described_class.deliver(
      user, {
        title: "Byte",
        body:  "Dinner's ready",
        tag:   "familiar-9",
        data:  { url: "/familiar", count: 3, conversation_id: 4 },
      }, channel: :familiar
    )

    expect(sent.sole[:payload]).to include(
      aps:             hash_including(
        alert:       { title: "Byte", body: "Dinner's ready" },
        badge:       3,
        "thread-id": "familiar",
        category:    "familiar.reply",
      ),
      tag:             "familiar-9",
      url:             "/familiar",
      conversation_id: 4,
    )
  end

  it "rings a fired timer with the sound it makes on the page", :aggregate_failures do
    sound = { when: { type: :complete }, then: { type: :sound, chime: :bell, cadence: "10s" } }
    chimed = create(:timer, user: user, callbacks: [sound])
    familiar = create(:timer, user: user, timer_page: Familiar::Timers.page_for(user))
    plain = create(:timer, user: user)

    expect([chimed, familiar, plain].map(&:alert_sound)).to eq([:timer_bell_10s, :familiar_alarm, nil])

    described_class.deliver(user, { title: "Tea", sound: chimed.alert_sound }, channel: :timers)
    described_class.deliver(user, { title: "Hi" }, channel: :familiar)
    expect(sent.map { |args| args.dig(:payload, :aps, :sound) }).to eq(["timer_bell_10s.caf", "default"])
  end

  it "sends a count with nothing to show as a badge, and empties the tray at zero", :aggregate_failures do
    described_class.deliver(user, { data: { count: 0 } }, channel: :familiar)

    expect(sent.pluck(:push_type)).to eq([:alert, :background])
    expect(sent.first[:payload]).to eq(aps: { badge: 0 })
    expect(sent.last[:payload]).to include(clear_all: true)
  end

  it "takes a dismissed tag off the phone" do
    described_class.deliver(user, { dismiss: true, tag: "timer-4" }, channel: :timers)

    expect(sent.sole).to include(push_type: :background, payload: hash_including(remove_tags: ["timer-4"]))
  end

  it "leaves Agenda's notifications to the Agenda app, whatever the Familiar app saved" do
    device.update!(preferences: { push_channels: ["familiar", "agenda"] })
    calendar = AppDevice.issue!(user, name: "Phone", apns_token: "def", app: :agenda, features: ["push"]).first

    described_class.deliver(user, { title: "Soccer practice" }, channel: :agenda)

    expect(sent.pluck(:token)).to eq([calendar.apns_token])
  end

  it "skips a channel the device didn't ask for" do
    device.update!(preferences: { push_channels: ["familiar"] })
    described_class.deliver(user, { title: "Chore" }, channel: :chores)

    expect(sent).to be_empty
  end

  it "leaves the badge off when the device turned badges off" do
    device.update!(preferences: { push_badges: false })
    described_class.deliver(user, { title: "Hi", data: { count: 2 } }, channel: :familiar)

    expect(sent.sole[:payload][:aps]).not_to have_key(:badge)
  end

  it "carries buttons only to a device that answers from notifications", :aggregate_failures do
    payload = {
      title: "Garage open",
      data:  { actions: [{ id: "action-1", title: "Close", value: "1" }], answer: { kind: :action, request_id: "r1" } },
    }
    described_class.deliver(user, payload, channel: :familiar)
    expect(sent.last[:payload]).to include(actions: [hash_including(title: "Close")], answer: { kind: :action, request_id: "r1" })
    expect(sent.last[:payload][:aps][:category]).to eq("familiar.dynamic")

    device.update!(features: ["push"])
    described_class.deliver(user, payload, channel: :familiar)
    expect(sent.last[:payload]).not_to have_key(:actions)
  end

  describe "a Lists device" do
    let(:lists_device) {
      AppDevice.issue!(user, app: :lists, name: "Lists", apns_token: "beef", features: ["push", "widgets"]).first
    }

    before { lists_device }

    # Every channel is Familiar's, so a Lists phone with push on hears none of them.
    it "gets none of Familiar's notifications" do
      described_class.deliver(user, { title: "Hi", data: { count: 2 } }, channel: :familiar)

      expect(sent.pluck(:token)).to eq(["abc"])
    end

    it "is woken to redraw its widgets when it has no widget token, under its own topic", :aggregate_failures do
      described_class.reload_widgets(user)

      expect(sent.sole).to include(
        token:     "beef",
        push_type: :background,
        app:       :lists,
        payload:   hash_including(reload_widgets: true),
      )
    end

    it "has its widgets redrawn directly once it has a widget token" do
      lists_device.update!(widget_push_token: "w1")
      described_class.reload_widgets(user)

      expect(sent.sole).to include(token: "w1", push_type: :widgets, app: :lists)
    end

    it "is reached by a list's widget reload" do
      allow(AppWidgetReloadWorker).to receive(:perform_in)
      Rails.cache.delete("app_push:widgets:#{user.id}")

      described_class.reload_widgets_later([user])

      expect(AppWidgetReloadWorker).to have_received(:perform_in).with(5.seconds, user.id)
    end

    it "wears the count of the list it opens to on its icon, sent when it moves", :aggregate_failures do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      groceries = user.lists.create!(name: "Groceries Badge Spec")
      groceries.list_items.create!(name: "Milk")
      groceries.list_items.create!(name: "Eggs").update!(deleted_at: Time.current)
      lists_device.update!(preferences: { opens_to: "list:#{groceries.id}", list_badge: true })
      sent.clear

      2.times { described_class.list_badges(user) }
      expect(sent.sole).to include(token: "beef", push_type: :alert, payload: { aps: { badge: 1 } })

      lists_device.update!(preferences: { opens_to: "lists", list_badge: true })
      described_class.list_badges(user)
      expect(sent.last[:payload]).to eq(aps: { badge: 0 })
    end

    it "sends the icon count again when Apple refused the last one" do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      groceries = user.lists.create!(name: "Groceries Retry Spec")
      groceries.list_items.create!(name: "Milk")
      lists_device.update!(preferences: { opens_to: "list:#{groceries.id}", list_badge: true })
      allow(Apns).to receive(:deliver) { |**args|
        sent << args
        Apns::Result.new(status: 0, reason: :Timeout)
      }
      sent.clear

      2.times { described_class.list_badges(user) }

      expect(sent.pluck(:payload)).to eq([{ aps: { badge: 1 } }] * 2)
    end
  end

  it "forgets a token Apple says is gone" do
    allow(Apns).to receive(:deliver).and_return(Apns::Result.new(status: 410, reason: :Unregistered))
    described_class.deliver(user, { title: "Hi" }, channel: :familiar)

    expect(device.reload.apns_token).to be_nil
  end

  it "keeps web push from reaching the web app once the device stands in for it" do
    device.update!(preferences: { native_push_replaces_web_push: true })
    sub = user.push_subs.create!(channel: :familiar, endpoint: "https://web.push.apple.com/x", p256dh: "p", auth: "a", registered_at: Time.current)
    allow(Rails.env).to receive(:development?).and_return(false)
    allow(WebPushNotifications).to receive(:deliver_push)

    result = WebPushNotifications.send_to(user, { title: "Hi" }, channel: :familiar)

    expect(result).to eq("Push success")
    expect(WebPushNotifications).not_to have_received(:deliver_push).with(anything, sub, anything, anything)
    expect(sent.length).to eq(1)
  end

  describe AppDevices::NotificationActions do
    it "offers a single-choice summons's choices as buttons" do
      summons = user.summonses.create!(question: "Mood?", options: [{ type: "choices", question: "Mood", choices: ["Good", "Meh"] }])

      expect(described_class.for_summons(summons)).to include(
        actions: [hash_including(title: "Good", value: "Good"), hash_including(title: "Meh")],
        answer:  { kind: :summons, summons_id: summons.id, question: "Mood" },
      )
    end

    # The phone reads each value as text, and one that isn't drops every button.
    it "sends a yes/no or scale question's values as text, titled Yes and No", :aggregate_failures do
      summons = user.summonses.create!(question: "Done?", options: [{ type: "checkbox", question: "Done" }])

      actions = described_class.for_summons(summons)[:actions]

      expect(actions.pluck(:value)).to eq(["true", "false"])
      expect(actions.pluck(:title)).to eq(["Yes", "No"])
    end

    it "gives a text question a reply field and leaves a multi-question summons to the app", :aggregate_failures do
      text = user.summonses.create!(question: "Note?", options: [{ type: "text", question: "Note" }])
      many = user.summonses.create!(question: "Two", options: [{ type: "text", question: "A" }, { type: "text", question: "B" }])

      expect(described_class.for_summons(text)[:actions]).to eq(
        [{ id: "prompt-reply", title: "Reply", input: true, placeholder: "Note" }],
      )
      expect(described_class.for_summons(many)).to eq({})
    end

    it "offers buttons for a who-did-it question whose time is already filled in" do
      summons = user.summonses.create!(question: "Who did: Puppy Down?", options: [
        {
          type:     "chips",
          question: "Who did it?",
          choices:  ["Rockster160", "Alchemibluum", "Eve"],
          labels:   { Rockster160: "Me", Alchemibluum: "Chelsea" },
        },
        { type: "datetime", question: "When?", default: "2026-12-17T08:29" },
      ])

      expect(described_class.for_summons(summons)).to eq(
        actions: [
          { id: "choice-Rockster160", title: "Me", value: "Rockster160" },
          { id: "choice-Alchemibluum", title: "Chelsea", value: "Alchemibluum" },
          { id: "choice-Eve", title: "Eve", value: "Eve" },
        ],
        answer:  { kind: :summons, summons_id: summons.id, question: "Who did it?", prefilled: true },
      )
    end

    it "offers a multi-question summons's shortcuts, which answer their own question alone" do
      summons = user.summonses.create!(question: "Who did: Laundry?", options: [
        {
          type:      "hidden",
          question:  "Who did it?",
          default:   "Rockster160",
          choices:   ["Rockster160", "Alchemibluum"],
          shortcuts: [{ label: "Chelsea", value: "Alchemibluum" }],
        },
        { type: "datetime", question: "When?" },
        { type: "text", question: "Other" },
      ])

      expect(described_class.for_summons(summons)).to eq(
        actions: [{ id: "choice-Alchemibluum", title: "Chelsea", value: "Alchemibluum" }],
        answer:  { kind: :summons, summons_id: summons.id, question: "Who did it?" },
      )
    end
  end
end

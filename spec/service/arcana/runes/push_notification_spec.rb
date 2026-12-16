require "rails_helper"

RSpec.describe Arcana::Runes::PushNotification do
  let(:user) { User.me }
  let(:code) {
    <<~ARCANA
      closeData = Hash.new({
        kAction = Keyval.new("action", "close")::Keyval
      })::Hash
      noteData = Hash.new({})::Hash
      sent = PushNotification.notify({
        nTitle = PushNotificationData.title("Garage is open")::PushNotificationData
        nButtons = PushNotificationData.buttons({
          bClose = PushNotificationButton.button("Close it", "garage", closeData, false)::PushNotificationButton
          bNote = PushNotificationButton.button("Why?", "garage_note", noteData, true)::PushNotificationButton
        })::PushNotificationData
      })::Any
    ARCANA
  }
  let(:device) {
    AppDevice.issue!(
      user,
      name:             "Phone",
      apns_token:       "abc",
      apns_environment: "development",
      features:         ["push", "actionable_notifications"],
    ).first
  }

  let(:deliveries) { [] }

  before {
    allow(Apns).to receive(:deliver) { |**args|
      deliveries << args
      Apns::Result.new(status: 200)
    }
  }

  it "validates" do
    expect { Arcana::Validator.validate!(code) }.not_to raise_error
  end

  it "puts a button on the phone for each one, each invoking its own scope when pressed", :aggregate_failures do
    device
    ::Arcana.cast(user, code)

    payload = deliveries.find { |args| args[:push_type] == :alert }[:payload]
    expect(payload[:aps]).to include(alert: { title: "Garage is open" }, category: "familiar.dynamic")
    expect(payload[:actions]).to eq([
      { id: "button_0", title: "Close it" },
      { id: "button_1", title: "Why?", input: true },
    ])
    pressed = payload[:button_actions].transform_keys(&:to_s)
    expect(pressed["button_0"]).to include(kind: :invocation, value: "garage")
    expect(pressed["button_0"][:data].to_h.stringify_keys).to eq("action" => "close")
    expect(pressed["button_1"]).to include(kind: :invocation, value: "garage_note")
  end

  it "takes a tagged notification off the phone app with a silent push" do
    device
    ::Arcana.cast(user, %(gone = PushNotification.dismiss("garage")::Any))

    expect(deliveries.sole).to include(
      push_type: :background,
      payload:   hash_including(remove_tags: ["garage"]),
    )
  end

  it "keeps the buttons out of what a browser draws" do
    sent = []
    allow(WebPushNotifications).to receive(:send_to) { |_user, payload, **| sent << payload }

    ::Arcana.cast(user, code)

    expect(sent.first).to include(title: "Garage is open")
    expect(sent.first.keys).not_to include(:actions, :buttons, :button_actions)
  end
end

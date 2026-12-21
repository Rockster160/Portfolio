require "rails_helper"

RSpec.describe AgendaNotifyOthersWorker do
  let(:actor)   { create(:user, username: "Robin") }
  let(:partner) { create(:user) }
  let(:viewer)  { create(:user) }
  let(:agenda)  { create(:agenda, user: actor, name: "Ours") }

  before do
    AgendaShare.create!(agenda: agenda, user: partner, permission: :editor)
    AgendaShare.create!(agenda: agenda, user: viewer, permission: :viewer)
    allow(WebPushNotifications).to receive(:send_to)
    allow(Familiar::CompanionDelivery).to receive(:deliver_prompt)
  end

  def pushed_to(user)
    have_received(:send_to).with(user, anything, channel: :agenda)
  end

  it "sends the others an Agenda notification, and nothing through the Familiar", :aggregate_failures do
    start = Time.find_zone(partner.timezone).parse("2026-12-22 16:30")
    item = create(
      :agenda_item,
      agenda:   agenda,
      kind:     :event,
      name:     "Dentist",
      location: "Main St",
      start_at: start,
      end_at:   start + 1.hour,
    )

    described_class.new.perform("AgendaItem", item.id, actor.id, "created")

    expect(WebPushNotifications).to pushed_to(partner).once
    expect(WebPushNotifications).to pushed_to(viewer).once
    expect(WebPushNotifications).not_to pushed_to(actor)
    said = hash_including(title: "Robin added Dentist", body: include("4:30pm @ Main St"), url: include("/agenda?date="))
    expect(WebPushNotifications).to have_received(:send_to).with(partner, said, channel: :agenda)
    expect(Familiar::CompanionDelivery).not_to have_received(:deliver_prompt)
  end

  it "says a change was a change" do
    item = create(:agenda_item, agenda: agenda, kind: :task, name: "Groceries")

    described_class.new.perform("AgendaItem", item.id, actor.id, "updated")

    expect(WebPushNotifications).to have_received(:send_to).with(
      partner, hash_including(title: "Robin changed Groceries"), channel: :agenda
    )
  end

  it "says how often a repeating event repeats" do
    schedule = create(:agenda_schedule, agenda: agenda, kind: :event, name: "Standup", duration_minutes: 30)

    described_class.new.perform("AgendaSchedule", schedule.id, actor.id, "created")

    expect(WebPushNotifications).to have_received(:send_to).with(
      partner, hash_including(title: "Robin added Standup", body: start_with("Every")), channel: :agenda
    )
  end

  it "sends nothing for an event that's gone" do
    described_class.new.perform("AgendaItem", 999_999, actor.id, "created")

    expect(WebPushNotifications).not_to have_received(:send_to)
  end
end

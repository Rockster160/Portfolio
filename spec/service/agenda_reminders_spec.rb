require "rails_helper"

RSpec.describe AgendaReminders do
  let(:user)   { create(:user) }
  let(:agenda) { create(:agenda, user: user) }
  let(:start)  { 1.day.from_now.change(min: 0) }
  let!(:item) {
    create(:agenda_item, agenda: agenda, kind: :event, name: "Dentist", start_at: start, end_at: start + 1.hour)
  }

  def due(at)
    travel_to(at) { described_class.new.claim_due.map { |reminder| reminder.item.name } }
  end

  it "comes once, that long before the start" do
    AgendaReminder.set!(user, item, minutes: 30)

    expect(due(start - 31.minutes)).to eq([])
    expect(due(start - 30.minutes)).to eq(["Dentist"])
    expect(due(start - 29.minutes)).to eq([])
  end

  it "comes once for each of several, and at the start only when that's one of them", :aggregate_failures do
    AgendaReminder.set!(user, item, minutes: [120, 30])

    expect(due(start - 120.minutes)).to eq(["Dentist"])
    expect(due(start - 60.minutes)).to eq([])
    expect(due(start - 30.minutes)).to eq(["Dentist"])
    expect(described_class.at_start?(user, item)).to be(false)
    AgendaReminder.set!(user, item, minutes: [0, 120, 30])
    expect(described_class.at_start?(user, item)).to be(true)
  end

  it "comes again when the event moves" do
    AgendaReminder.set!(user, item, minutes: 30)
    due(start - 30.minutes)
    item.update!(start_at: start + 2.hours, end_at: start + 3.hours)

    expect(due(start + 90.minutes)).to eq(["Dentist"])
  end

  it "follows the default, unless the event is turned off" do
    AgendaPreference.for(user).update!(default_reminder_minutes: [30])
    AgendaReminder.set!(user, item, minutes: [])
    expect(due(start - 30.minutes)).to eq([])

    AgendaReminder.set!(user, item, minutes: :default)
    expect(due(start - 30.minutes)).to eq(["Dentist"])
  end
end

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

  it "comes an hour before for someone who has never chosen, on a calendar shared with them too", :aggregate_failures do
    guest = create(:user)
    agenda.agenda_shares.create!(user: guest, permission: :viewer)
    names = ->(at) { travel_to(at) { described_class.new.claim_due.map { |reminder| reminder.user.id } } }

    expect(AgendaPreference.where(user: [user, guest])).to be_empty
    expect(names.call(start - 61.minutes)).to eq([])
    expect(names.call(start - 60.minutes)).to match_array([user.id, guest.id])
    expect(described_class.at_start?(user, item)).to be(false)
  end

  it "comes for a repeating event with nothing written down yet for that day" do
    item.destroy!
    create(
      :agenda_schedule,
      agenda: agenda, kind: :event, name: "Standup", start_time: "09:00", duration_minutes: 15, starts_on: Date.current,
    )
    nine = (ActiveSupport::TimeZone[user.timezone].now + 1.day).change(hour: 9)

    expect(due(nine - 60.minutes)).to eq(["Standup"])
  end

  describe "timed from leaving" do
    let(:leave) { start - 40.minutes }

    before { item.update_columns(metadata: { travel: { leave_at: leave.to_i, travel_seconds: 2400 } }) }

    it "comes that long before they have to go, and says when that is", :aggregate_failures do
      AgendaReminder.set!(user, item, minutes: ["leave-0", "leave-10"])

      expect(due(leave - 11.minutes)).to eq([])
      reminder = travel_to(leave - 10.minutes) { described_class.new.claim_due.first }
      expect(reminder.due).to eq(["leave-10"])
      body = SendDueAgendaNotificationsWorker.new.build_payload(item.reload, user, due: reminder.due)[:body]
      expect(body).to start_with("Leave at #{leave.in_time_zone(user.timezone).strftime("%-l:%M%P")}")
      expect(due(leave)).to eq(["Dentist"])
      expect(described_class.at_start?(user, item)).to be(false)
    end

    it "comes when it starts if there's no drive to time it from", :aggregate_failures do
      item.update_columns(metadata: {})
      AgendaReminder.set!(user, item, minutes: ["leave-10"])

      expect(due(start - 10.minutes)).to eq([])
      expect(described_class.at_start?(user, item)).to be(true)
    end
  end

  it "comes before it ends, and not as it starts", :aggregate_failures do
    AgendaReminder.set!(user, item, minutes: ["end-5"])

    expect(described_class.at_start?(user, item)).to be(false)
    expect(due(start + 55.minutes)).to eq(["Dentist"])
  end

  it "refuses what isn't a reminder" do
    expect { AgendaReminder.set!(user, item, minutes: ["soon"]) }.to raise_error(ActiveRecord::RecordInvalid)
  end

  it "doesn't come again for a date of a series edited without being moved", :aggregate_failures do
    item.destroy!
    series = create(
      :agenda_schedule, agenda: agenda, kind: :event, name: "Standup",
      start_time: "09:00", duration_minutes: 15, starts_on: Date.current
    )
    zone = ActiveSupport::TimeZone[user.timezone]
    day = zone.today + 2
    nine = zone.local(day.year, day.month, day.day, 9)
    expect(due(nine - 60.minutes)).to eq(["Standup"])

    row = series.agenda_items.find_by(start_at: nine) || series.build_phantom(day)
    AgendaOccurrence.apply!(row, { notes: "Bring slides", **AgendaOccurrence.detach_stamps(row) })
    expect(due(nine - 59.minutes)).to eq([])
    expect(described_class.at_start?(user, series.agenda_items.detached.sole)).to be(false)
  end

  it "comes at the start for a guest who asked for when to leave, whose drive isn't known" do
    guest = create(:user)
    item.invite!([guest], by: user)
    item.update!(metadata: { travel: { leave_at: (start - 20.minutes).to_i, travel_seconds: 1200 } })
    leave = "leave-10"
    AgendaReminder.set!(guest, item, minutes: [leave])
    timed = ->(person) {
      described_class::Reminder.new(user: person, item: item.reload, minutes: [leave]).due_at(leave)
    }

    expect(timed.call(user)).to eq(start - 30.minutes)
    expect(timed.call(guest)).to be_nil
    expect(described_class.at_start?(guest, item)).to be(true)
  end
end

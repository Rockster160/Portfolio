require "rails_helper"

# A chore marked "Show on Agenda" is one all-day event on the day it is next
# due: on its assignee's own calendar, and with nobody assigned on the Household
# calendar when it is the household's or on each person's own when it is theirs.
# Moving the event to another day reschedules the chore.
RSpec.describe ChoreAgenda do
  let(:owner)     { create(:user) }
  let(:partner)   { create(:user) }
  let(:household) { create(:chore_household, owner_user: owner) }
  let(:home)      { create(:agenda, user: owner, name: "Home") }
  let(:today)     { ChoreDay.current(owner) }

  before do
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(ActionCable.server).to receive(:broadcast)
    allow(ChoreBroadcaster).to receive(:broadcast_changes!)
    allow(ChoreListSync).to receive(:enqueue_for_household)
    allow(Arcana).to receive(:invoke)
    # Run inline, so each example is about what lands on the calendar after a
    # change rather than about Sidekiq.
    allow(ChoreAgendaSyncWorker).to receive(:perform_async) { |id| ChoreAgendaSyncWorker.new.perform(id) }
    create(:chore_household_membership, chore_household: household, user: partner, role: :member)
  end

  def own(user) = user.agendas.find_by!(name: user.username)

  def chore!(**attrs)
    Chore.create!({
      chore_household: household,
      created_by_user: owner,
      name:            "Mop",
      show_on_agenda:  true,
      sharing_mode:    :household,
      recurrence:      { freq: :daily },
    }.merge(attrs))
  end

  def days(chore)
    AgendaItem.where(chore: chore).map { |item| [item.agenda, item.occurrence_date] }
  end

  def complete!(chore, user, on: today)
    create(:chore_completion, chore: chore, user: user, day_key: on)
  end

  it "puts a personal chore on its assignee's own calendar, all day on the day it's next due" do
    weekday = Chore::WEEKDAY_KEYS[(today + 2).wday]
    chore = chore!(
      sharing_mode:     :personal,
      assigned_to_user: partner,
      recurrence:       { freq: :weekly, by_day: [weekday] },
    )

    expect(days(chore)).to eq([[own(partner), today + 2]])
    entry = AgendaItem.find_by(chore: chore)
    expect(entry).to have_attributes(kind: "event", all_day: true, name: "Mop")
    expect(entry.end_date).to eq(today + 2)
  end

  it "puts a personal chore nobody is assigned on its maker's calendar alone, on their own day" do
    mine = chore!(sharing_mode: :personal)
    complete!(mine, owner)
    theirs = chore!(sharing_mode: :personal, name: "Feed Fish", created_by_user: partner)

    expect(days(mine)).to eq([[own(owner), today + 1]])
    expect(days(theirs)).to eq([[own(partner), today]])
  end

  it "puts a household chore on the Household calendar, and on none until one is picked" do
    chore = chore!
    expect(days(chore)).to be_empty

    household.update!(agenda: home)
    expect(days(chore)).to eq([[home, today]])

    household.update!(agenda: nil)
    expect(days(chore)).to be_empty
  end

  it "puts a household chore assigned to someone on their own calendar, not the Household one" do
    household.update!(agenda: home)
    chore = chore!(assigned_to_user: partner)
    expect(days(chore)).to eq([[own(partner), today]])

    own(partner).destroy!
    ChoreAgenda.sync!(household)
    expect(days(chore)).to eq([[home, today]])
  end

  it "paints a chore's entry in its calendar's chore color, or the calendar's own without one" do
    home.update!(color: "#ff7b00")
    household.update!(agenda: home)
    chore = chore!
    paint = -> { AgendaItem.find_by(chore: chore).presentation_attrs["agenda-color"] }
    expect(paint.call).to eq("#ff7b00")

    home.update!(chore_color: "#22aa44")
    expect(paint.call).to eq("#22aa44")
    expect(AgendaItem.find_by(chore: chore).serialize[:agenda_color]).to eq("#22aa44")

    home.update!(chore_color: "#FF7B00")
    expect(home.reload.chore_color).to be_nil
    expect(paint.call).to eq("#ff7b00")
  end

  it "leaves a missed day where it was until it's done, then moves to the next" do
    household.update!(agenda: home)
    chore = travel_to(3.days.ago) { chore! }
    described_class.sync!(household)
    expect(days(chore)).to eq([[home, today - 3]])

    complete!(chore, partner)
    expect(days(chore)).to eq([[home, today + 1]])
  end

  it "keeps a Due Date until the chore is done after it" do
    household.update!(agenda: home)
    chore = chore!(marked_due_at: ChoreDay.starts_at(today + 5, owner))
    expect(days(chore)).to eq([[home, today + 5]])

    chore.update!(marked_due_at: ChoreDay.starts_at(today - 2, owner))
    expect(days(chore)).to eq([[home, today - 2]])

    complete!(chore, owner)
    expect(days(chore)).to eq([[home, today + 1]])
  end

  it "takes the entry off when the chore is taken off the agenda or archived" do
    household.update!(agenda: home)
    chore = chore!
    chore.update!(show_on_agenda: false)
    expect(days(chore)).to be_empty

    chore.update!(show_on_agenda: true)
    chore.update!(archived_at: Time.current)
    expect(days(chore)).to be_empty
  end

  it "reschedules the chore when its entry is moved, and keeps the entry where it was put" do
    household.update!(agenda: home)
    chore = chore!
    entry = AgendaItem.find_by!(chore: chore)

    entry.update!(start_at: entry.start_at + 3.days, end_at: entry.end_at + 3.days)

    expect(chore.reload.marked_due_at).to eq(ChoreDay.starts_at(today + 3, owner))
    expect(days(chore)).to eq([[home, today + 3]])
  end

  it "renames the chore when its entry is renamed, and puts a time or a kind back" do
    household.update!(agenda: home)
    chore = chore!
    entry = AgendaItem.find_by!(chore: chore)

    entry.update!(name: "Mop the kitchen", kind: :task, all_day: false, end_at: nil)

    expect(chore.reload.name).to eq("Mop the kitchen")
    expect(entry.reload).to have_attributes(name: "Mop the kitchen", kind: "event", all_day: true)
  end

  it "takes the chore off the calendar when its entry is cancelled or deleted" do
    household.update!(agenda: home)
    cancelled = chore!
    deleted = chore!(name: "Sweep")

    AgendaItem.find_by!(chore: cancelled).update!(status: :cancelled)
    AgendaItem.find_by!(chore: deleted).destroy!

    expect([cancelled.reload, deleted.reload].map(&:show_on_agenda)).to eq([false, false])
    expect(AgendaItem.where(chore: [cancelled, deleted])).to be_empty
  end

  it "sends no notification and runs no spell for a chore's entry", :aggregate_failures do
    allow(WebPushNotifications).to receive(:send_to)
    chore = chore!(show_on_agenda: false)
    entry = create(
      :agenda_item,
      agenda:   home,
      chore:    chore,
      kind:     :event,
      start_at: 5.minutes.ago,
      end_at:   1.minute.ago,
    )

    SendDueAgendaNotificationsWorker.new.perform

    expect(WebPushNotifications).not_to have_received(:send_to)
    expect(entry.reload).to have_attributes(notified_at: nil, ended_fired_at: nil)
    expect(Arcana).not_to have_received(:invoke).with(anything, :agenda_item, anything)
    expect(Arcana).not_to have_received(:invoke).with(anything, :agenda_event, anything)
  end
end

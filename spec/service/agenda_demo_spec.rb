require "rails_helper"

RSpec.describe AgendaDemo do
  let(:password) { "demo-password-1" }
  let(:demo) { described_class.new(password: password) }

  before do
    travel_to Time.zone.parse("2026-12-20 12:00 America/Denver")
    allow(CalendarWelcomeWorker).to receive(:perform_async)
  end

  def lulu = User.by_username(AgendaDemo::USERNAME).first

  it "makes an account on a family calendar with the weeks around today", :aggregate_failures do
    demo.refresh!

    expect(User.attempt_login(AgendaDemo::USERNAME, password)).to eq(lulu)
    family = lulu.agendas.find_by(name: AgendaDemo::FAMILY_CALENDAR)
    expect(family.shared_users.map(&:username)).to match_array(AgendaDemo::FAMILY)
    expect(family.shared_users.map(&:email)).to all(be_nil)
    expect(family.agenda_items.maximum(:start_at)).to be > 3.months.from_now
    expect(family.agenda_items.minimum(:start_at)).to be < 3.months.ago
    starts = family.agenda_schedules.pluck(:starts_on)
    expect(starts.uniq.size).to eq(starts.size)
    expect(starts).to all(be < Date.new(2026, 12, 1))
    still_going = family.agenda_schedules.select { |series| series.until_on.nil? || series.until_on.future? }
    expect(still_going.size).to be > 3
    expect(family.agenda_schedules.find_by(name: "Farmers market").until_on).to be_past

    waiting = AgendaInvitation.where(user: lulu, status: :needs_action)
    expect(waiting).to all(have_attributes(agenda_item: have_attributes(start_at: be > Time.current.beginning_of_day)))
    expect(waiting.count).to be >= 5
    expect(AgendaInvitation.where(user: lulu, status: :accepted)).to exist
    expect(CalendarWelcomeWorker).not_to have_received(:perform_async)
  end

  it "turns single events from the first version of the demo into series", :aggregate_failures do
    demo.refresh!
    family = lulu.agendas.find_by(name: AgendaDemo::FAMILY_CALENDAR)
    family.agenda_schedules.find_by(name: "Soccer practice").destroy!
    2.times { |week| create(:agenda_item, agenda: family, name: "Soccer practice", start_at: week.weeks.from_now) }

    said = described_class.new(password: password).refresh!

    expect(said).to include("WROTE Soccer practice as a series in place of 2 single events")
    expect(family.agenda_items.where(name: "Soccer practice", agenda_schedule_id: nil)).to be_empty
    expect(family.agenda_schedules.where(name: "Soccer practice").count).to eq(1)
  end

  it "adds nothing the second time" do
    demo.refresh!

    expect { expect(demo.refresh!).to eq(["already applied"]) }.not_to change(AgendaItem, :count)
  end

  it "comes back whole after a reviewer deletes the account", :aggregate_failures do
    demo.refresh!
    AccountClosure.new(lulu).close!

    said = described_class.new(password: password).refresh!

    expect(said).to include("WROTE the #{AgendaDemo::USERNAME} account", "WROTE Painter Family back to LuluPainter")
    expect(Agenda.find_by(name: AgendaDemo::FAMILY_CALENDAR).user).to eq(lulu)
    expect(AgendaInvitation.where(user: lulu, status: :needs_action)).to exist
  end

  it "refuses a username someone else already has" do
    create(:user, username: "SamPainter")

    expect { demo.refresh! }.to raise_error(AgendaDemo::Refused, /SamPainter/)
  end
end

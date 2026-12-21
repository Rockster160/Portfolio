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
    today = Time.zone.parse("2026-12-20 00:00 America/Denver")
    expect(family.agenda_items.where(start_at: today..(today + 1.day)).pluck(:name)).to include("Pancake breakfast")
    expect(family.agenda_items.maximum(:start_at)).to be > 5.weeks.from_now

    waiting = AgendaInvitation.where(user: lulu, status: :needs_action)
    expect(waiting).to all(have_attributes(agenda_item: have_attributes(start_at: be > Time.current.beginning_of_day)))
    expect(waiting.count).to be >= 5
    expect(AgendaInvitation.where(user: lulu, status: :accepted)).to exist
    expect(CalendarWelcomeWorker).not_to have_received(:perform_async)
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

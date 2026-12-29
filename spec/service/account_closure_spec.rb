require "rails_helper"

RSpec.describe AccountClosure do
  let(:leaving) { create(:user) }
  let(:first_on) { create(:user) }
  let(:later_on) { create(:user) }
  let(:family) { create(:agenda, user: leaving, name: "Lopez") }

  before do
    allow(CalendarWelcomeWorker).to receive(:perform_async)
    family.agenda_shares.create!(user: first_on, permission: :editor, created_at: 2.days.ago)
    family.agenda_shares.create!(user: later_on, permission: :editor)
  end

  it "hands a shared calendar to whoever joined it first and deletes the rest", :aggregate_failures do
    solo = create(:agenda, user: leaving, name: "Mine")
    item = create(:agenda_item, agenda: family, kind: :event, end_at: 1.hour.from_now)
    AgendaInvitation.create!(agenda_item: item, user: first_on, invited_by: leaving)
    AppDevice.issue!(leaving, app: :agenda, name: "iPhone", platform: :ios)

    described_class.new(leaving).close!

    expect(User.exists?(leaving.id)).to be(false)
    expect(family.reload.user).to eq(first_on)
    expect(family.agenda_shares.pluck(:user_id)).to contain_exactly(later_on.id)
    expect(Agenda.exists?(solo.id)).to be(false)
    expect(item.invitations.sole.invited_by).to be_nil
    expect(AppDevice.where(user_id: leaving.id)).to be_empty
  end

  it "hands it over under another name when they have one called the same" do
    create(:agenda, user: first_on, name: "Lopez")

    described_class.new(leaving).close!

    expect(User.exists?(leaving.id)).to be(false)
    expect(family.reload).to have_attributes(user: first_on, name: "Lopez 2")
  end

  it "leaves nothing that says who it was when something shared holds on to the row", :aggregate_failures do
    allow(leaving).to receive(:destroy!).and_raise(ActiveRecord::InvalidForeignKey)
    leaving.update!(email: "leaving@example.com")

    described_class.new(leaving).close!

    row = User.find(leaving.id)
    expect(row).to have_attributes(username: nil, email: nil, phone: nil, role: "guest")
    expect(User.attempt_login(leaving.username.to_s, "password123")).to be_nil
    expect(family.reload.user).to eq(first_on)
    expect(row.agenda_shares).to be_empty
  end
end

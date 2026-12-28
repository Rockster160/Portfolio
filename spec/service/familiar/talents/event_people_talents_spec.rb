require "rails_helper"

# Asking people to an event, reminders and the nickname, by asking for them.
RSpec.describe "Familiar event people talents" do
  let(:user)   { create(:user) }
  let(:mara)   { create(:user, username: "mara") }
  let(:ctx)    { Familiar::TalentContext.new(user) }
  let(:agenda) { create(:agenda, user: user, name: "Home") }
  let!(:item) {
    create(:agenda_item, agenda: agenda, kind: :event, name: "Family party", start_at: 1.day.from_now, end_at: 25.hours.from_now)
  }

  before { allow(WebPushNotifications).to receive(:send_to) }

  def run(name, **payload)
    talent = Familiar::Talents[name]
    talent[:execute].call(payload.merge(talent[:confirm].call(payload, ctx)[:resolved]), ctx)
  end

  it "invites someone by name and takes it back", :aggregate_failures do
    user.contacts.create!(name: "Mara Chen", friend: mara)

    expect(run(:invite_to_event, item: "family party", names: "Mara, Zed")).to include(no_account: ["Zed"])
    expect(item.invitations.reload.map(&:user)).to eq([mara])
    run(:invite_to_event, item: "family party", names: "mara", remove: "true")
    expect(item.invitations.reload).to be_empty
  end

  it "invites nobody when no one named has an account" do
    expect { run(:invite_to_event, item: "family party", names: "Zed") }.to raise_error(/have an account/)
  end

  it "sets one event's reminder, or the default", :aggregate_failures do
    run(:set_event_reminder, item: "family party", minutes: "60")
    expect(AgendaReminders.for(user, item).minutes).to eq([60])
    run(:set_event_reminder, item: "family party", minutes: "1440, 10", add: "true")
    expect(AgendaReminders.for(user, item).minutes).to eq([10, 60, 1440])

    run(:set_event_reminder, item: "family party", minutes: "leave-10, 60")
    expect(AgendaReminders.for(user, item).minutes).to eq([60, "leave-10"])

    run(:set_event_reminder, minutes: "none")
    expect(AgendaPreference.for(user).default_reminder_minutes).to eq([])
  end

  it "sets and clears their nickname" do
    run(:set_my_nickname, nickname: "Rocky")
    expect(user.reload.nickname).to eq("Rocky")
    run(:set_my_nickname, nickname: "none")
    expect(user.reload.nickname).to be_nil
  end

  it "marks an event tentative and then definite" do
    run(:edit_agenda_item, item: "family party", tentative: "true")
    expect(item.reload).to be_tentative
    run(:edit_agenda_item, item: "family party", tentative: "false")
    expect(item.reload).to be_confirmed
  end
end

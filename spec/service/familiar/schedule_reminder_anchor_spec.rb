require "rails_helper"

# "Half an hour before any interview", "ten days before anybody's birthday",
# "after my interview today" - a reminder hung off something upcoming rather
# than a clock time, so it follows the thing when the thing moves.
RSpec.describe "schedule_reminder anchored to what's coming up" do
  let(:user)   { create(:user) }
  let!(:convo) { Conversation.create!(user: user, mode: :familiar, name: "Familiar") }
  let(:msg)    { convo.messages.create!(user: user, direction: :inbound, state: :delivered, body: "ok") }
  let(:agenda) { create(:agenda, user: user, name: "Mine") }

  let(:noon) { Time.current.tomorrow.change(hour: 12, min: 0) }

  before { allow(MonitorChannel).to receive(:broadcast_to) }

  def interview!(start_at: noon)
    create(
      :agenda_item,
      agenda: agenda, name: "Interview: Bluestaq", kind: :event,
      start_at: start_at, end_at: start_at + 1.hour
    )
  end

  def ask(payload)
    Familiar::ProposalBuilder.create(
      user: user, message: msg,
      markers: [{ talent_name: :schedule_reminder, payload: payload, span: [0, 0] }]
    )
  end

  it "hangs a standing rule off the next one and keeps the expression" do
    interview!

    expect {
      ask(text: "What Bluestaq is like and what to expect", anchor: "agenda:interview-30m", kind: "prompt")
    }.to change { FamiliarReminder.where(user: user).count }.by(1)

    reminder = FamiliarReminder.where(user: user).last
    expect(reminder.fire_at).to be_within(1.second).of(noon - 30.minutes)
    expect(reminder.anchor).to eq("agenda:interview-30m")
    expect(reminder.kind).to eq("prompt")
    expect(reminder).to be_recurring
    # The key is the subscription.
    expect(Anchor.keys_for(user)).to include("agenda:interview")
  end

  it "pins one to a single item for an ask about today" do
    item = interview!

    ask(text: "Start the laundry", anchor: "agenda:end[#{item.id}]+10m")

    reminder = FamiliarReminder.where(user: user).last
    expect(reminder.fire_at).to be_within(1.second).of(noon + 1.hour + 10.minutes)
    expect(reminder).not_to be_recurring
  end

  it "parks a standing rule when there is nothing to hang it off yet" do
    ask(text: "Read up on them", anchor: "agenda:interview-30m")

    reminder = FamiliarReminder.where(user: user).last
    expect(reminder.anchor).to eq("agenda:interview-30m")
    expect(reminder.fire_at).to be_nil
  end

  it "sets nothing when a pinned one names an occurrence that isn't there" do
    expect {
      ask(text: "Read up on them", anchor: "agenda:interview[404]-30m")
    }.not_to(change { FamiliarReminder.where(user: user).count })
  end

  it "follows the interview when the interview moves" do
    item = interview!
    ask(text: "Read up on them", anchor: "agenda:interview-30m")
    reminder = FamiliarReminder.where(user: user).last

    item.update!(start_at: noon + 3.hours, end_at: noon + 4.hours)
    AnchorFeeder.call(user)

    expect(reminder.reload.fire_at).to be_within(1.second).of(noon + 2.hours + 30.minutes)
  end

  # There is no clock to edit, and a repeat editor over the top of an anchor
  # is an invitation to overwrite it.
  it "hands the reminders-list editor no time and no repeat rule", :aggregate_failures do
    interview!
    ask(text: "Read up on them", anchor: "agenda:interview-30m")

    reminder = FamiliarReminder.where(user: user).last
    row = Familiar::ReminderPresenter.rows(user, include_off: true).find { |r| r[:record_id] == reminder.id }
    expect(row[:at]).to be_nil
    expect(row[:anchored]).to be(true)
    expect(row[:freq]).to be_nil
    expect(row[:sublabel]).to be_present
  end

  it "is over rather than instantly due once the interview has been" do
    item = interview!
    ask(text: "Read up on them", anchor: "agenda:interview[#{item.id}]-30m")
    reminder = FamiliarReminder.where(user: user).last

    item.update!(start_at: 2.days.ago, end_at: 2.days.ago + 1.hour)
    AnchorFeeder.call(user)

    expect(reminder.reload.cancelled_at).to be_present
  end
end

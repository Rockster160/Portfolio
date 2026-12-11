require "rails_helper"

# A morning briefing that waits for a check-in, and is written knowing how it
# went.
RSpec.describe Familiar::BriefingHold do
  let(:user)   { create(:user) }
  let!(:convo) { user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current) }
  let!(:reminder) { Familiar::TodaySchedule.ensure!(user) }

  before do
    allow(MonitorChannel).to receive(:broadcast_to)
    allow(WebPushNotifications).to receive(:send_to_familiar)
    allow(FamiliarDeliverWorker).to receive(:perform_async)
  end

  def seeds
    convo.messages.where("metadata ->> 'familiar_action' = 'today'")
  end

  # What a check-in spell does on `briefing:due`: ask something that holds it.
  def attune_check_in!
    user.spells.create!(
      name:       "Check-in",
      attunement: "briefing:due",
      enabled:    true,
      code:       <<~'ARCANA',
        askData = Hash.new({
          askHolds = Keyval.new("holds_briefing", true)::Keyval
          askQueue = Keyval.new("queue", "morning")::Keyval
        })::Hash
        asked = Summons.create("Morning check-in", askData, {
          askFeeling = SummonsQuestion.scale("Feeling", 0, 10, 5, true)::SummonsQuestion
          askSound = SummonsQuestion.scale("Sound", 0, 10, 5, true)::SummonsQuestion
        }, true)::Summons
      ARCANA
    )
  end

  def answer(summons, response)
    summons.update!(response: response)
    Arcana.invoke(user, :summons, summons.with_arcana_attrs(status: :complete))
  end

  it "goes out on time when nothing asks first" do
    Familiar::ReminderFirer.fire!(reminder)

    expect(seeds.count).to eq(1)
  end

  it "waits for the check-in, then goes out with what they said", :aggregate_failures do
    attune_check_in!

    Familiar::ReminderFirer.fire!(reminder)

    expect(seeds).to be_empty
    asked = user.summonses.unanswered.find_by!(question: "Morning check-in")

    answer(asked, { "Feeling" => "3" })

    expect(seeds.count).to eq(1)
    seed = seeds.first
    expect(seed.body).to include("HOW THEY ARE\n- Morning check-in: Feeling: 3 of 10 (the slider starts at 5)")
    expect(seed.body).not_to include("Sound")
    expect(seed.body).to include("Let it set how you talk to them")
    expect(seed.metadata["source"]).to eq("today_scheduled")
    expect(reminder.reload.metadata).not_to have_key("held")
  end

  it "goes out in the thread that's theirs when they answer, not the one it was held in" do
    attune_check_in!
    Familiar::ReminderFirer.fire!(reminder)
    newer = user.conversations.create!(mode: :familiar, name: "Kumoko", last_message_at: Time.current)
    Conversation.pin_primary!(newer)

    answer(user.summonses.unanswered.find_by!(question: "Morning check-in"), { "Feeling" => "6" })

    expect(seeds).to be_empty
    expect(newer.messages.where("metadata ->> 'familiar_action' = 'today'").count).to eq(1)
  end

  it "keeps waiting through the follow-ups the check-in asks" do
    attune_check_in!
    Familiar::ReminderFirer.fire!(reminder)
    asked = user.summonses.unanswered.find_by!(question: "Morning check-in")

    asked.update!(response: { "Feeling" => "2" })
    follow_up = user.summonses.create!(
      question: "Meltdown", params: { holds_briefing: true, queue: "morning" }, options: [],
    )
    Arcana.invoke(user, :summons, asked.with_arcana_attrs(status: :complete))

    expect(seeds).to be_empty

    follow_up.destroy
    Arcana.invoke(user, :summons, follow_up.with_arcana_attrs(status: :skip))

    expect(seeds.count).to eq(1)
  end

  it "goes out once however many endings arrive" do
    attune_check_in!
    Familiar::ReminderFirer.fire!(reminder)
    asked = user.summonses.unanswered.find_by!(question: "Morning check-in")

    answer(asked, { "Feeling" => "3" })
    Arcana.invoke(user, :summons, asked.with_arcana_attrs(status: :complete))

    expect(seeds.count).to eq(1)
  end

  it "is not held by one left unanswered yesterday" do
    user.summonses.create!(question: "Morning check-in", params: { holds_briefing: true }, options: [], created_at: 2.days.ago)

    Familiar::ReminderFirer.fire!(reminder)

    expect(seeds.count).to eq(1)
  end

  it "doesn't ask anything when they ask for it by name" do
    attune_check_in!

    msg = Familiar::TodayBriefing.deliver!(user, convo, scheduled: true)

    expect(msg).to be_present
    expect(user.summonses).to be_empty
  end
end

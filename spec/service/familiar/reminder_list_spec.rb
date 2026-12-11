require "rails_helper"

# The inline "here's what you've got set" reminders list: it renders pending
# FamiliarReminders + active Lookouts as a manage-mode ConversationAction, and taps on
# it cancel / restore the underlying record.
RSpec.describe Familiar::ReminderList do
  let(:user) { create(:user) }
  let!(:convo) { user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current) }

  before { allow(MonitorChannel).to receive(:broadcast_to) }

  def reminder!(body:, fire_at:, recurrence: nil)
    FamiliarReminder.create!(user: user, conversation: convo, body: body, fire_at: fire_at, recurrence: recurrence)
  end

  def lookout!(body:, scope: "travel", human: nil)
    Lookout.create!(
      user: user, conversation: convo, kind: "prompt", body: body,
      invoked_scope: scope, attunement: scope, metadata: { "human_when" => human }.compact
    )
  end

  describe ".render" do
    it "builds a manage-mode action listing reminders then lookouts", :aggregate_failures do
      reminder!(body: "Vet appt", fire_at: 2.hours.from_now)
      reminder!(
        body: "Take trash out", fire_at: 1.day.from_now,
        recurrence: { "kind" => "weekly", "weekday" => "wednesday", "at" => "20:00" }
      )
      lookout!(body: "Grab prescription", human: "when you get to Costco")

      action = described_class.render(user: user, conversation: convo)

      expect(action.talent_name).to eq(described_class::TALENT_NAME)
      expect(action.multi_select).to be(true)
      expect(action.buttons.size).to eq(3)

      types = action.buttons.pluck("record_type")
      expect(types).to eq(%w[reminder reminder lookout])
      expect(action.buttons.pluck("id")).to eq([1, 2, 3])

      recurring = action.buttons.find { |b| b["label"] == "Take trash out" }
      expect(recurring["sublabel"]).to include("Wednesday")

      # The list rides on a message the client renders in manage mode.
      expect(action.message.metadata["select_mode"]).to eq("manage")
      expect(action.message.metadata["talent_name"]).to eq(described_class::TALENT_NAME)
    end

    it "posts a plain message and no action when empty", :aggregate_failures do
      expect { expect(described_class.render(user: user, conversation: convo)).to be_nil }.to change { convo.messages.count }.by(1)
      expect(ConversationAction.where(user: user)).to be_empty
    end

    it "ignores cancelled reminders and fired one-shot lookouts" do
      reminder!(body: "Live one", fire_at: 3.hours.from_now)
      reminder!(body: "Gone", fire_at: 3.hours.from_now).update!(cancelled_at: Time.current)
      lookout!(body: "Fired").update!(fired_at: Time.current)

      action = described_class.render(user: user, conversation: convo)
      expect(action.buttons.pluck("label")).to eq(["Live one"])
    end
  end

  describe ".cancel! / .restore!" do
    it "cancels the row's reminder and marks it cancelled, then restores it", :aggregate_failures do
      rem = reminder!(body: "Vet appt", fire_at: 2.hours.from_now)
      action = described_class.render(user: user, conversation: convo)
      id = action.buttons.first["id"]

      described_class.cancel!(action, id)
      expect(rem.reload.cancelled_at).to be_present
      expect(action.reload.buttons.first["status"]).to eq("cancelled")

      described_class.restore!(action, id)
      expect(rem.reload.cancelled_at).to be_nil
      expect(action.reload.buttons.first["status"]).to eq("active")
    end

    it "cancels a lookout row too, and ignores an unknown row id", :aggregate_failures do
      lookout = lookout!(body: "Grab prescription", human: "when you get to Costco")
      action = described_class.render(user: user, conversation: convo)

      expect { described_class.cancel!(action, 999) }.not_to raise_error
      described_class.cancel!(action, action.buttons.first["id"])

      expect(lookout.reload.cancelled_at).to be_present
    end

    it "never touches another user's record" do
      other = create(:user)
      other_convo = other.conversations.create!(mode: :familiar)
      foreign = FamiliarReminder.create!(user: other, conversation: other_convo, body: "Theirs", fire_at: 2.hours.from_now)

      rem = reminder!(body: "Mine", fire_at: 2.hours.from_now)
      action = described_class.render(user: user, conversation: convo)
      # Forge a button pointing at the other user's reminder.
      action.update!(buttons: [action.buttons.first.merge("record_id" => foreign.id)])

      described_class.cancel!(action, action.buttons.first["id"])
      expect(foreign.reload.cancelled_at).to be_nil
    end
  end
end

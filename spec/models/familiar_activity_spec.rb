require "rails_helper"

RSpec.describe FamiliarActivity do
  let(:user) { FactoryBot.create(:user) }
  let(:convo) { Conversation.create!(user: user, mode: :familiar, name: "T") }
  let(:msg) { convo.messages.create!(user: user, direction: :inbound, state: :delivered, body: "hi") }
  let(:log_event) { Familiar::Talents[:log_event] }
  let(:ctx) { Familiar::TalentContext.new(user, conversation: convo) }

  before { allow(ActionEventNotifier).to receive(:notify) }

  def checklist(name)
    ConversationAction.create!(
      user:         user,
      conversation: convo,
      message:      msg,
      kind:         :custom,
      talent_name:  "familiar_proposals",
      multi_select: true,
      buttons:      [{ "id" => 1, "label" => name, "talent_name" => "log_event", "payload" => { "name" => name }, "status" => "pending" }],
      decision:     {},
      talent_input: {},
    )
  end

  describe "recording from Familiar::Talents.dispatch" do
    it "records what an acting call did, with the way back", :aggregate_failures do
      outcome = Familiar::Talents.dispatch(log_event, { name: "Coffee" }, ctx)
      activity = described_class.find(outcome[:activity_id])
      event = ActionEvent.find(outcome[:data][:action_event_id])

      expect(activity).to have_attributes(user: user, conversation: convo, talent_name: "log_event", ok: true)
      expect(activity.payload).to eq("name" => "Coffee")
      expect(activity.receipt).to include("Coffee")
      expect(activity.interaction.effects.pluck(:target_type, :target_id)).to include(["ActionEvent", event.id.to_s])
      expect(outcome[:dispellable]).to be(true)
      expect(activity).to be_dispellable
    end

    it "records a failed call with its error and nothing to dispel", :aggregate_failures do
      outcome = Familiar::Talents.dispatch(log_event, { name: nil }, ctx)
      activity = described_class.find(outcome[:activity_id])

      expect(activity.ok).to be(false)
      expect(activity.error_message).to be_present
      expect(activity.reverts).to eq([])
      expect(activity).not_to be_dispellable
    end

    it "leaves a lookup out" do
      lookup = Familiar::Talents.all.find { |talent| talent[:answers] && !talent[:acts] }

      expect { Familiar::Talents.dispatch(lookup, {}, ctx) }.not_to change(described_class, :count)
    end

    it "still runs the talent when recording fails" do
      allow(described_class).to receive(:create!).and_raise(ActiveRecord::StatementInvalid)

      outcome = Familiar::Talents.dispatch(log_event, { name: "Coffee" }, ctx)

      expect(outcome).to include(ok: true)
      expect(outcome).not_to have_key(:activity_id)
    end
  end

  describe "#dispel!" do
    it "walks back a call that ran outside a checklist", :aggregate_failures do
      outcome = Familiar::Talents.dispatch(log_event, { name: "Coffee" }, ctx)
      activity = described_class.find(outcome[:activity_id])

      expect(activity.dispel!).to eq("Reverted log Coffee")
      expect(ActionEvent.exists?(outcome[:data][:action_event_id])).to be(false)
      expect(activity.reload.dispelled_at).to be_present
      expect { activity.dispel! }.to raise_error(/already been dispelled/)
    end

    # Dispelling here and unticking in the chat are the same act, so whichever
    # happens first settles the other.
    it "dispels through the checklist row, keeping the chat in step", :aggregate_failures do
      action = checklist("Tea")
      Familiar::ProposalExecutor.perform(action.id, [1])
      button = action.reload.buttons.first
      activity = described_class.find(button["activity_ids"].sole)

      activity.dispel!

      expect(ActionEvent.where(user: user).count).to eq(0)
      expect(action.reload.buttons.first).to include("status" => "dispelled", "dispellable" => false)
      expect(activity.reload.dispelled_at).to be_present
    end

    it "is settled by an untick in the chat", :aggregate_failures do
      action = checklist("Tea")
      Familiar::ProposalExecutor.perform(action.id, [1])
      activity = described_class.find(action.reload.buttons.first["activity_ids"].sole)

      Familiar::ProposalExecutor.dispel!(action.id, 1)

      expect(activity.reload.dispelled_at).to be_present
      expect(activity).not_to be_dispellable
    end

    it "does not dispel twice when the row was dispelled by asking Familiar", :aggregate_failures do
      action = checklist("Tea")
      Familiar::ProposalExecutor.perform(action.id, [1])
      activity = described_class.find(action.reload.buttons.first["activity_ids"].sole)
      # The `dispel` talent marks the row's result, not its status.
      buttons = action.buttons.map(&:deep_dup)
      buttons.first["result"]["dispelled"] = true
      action.update!(buttons: buttons)

      expect { activity.dispel! }.to raise_error(/already been dispelled/)
      expect(activity.reload.dispelled_at).to be_present
    end
  end

  it "sweeps rows past the retention window" do
    old = described_class.create!(user: user, talent_name: "log_event", created_at: (described_class::RETAIN_FOR + 1.day).ago)
    kept = described_class.create!(user: user, talent_name: "log_event")

    FamiliarActivitySweepWorker.new.perform

    expect(described_class.where(id: [old.id, kept.id]).pluck(:id)).to eq([kept.id])
  end
end

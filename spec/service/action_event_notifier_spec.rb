require "rails_helper"

# Every single-event mutation (Arcana OR Familiar) must invoke :event and send the
# live broadcast — the side effects deliberately live here, not in a model
# callback (backfills skip callbacks). Familiar's event talents were skipping both.
RSpec.describe ActionEventNotifier do
  let(:user) { create(:user) }

  before do
    allow(::Arcana).to receive(:invoke)
    allow(ActionEventBroadcastWorker).to receive(:perform_async)
    allow(UpdateActionStreak).to receive(:perform_async)
  end

  it "invokes :event and broadcasts on add" do
    ev = ActionEvent.create!(user: user, name: "Coffee", timestamp: Time.current)

    described_class.notify(user, ev, :added, auth: :familiar, auth_id: user.id)

    expect(::Arcana).to have_received(:invoke).with(user, :event, anything, hash_including(auth: :familiar, auth_id: user.id))
    expect(ActionEventBroadcastWorker).to have_received(:perform_async).with(ev.id, true)
  end

  it "re-anchors the following event's streak on removal" do
    older = ActionEvent.create!(user: user, name: "Coffee", timestamp: 2.hours.ago)
    newer = ActionEvent.create!(user: user, name: "Coffee", timestamp: 1.hour.ago)
    older.destroy!

    described_class.notify(user, older, :removed)

    expect(UpdateActionStreak).to have_received(:perform_async).with(newer.id)
  end

  # An alert is the only real-time signal there is, and the published balance
  # counts everything since the bank's last snapshot — so the figure has to be
  # rebuilt as the alert lands rather than whenever SimpleFIN is next polled.
  describe "republishing the balance" do
    it "rebuilds the figure when a transaction lands" do
      expect(::SimpleFin::DashboardCache).to receive(:refresh!)

      ev = ActionEvent.create!(
        user: user, name: "Transaction", timestamp: Time.current,
        data: { amount: 21.49, account: "(...2363)", category: "subscriptions" }
      )
      described_class.notify(user, ev, :added)
    end

    it "rebuilds it again when the transaction is taken back" do
      ev = ActionEvent.create!(
        user: user, name: "Transaction", timestamp: Time.current,
        data: { amount: 21.49, account: "(...2363)", category: "subscriptions" }
      )
      described_class.notify(user, ev, :added)

      expect(::SimpleFin::DashboardCache).to receive(:refresh!)
      described_class.notify(user, ev, :removed)
    end

    # It runs on every single-event mutation in the app, so it must cost
    # nothing for the overwhelming majority that are not transactions.
    it "leaves an ordinary event alone" do
      expect(::SimpleFin::DashboardCache).not_to receive(:refresh!)

      ev = ActionEvent.create!(user: user, name: "Coffee", timestamp: Time.current)
      described_class.notify(user, ev, :added)
    end

    # Everything it needs is already stored by the time this runs. A cache
    # write that fails must not take the alert down with it.
    it "does not take the notification down with it when it fails" do
      allow(::SimpleFin::DashboardCache).to receive(:refresh!).and_raise("nope")

      ev = ActionEvent.create!(
        user: user, name: "Transaction", timestamp: Time.current,
        data: { amount: 21.49, account: "(...2363)", category: "subscriptions" }
      )

      expect { described_class.notify(user, ev, :added) }.not_to raise_error
      expect(ActionEventBroadcastWorker).to have_received(:perform_async).with(ev.id, true)
    end
  end

  # The Caffeine bar is the bottom of the Spending cell, off the same cache, so
  # a drink has to redraw it the moment it is logged.
  describe "republishing the spending cell for caffeine" do
    it "rebuilds the cell when an event carrying milligrams lands" do
      expect(::SpendingHealth).to receive(:refresh!)

      ev = ActionEvent.create!(
        user: user, name: "Drink", timestamp: Time.current, data: { "Caffeine" => 200 },
      )
      described_class.notify(user, ev, :added)
    end

    it "leaves an event without milligrams alone" do
      expect(::SpendingHealth).not_to receive(:refresh!)

      ev = ActionEvent.create!(user: user, name: "Drink", timestamp: Time.current)
      described_class.notify(user, ev, :added)
    end
  end

  describe "Familiar event talents" do
    let!(:convo) { user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current) }
    let(:msg) { convo.messages.create!(user: user, direction: :inbound, state: :delivered, body: "ok") }

    before { allow(MonitorChannel).to receive(:broadcast_to) }

    def build(talent, payload)
      Familiar::ProposalBuilder.create(user: user, message: msg, markers: [{ talent_name: talent, payload: payload, span: [0, 0] }])
    end

    it "log_event (L2) broadcasts + invokes :event on log" do
      build(:log_event, { name: "Coffee" })
      expect(ActionEventBroadcastWorker).to have_received(:perform_async)
      expect(::Arcana).to have_received(:invoke).with(user, :event, anything, hash_including(auth: :familiar))
    end

    it "dispelling a Familiar log re-broadcasts + invokes :event again (removed)" do
      action = build(:log_event, { name: "Coffee" })[:action]
      btn = action.buttons.first

      Familiar::ProposalExecutor.dispel!(action.id, btn["id"])

      expect(ActionEvent.where(user: user, name: "Coffee")).not_to exist
      expect(ActionEventBroadcastWorker).to have_received(:perform_async).at_least(:twice) # log + dispel
    end
  end
end

require "rails_helper"

RSpec.describe ChoreWithdrawal, type: :model do
  let(:user) { create(:user) }

  it "tells the `chore_withdrawal` attunement about each write" do
    fired = []
    allow(::Arcana).to receive(:invoke) { |target, scope, payload, **|
      fired << [target, payload[:action], payload[:amount_pebbles], payload[:note]] if scope == :chore_withdrawal
    }

    withdrawal = create(:chore_withdrawal, user: user, amount_pebbles: 5, note: "snack")
    withdrawal.update!(amount_pebbles: 6)
    withdrawal.destroy!

    expect(fired).to eq([
      [user, :created, 5, "snack"],
      [user, :updated, 6, "snack"],
      [user, :destroyed, 6, "snack"],
    ])
  end
end

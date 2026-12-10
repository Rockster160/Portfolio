require "rails_helper"

RSpec.describe BankTransaction do
  let(:card) {
    BankAccount.create!(simplefin_id: "A2", name: "AMZ Prime (7283)", last4: "7283", kind: :credit)
  }
  let(:wallet) { BankAccount.create!(name: "Venmo", kind: :wallet) }

  def row(**attrs)
    described_class.create!(
      bank_account: card, transacted_at: 1.hour.ago, amount_cents: -2_000, **attrs,
    )
  end

  describe "#clearing?" do
    it "is the bank's own pending flag" do
      expect(row(simplefin_id: "T1", pending: true)).to be_clearing
    end

    it "is an alert the bank has not reported yet" do
      expect(row).to be_clearing
    end

    it "stops once the bank has reported it" do
      expect(row(simplefin_id: "T1")).not_to be_clearing
    end

    it "stops for an alert older than anything the bank could still post" do
      expect(row(transacted_at: 30.days.ago)).not_to be_clearing
    end

    it "never holds a wallet's rows, which no bank reports" do
      transaction = row(bank_account: wallet)

      expect(transaction).not_to be_clearing
      expect(transaction).to be_wallet
    end

    it "agrees with the scope on every case" do
      rows = [
        row(simplefin_id: "T1", pending: true),
        row,
        row(simplefin_id: "T2"),
        row(transacted_at: 30.days.ago),
        row(bank_account: wallet),
        row(bank_account: nil),
      ]

      expect(described_class.clearing.to_a).to match_array(rows.select(&:clearing?))
    end
  end
end

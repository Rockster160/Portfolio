require "rails_helper"

# Chase alerts and SimpleFIN describe the same purchases from two sides. This
# is the seam where they become one row, so the cases that matter are the ones
# where they meet: a merge that should happen, and every merge that should not.
RSpec.describe SimpleFin::EventTransaction do
  let(:user) { User.me }
  let!(:card) {
    BankAccount.create!(
      simplefin_id: "A2", name: "AMZ Prime (7283)", last4: "7283", kind: :credit,
    )
  }
  let!(:checking) {
    BankAccount.create!(
      simplefin_id: "A1", name: "PREMIER PLUS CKG (2363)", last4: "2363", kind: :checking,
    )
  }

  # An alert as Arcana writes it: amount POSITIVE for money spent, and an account
  # string that may or may not name anything.
  def alert(
    amount: 24.99,
    account: "(...7283)",
    category: "shopping",
    merchant: "AMAZON MKTPLACE PMTS",
    at: Time.utc(2026, 8, 10, 21, 15),
    name: "Transaction")
    ActionEvent.create!(
      user: user, name: name, timestamp: at,
      data: { amount: amount, account: account, category: category, merchant: merchant }
    )
  end

  describe ".sync" do
    # An alert fires when the purchase is made and says nothing about when it
    # will clear, which can be four days later.
    it "lands an unconfirmed transaction the moment the alert arrives", :aggregate_failures do
      row = described_class.sync(alert)

      expect(row.payee).to eq("AMAZON MKTPLACE PMTS")
      expect(row.category).to eq("shopping")
      expect(row.bank_account).to eq(card)
      expect(row.transacted_at).to eq(Time.utc(2026, 8, 10, 21, 15))
      expect(row.occurred_at).to eq(Time.utc(2026, 8, 10, 21, 15))
      expect(row.posted_at).to be_nil
      expect(row.simplefin_id).to be_nil
      expect(BankTransaction.bank_confirmed).to be_empty
    end

    # The alert says "you spent 24.99"; the card it left records -24.99.
    it "flips the sign the alert stores it under" do
      expect(described_class.sync(alert(amount: 24.99)).amount_cents).to eq(-2499)
    end

    it "reads a deposit as money arriving" do
      expect(described_class.sync(alert(amount: -4370.70)).amount_cents).to eq(437_070)
    end

    # Many alerts name no account. Blank is the answer; the likeliest account is not.
    it "leaves the account blank when the alert names none, or one we do not hold" do
      row = described_class.sync(alert(account: ""))
      expect(row.bank_account).to be_nil
      expect(row.category).to eq("shopping")

      row = described_class.sync(alert(account: "Chase Sapphire Preferred (...4842)", amount: 1.00))
      expect(row.bank_account).to be_nil
    end

    it "ignores anything that is not a Transaction event" do
      expect(described_class.sync(alert(name: "Whisper"))).to be_nil
      expect(BankTransaction.count).to be_zero
    end

    it "creates one row however many times it runs" do
      event = alert

      expect { 3.times { described_class.sync(event) } }.to(change(BankTransaction, :count).by(1))
    end

    it "carries an edited category down to the row" do
      event = alert(category: "shopping")
      row = described_class.sync(event)

      event.update!(data: event.data.merge("category" => "home"))
      described_class.sync(event)

      expect(row.reload.category).to eq("home")
    end

    # Clearing a field on the alert is not a request to uncategorize the
    # transaction it produced.
    it "does not erase a category the alert has stopped naming" do
      event = alert(category: "shopping")
      row = described_class.sync(event)

      event.update!(data: event.data.merge("category" => nil))
      described_class.sync(event)

      expect(row.reload.category).to eq("shopping")
    end

    # The alert arriving second must not produce a sibling of the row SimpleFIN
    # already reported.
    it "links to a bank row already holding the same purchase" do
      existing = BankTransaction.create!(
        simplefin_id: "TRN-1", bank_account: card, posted_at: Time.utc(2026, 8, 11),
        transacted_at: Time.utc(2026, 8, 10, 21, 15), amount_cents: -2499, payee: "AMAZON"
      )

      row = described_class.sync(alert)

      expect(row.id).to eq(existing.id)
      expect(BankTransaction.count).to eq(1)
      expect(existing.reload.category).to eq("shopping")
    end

    # Only the annotation is the event's. Re-deriving the rest would undo the
    # corrections SimpleFIN makes as a charge settles.
    it "does not overwrite the bank's own figures on a linked row" do
      existing = BankTransaction.create!(
        simplefin_id: "TRN-1", bank_account: card, posted_at: Time.utc(2026, 8, 11),
        transacted_at: Time.utc(2026, 8, 10, 21, 15), amount_cents: -2499,
        payee: "AMAZON MKTPLACE PMTS PA"
      )
      described_class.sync(alert(amount: 99.99))

      expect(existing.reload.payee).to eq("AMAZON MKTPLACE PMTS PA")
      expect(existing.amount_cents).to eq(-2499)
    end
  end

  # The bank sends one alert twice down two delivery paths. On 23 Aug that made
  # two events, two categorize summons and two ledger rows for one $19.33
  # charge, which is $19.33 off the projected balance until `balance_date`
  # moves past it. Six such pairs since February, all alert-sourced.
  describe "one alert delivered twice" do
    let(:at) { Time.utc(2026, 8, 23, 3, 31, 18) }

    def crunchy(second: 18)
      alert(
        amount: 19.33, account: "(...2363)", category: "subscriptions",
        merchant: "CRUNCHYROLL.COM", at: Time.utc(2026, 8, 23, 3, 31, second)
      )
    end

    it "lands one row, not two" do
      described_class.sync(crunchy)
      described_class.sync(crunchy(second: 19))

      expect(BankTransaction.where(payee: "CRUNCHYROLL.COM").count).to eq(1)
    end

    it "leaves the projection carrying the charge once" do
      described_class.sync(crunchy)
      described_class.sync(crunchy(second: 19))

      expect(BankTransaction.where(payee: "CRUNCHYROLL.COM").sum(:amount_cents)).to eq(-1933)
    end

    # The second alert annotates the row the first one landed rather than being
    # thrown away, so answering either categorize summons still lands somewhere.
    it "lets the second copy annotate the row the first one made" do
      first  = described_class.sync(crunchy)
      second = described_class.sync(crunchy(second: 19))

      expect(second.id).to eq(first.id)
    end

    it "keeps the row pointed at the alert that made it" do
      first = described_class.sync(crunchy)
      twin  = crunchy(second: 19)
      described_class.sync(twin)

      expect(first.reload.action_event_id).not_to eq(twin.id)
    end
  end

  # Everything the twin guard must NOT swallow. A real second purchase is
  # indistinguishable from a duplicate alert on every field except one, so each
  # of these is the whole reason the window is a minute rather than a day.
  describe "two charges that only look alike" do
    def twice(first:, second:)
      described_class.sync(alert(**first))
      described_class.sync(alert(**second))
      BankTransaction.count
    end

    it "keeps both when they are an hour apart" do
      count = twice(
        first:  { at: Time.utc(2026, 8, 10, 21, 15) },
        second: { at: Time.utc(2026, 8, 10, 22, 15) },
      )

      expect(count).to eq(2)
    end

    it "keeps both when the amounts differ by a cent" do
      count = twice(
        first:  { amount: 24.99, at: Time.utc(2026, 8, 10, 21, 15) },
        second: { amount: 25.00, at: Time.utc(2026, 8, 10, 21, 15, 20) },
      )

      expect(count).to eq(2)
    end

    it "keeps both when they are different merchants" do
      count = twice(
        first:  { merchant: "AMAZON MKTPLACE PMTS", at: Time.utc(2026, 8, 10, 21, 15) },
        second: { merchant: "CRUNCHYROLL.COM", at: Time.utc(2026, 8, 10, 21, 15, 20) },
      )

      expect(count).to eq(2)
    end

    it "keeps both when they are on different cards" do
      count = twice(
        first:  { account: "(...7283)", at: Time.utc(2026, 8, 10, 21, 15) },
        second: { account: "(...2363)", at: Time.utc(2026, 8, 10, 21, 15, 20) },
      )

      expect(count).to eq(2)
    end

    # One alert format names no merchant at all. An amount and a minute is the
    # whole of what those two rows would agree on, which is not enough to
    # decide one of them isn't real.
    it "keeps both when neither alert named a merchant" do
      count = twice(
        first:  { merchant: nil, at: Time.utc(2026, 8, 10, 21, 15) },
        second: { merchant: nil, at: Time.utc(2026, 8, 10, 21, 15, 20) },
      )

      expect(count).to eq(2)
    end

    # A row SimpleFIN has confirmed is the bank's own record of a purchase that
    # already cleared, so a fresh alert beside it is a new charge.
    it "does not annotate a row the bank has confirmed" do
      row = described_class.sync(alert(at: Time.utc(2026, 8, 10, 21, 15)))
      row.update!(simplefin_id: "sf-1")
      described_class.sync(alert(at: Time.utc(2026, 8, 10, 21, 15, 20)))

      expect(BankTransaction.count).to eq(2)
    end
  end

  describe "Venmo" do
    let!(:wallet) { BankAccount.create!(name: "Venmo", kind: :wallet) }
    let(:sent) { 1.day.ago.change(usec: 0) }

    # As the spell reading Venmo's emails writes it: the person as the
    # merchant, the note as the event's notes, and the account the email names
    # as its payment method.
    def venmo(amount: 50, account: "(...2363)", at: sent, merchant: "Eve Murton")
      ActionEvent.create!(
        user: user, name: "Transaction", timestamp: at, notes: "Gas",
        data: {
          amount:   amount,
          account:  account,
          merchant: merchant,
          category: "people",
          source:   "venmo",
        }
      )
    end

    def chase_alert(at: sent + 6.hours)
      alert(amount: 50, account: "(...2363)", merchant: "VENMO", category: "people", at: at)
    end

    it "puts a payment from the balance on the wallet, settled" do
      row = described_class.sync(venmo(account: "Venmo"))

      expect(row.bank_account).to eq(wallet)
      expect(row.amount_cents).to eq(-5_000)
      expect(row.payee).to eq("Eve Murton")
      expect(row.display_memo).to eq("Gas")
      expect(row).not_to be_clearing
    end

    it "puts money received on the wallet as a deposit" do
      row = described_class.sync(venmo(account: "Venmo", amount: -20, merchant: "Lisa Lopez"))

      expect(row.bank_account).to eq(wallet)
      expect(row.amount_cents).to eq(2_000)
    end

    # An account-less search for a $50 bank row would find any $50 charge.
    it "never links a wallet payment to a bank row" do
      stranger = BankTransaction.create!(
        simplefin_id: "TRN-9", bank_account: card, transacted_at: sent, amount_cents: -5_000,
      )

      row = described_class.sync(venmo(account: "Venmo"))

      expect(row).not_to eq(stranger)
      expect(stranger.reload.action_event_id).to be_nil
    end

    it "puts a payment from the bank on checking, pending" do
      row = described_class.sync(venmo)

      expect(row.bank_account).to eq(checking)
      expect(row).to be_clearing
    end

    it "folds the later Chase alert into the Venmo row" do
      row = described_class.sync(venmo)

      expect { described_class.sync(chase_alert) }.not_to(change(BankTransaction, :count))
      expect(row.reload.payee).to eq("Eve Murton")
      expect(row.transacted_at).to eq(sent)
    end

    it "takes over a Chase alert that got there first" do
      chase_row = described_class.sync(chase_alert(at: sent - 1.minute))
      event = venmo

      expect { described_class.sync(event) }.not_to(change(BankTransaction, :count))
      expect(chase_row.reload.action_event).to eq(event)
      expect(chase_row.payee).to eq("Eve Murton")
    end

    it "leaves a Chase alert for a different amount alone" do
      described_class.sync(venmo(amount: 20))

      expect { described_class.sync(chase_alert) }.to(change(BankTransaction, :count).by(1))
    end

    it "is one row once the bank posts the transfer" do
      row = described_class.sync(venmo)
      described_class.sync(chase_alert)

      expect(
        described_class.claim(bank_account: checking, amount_cents: -5_000, occurred_at: sent + 1.day),
      ).to eq(row)
    end
  end

  describe ".forget" do
    it "takes the row with it when the row was only ever the alert" do
      event = alert
      described_class.sync(event)

      expect { described_class.forget(event) }.to(change(BankTransaction, :count).by(-1))
    end

    # Once the bank has reported it, the row is the institution's record and
    # outlives the annotation — which is what the FK's ON DELETE SET NULL says.
    it "leaves a bank-confirmed row standing" do
      event = alert
      row = described_class.sync(event)
      row.update!(simplefin_id: "TRN-1")

      described_class.forget(event)

      expect(row.reload).to be_present
    end

    it "ignores anything that is not a Transaction event" do
      expect(described_class.forget(alert(name: "Whisper"))).to be_nil
    end
  end

  describe ".claim" do
    let(:at) { Time.utc(2026, 8, 10, 21, 15) }

    def claim(bank_account: card, amount_cents: -2499, occurred_at: nil)
      described_class.claim(
        bank_account: bank_account, amount_cents: amount_cents, occurred_at: occurred_at || at,
      )
    end

    it "finds the alert-sourced row the bank is now confirming" do
      row = described_class.sync(alert)

      expect(claim).to eq(row)
    end

    it "still finds it when the bank clears a few days later" do
      row = described_class.sync(alert)

      expect(claim(occurred_at: at + 3.days)).to eq(row)
    end

    it "finds nothing once the gap is wider than the window" do
      described_class.sync(alert)

      expect(claim(occurred_at: at + 9.days)).to be_nil
    end

    it "never claims a row the bank has already confirmed" do
      described_class.sync(alert).update!(simplefin_id: "TRN-1")

      expect(claim).to be_nil
    end

    # A refund is the same magnitude as the charge it reverses and lands within
    # days of it. Matching on magnitude is how the two become one row and the
    # refund disappears.
    it "does not claim a charge for its own refund" do
      described_class.sync(alert(amount: 24.99))

      expect(claim(amount_cents: 2499)).to be_nil
    end

    # Refusing here would let the bank's copy be inserted alongside the alert's,
    # which is a phantom transaction in every total. Closest in time wins.
    it "takes the closest of two candidates rather than neither" do
      near = described_class.sync(alert(at: at))
      described_class.sync(alert(at: at + 2.days))

      expect(claim).to eq(near)
    end

    it "prefers the row that names the account over one that names none" do
      described_class.sync(alert(account: "", at: at))
      exact = described_class.sync(alert(account: "(...7283)", at: at + 1.hour))

      expect(claim).to eq(exact)
    end

    # The 433 checking alerts that name no account are the whole reason for
    # this fallback — without it they duplicate every checking row SimpleFIN
    # reports.
    it "falls back to an unattributed row when nothing else fits" do
      row = described_class.sync(alert(account: ""))

      expect(claim(bank_account: checking)).to eq(row)
    end
  end
end

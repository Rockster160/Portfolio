require "rails_helper"

# Built against a real (redacted) v2 payload: four Chase accounts where the
# card and the mortgage carry negative balances and a placeholder
# "available-balance" of "0.00".
RSpec.describe SimpleFin::Sync do
  def account_data(overrides={})
    {
      "id"                => "ACT-0001",
      "name"              => "PREMIER PLUS CKG (2363)",
      "currency"          => "USD",
      "balance"           => "18320.24",
      "available-balance" => "18320.24",
      "balance-date"      => 1_786_418_154,
      "transactions"      => [],
      "conn_id"           => "MX-MBR-0001",
    }.merge(overrides)
  end

  def transaction_data(overrides={})
    {
      "id"            => "TRN-0001",
      "posted"        => 1_786_104_000,
      "amount"        => "-238.42",
      "description"   => "Lowes SYF PAYMNT 798192445915919 WEB ID: 9069872103",
      "payee"         => "Lowe's Credit Card by Synchrony",
      "memo"          => "",
      "transacted_at" => 1_785_931_200,
      "mcc"           => nil,
    }.merge(overrides)
  end

  def payload(accounts, errlist: [])
    { "errlist" => errlist, "accounts" => accounts }
  end

  describe ".call" do
    it "creates an account from the payload" do
      described_class.call(payload([account_data]))

      account = BankAccount.find_by(simplefin_id: "ACT-0001")
      expect(account.name).to eq("PREMIER PLUS CKG (2363)")
      expect(account.conn_id).to eq("MX-MBR-0001")
      expect(account.currency).to eq("USD")
      expect(account.balance_cents).to eq(1_832_024)
      expect(account.balance_date).to eq(Time.at(1_786_418_154).utc)
      expect(account.last_synced_at).to be_present
    end

    it "converts money via BigDecimal, not float" do
      described_class.call(payload([account_data("balance" => "-337183.97")]))

      expect(BankAccount.last.balance_cents).to eq(-33_718_397)
    end

    it "keeps debt balances negative" do
      described_class.call(payload([account_data("balance" => "-1988.53")]))

      expect(BankAccount.last.balance_cents).to eq(-198_853)
    end

    it "leaves a newly-linked account unclassified rather than guessing" do
      described_class.call(payload([account_data("name" => "MORTGAGE LOAN (7153)")]))

      expect(BankAccount.last).to be_unknown
    end

    it "does not clobber a kind that was set by hand" do
      described_class.call(payload([account_data]))
      BankAccount.last.update!(kind: :checking)

      described_class.call(payload([account_data("balance" => "20000.00")]))

      account = BankAccount.last
      expect(account).to be_checking
      expect(account.balance_cents).to eq(2_000_000)
    end

    it "updates in place on a resync instead of duplicating" do
      described_class.call(payload([account_data]))
      described_class.call(payload([account_data("balance" => "1.00")]))

      expect(BankAccount.count).to eq(1)
      expect(BankAccount.last.balance_cents).to eq(100)
    end

    it "stores balance_date verbatim so a stale upstream stays visibly stale" do
      stale = 1_786_000_000
      described_class.call(payload([account_data("balance-date" => stale)]))

      expect(BankAccount.last.balance_date).to eq(Time.at(stale).utc)
    end

    context "with transactions" do
      it "creates them against their account" do
        described_class.call(
          payload([account_data("transactions" => [transaction_data])]),
        )

        transaction = BankTransaction.find_by(simplefin_id: "TRN-0001")
        expect(transaction.bank_account.simplefin_id).to eq("ACT-0001")
        expect(transaction.amount_cents).to eq(-23_842)
        expect(transaction.payee).to eq("Lowe's Credit Card by Synchrony")
        expect(transaction.posted_at).to eq(Time.at(1_786_104_000).utc)
        expect(transaction.transacted_at).to eq(Time.at(1_785_931_200).utc)
        expect(transaction).not_to be_pending
      end

      it "updates rather than duplicating when a window overlaps" do
        described_class.call(payload([account_data("transactions" => [transaction_data])]))
        described_class.call(
          payload([account_data("transactions" => [transaction_data("amount" => "-999.99")])]),
        )

        expect(BankTransaction.count).to eq(1)
        expect(BankTransaction.last.amount_cents).to eq(-99_999)
      end

      it "records the pending flag when present" do
        described_class.call(
          payload([account_data("transactions" => [transaction_data("pending" => true)])]),
        )

        expect(BankTransaction.last).to be_pending
      end

      it "counts what it wrote" do
        rows = [transaction_data, transaction_data("id" => "TRN-0002")]
        result = described_class.call(payload([account_data("transactions" => rows)]))

        expect(result.transactions).to eq(2)
        expect(result.accounts).to eq(1)
      end
    end

    context "when the payload carries upstream errors" do
      let(:errlist) { [{ "id" => "err_1", "message" => "Chase needs reauthentication" }] }

      it "still stores the accounts that did come back" do
        result = described_class.call(payload([account_data], errlist: errlist))

        expect(BankAccount.count).to eq(1)
        expect(result).to be_errors
        expect(result.errors.first["message"]).to eq("Chase needs reauthentication")
      end

      it "logs them rather than failing silently" do
        expect(Rails.logger).to receive(:warn).with(/upstream error/)

        described_class.call(payload([account_data], errlist: errlist))
      end
    end

    it "tolerates a payload with no accounts" do
      result = described_class.call(payload([]))

      expect(result.accounts).to be_zero
      expect(result).not_to be_errors
    end
  end

  describe ".run!" do
    it "fetches through the client and folds the result" do
      allow(SimpleFin::Client).to receive(:accounts)
        .with(balances_only: true)
        .and_return(payload([account_data]))

      result = described_class.run!(balances_only: true)

      expect(result.accounts).to eq(1)
      expect(BankAccount.count).to eq(1)
    end

    it "asks for pending charges when told to" do
      since = 14.days.ago
      allow(SimpleFin::Client).to receive(:accounts).and_return(payload([account_data]))

      described_class.run!(start_date: since, pending: true)

      expect(SimpleFin::Client).to have_received(:accounts).with(start_date: since, pending: true)
    end
  end

  # The alert arrives first and the bank clears the same purchase up to four
  # days later. Both describe one transaction, and it must end up as one row.
  describe "merging with a Chase alert that got there first" do
    let(:posted) { 1_786_104_000 }
    let(:transacted) { 1_785_931_200 }

    def alert!
      event = ActionEvent.create!(
        user: User.me, name: "Transaction", timestamp: Time.at(transacted).utc,
        notes: "Deck boards",
        data: {
          amount: 238.42, account: "(...2363)", category: "home", merchant: "LOWES"
        }
      )
      SimpleFin::EventTransaction.sync(event)
    end

    before { described_class.call(payload([account_data])) } # lays down the account

    # A merge is not new history: the backfill reads `created` to decide
    # whether there is anything older left to fetch.
    it "folds the bank's figures into the alert's row, keeping its category, without counting it created", :aggregate_failures do
      row = alert!

      result = described_class.call(payload([account_data("transactions" => [transaction_data])]))

      expect(BankTransaction.count).to eq(1)
      row.reload
      expect(row.simplefin_id).to eq("TRN-0001")
      expect(row.category).to eq("home")
      expect(row.payee).to eq("Lowe's Credit Card by Synchrony")
      expect(row.posted_at).to eq(Time.at(posted).utc)
      expect(row.amount_cents).to eq(-23_842)
      expect(result.created).to be_zero
    end

    it "leaves an unrelated charge of a different size alone" do
      alert!

      described_class.call(
        payload([account_data("transactions" => [transaction_data("amount" => "-99.00")])]),
      )

      expect(BankTransaction.count).to eq(2)
    end
  end

  # A restaurant authorizes the bill and posts it with the tip, so the alert
  # and the bank never agree to the cent.
  describe "merging a charge that posted with a tip" do
    let(:transacted) { 1_785_931_200 }

    def alert!(amount, merchant: "SLACKWATER HERRIMAN")
      event = ActionEvent.create!(
        user: User.me, name: "Transaction", timestamp: Time.at(transacted).utc,
        data: { amount: amount, account: "(...2363)", category: "eat out", merchant: merchant }
      )
      SimpleFin::EventTransaction.sync(event)
    end

    def post!(amount, description: "SLACKWATER HERRIMAN")
      row = transaction_data("amount" => amount, "description" => description, "payee" => "")
      described_class.call(payload([account_data("transactions" => [row])]))
    end

    before { described_class.call(payload([account_data])) }

    it "folds the tipped amount into the alert's row and keeps its category", :aggregate_failures do
      row = alert!(46.23)

      post!("-66.23")

      expect(BankTransaction.count).to eq(1)
      expect(row.reload.amount_cents).to eq(-6_623)
      expect(row.category).to eq("eat out")
    end

    it "matches the merchant the alert cut short" do
      alert!(49.09, merchant: "Thai House Cuisine 2")

      post!("-65.00", description: "THAI HOUSE CUISINE 2")

      expect(BankTransaction.count).to eq(1)
    end

    it "keeps both when the merchant differs" do
      alert!(46.23)

      post!("-66.23", description: "GOLD FISH ASIAN BISTRO")

      expect(BankTransaction.count).to eq(2)
    end

    it "keeps both when the charge grew by more than half" do
      alert!(20.00)

      post!("-40.00")

      expect(BankTransaction.count).to eq(2)
    end

    # A tip only ever adds. A smaller posting is a partial refund or a
    # different purchase, and neither is this alert.
    it "keeps both when the charge shrank" do
      alert!(30.00)

      post!("-25.00")

      expect(BankTransaction.count).to eq(2)
    end
  end

  describe "pending charges" do
    let(:since) { 14.days.ago }
    let(:at) { 1.day.ago.to_i }

    def pending_row(overrides={})
      transaction_data({ "id" => "PND-1", "pending" => true, "posted" => 0, "transacted_at" => at }.merge(overrides))
    end

    def sync(rows, errlist: [])
      described_class.new(
        payload([account_data("transactions" => rows)], errlist: errlist), pending_since: since
      ).call
    end

    it "keeps one with no times at all, at the time it was first seen" do
      freeze_time {
        sync([pending_row("transacted_at" => nil)])

        row = BankTransaction.last
        expect(row.posted_at).to be_nil
        expect(row.transacted_at).to eq(Time.current)
      }
    end

    it "becomes the posted charge when the bank gives it a new id" do
      sync([pending_row])
      BankTransaction.last.update!(category: "groceries")

      sync([transaction_data("id" => "TRN-9", "posted" => 1.hour.ago.to_i, "transacted_at" => at)])

      expect(BankTransaction.count).to eq(1)
      row = BankTransaction.last
      expect(row.simplefin_id).to eq("TRN-9")
      expect(row).not_to be_pending
      expect(row.category).to eq("groceries")
    end

    it "never lets one pending charge swallow another of the same amount" do
      sync([pending_row, pending_row("id" => "PND-2")])

      expect(BankTransaction.where(pending: true).count).to eq(2)
    end

    it "drops one the bank stopped listing" do
      sync([pending_row])

      expect { sync([]) }.to(change(BankTransaction, :count).by(-1))
    end

    it "hands one an alert described back to the alert" do
      sync([pending_row])
      event = ActionEvent.create!(user: User.me, name: "Transaction", timestamp: Time.zone.at(at))
      BankTransaction.last.update!(action_event: event)

      sync([])

      row = BankTransaction.last
      expect(row.simplefin_id).to be_nil
      expect(row).not_to be_pending
      expect(row.action_event).to eq(event)
    end

    it "keeps them when an institution failed to refresh" do
      sync([pending_row])

      expect { sync([], errlist: [{ "code" => "gen.auth" }]) }.not_to(change(BankTransaction, :count))
    end

    it "keeps them on a fetch that did not ask for pending charges" do
      sync([pending_row])

      expect {
        described_class.call(payload([account_data("transactions" => [])]))
      }.not_to(change(BankTransaction, :count))
    end
  end

  describe "the bank_balance invocation" do
    let(:fired) { [] }

    before do
      allow(Arcana).to receive(:invoke) { |_user, scope, data={}, **| fired << [scope, data] }
    end

    it "announces each account's balance in dollars on every sync" do
      described_class.call(payload([account_data]))
      described_class.call(payload([account_data]))

      balances = fired.select { |scope, data| scope == :bank_balance && !data[:total] }.map(&:last)
      expect(balances.length).to eq(2)
      expect(balances.first).to include(
        slug:      "premier_plus_ckg_2363",
        balance:   18_320.24,
        available: 18_320.24,
      )
      matched = Arcana::AttunementMatch.call("bank_balance:total::false", :bank_balance, balances.first)
      expect(matched).to be(true)
    end
  end
end

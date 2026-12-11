module SimpleFin
  # Folds a /accounts payload into BankAccount + BankTransaction rows.
  #
  # Idempotent by design — SimpleFIN ids are stable, so re-syncing an
  # overlapping window updates in place rather than duplicating. That matters
  # because a transaction's `posted` timestamp and description can both change
  # after it first appears, while pending clears.
  class Sync
    # `transactions` counts everything the payload carried; `created` counts
    # only the rows that did not already exist. The backfill needs the
    # difference — re-fetching an overlapping window reports plenty of
    # transactions and no new history, and it is `created` that says whether
    # there is anything older left to find.
    Result = Struct.new(:accounts, :transactions, :created, :errors, keyword_init: true) do
      def errors? = errors.present?
    end

    def self.call(payload) = new(payload).call

    # Fetches and folds in one step. Keyword args pass straight through to the
    # client, so a scheduled refresh can ask for balances only. A fetch that
    # asked for pending charges is a complete list of them from its start date
    # on, which is what lets one the bank has dropped be dropped here too.
    def self.run!(**options)
      pending_since = (options[:start_date] if options[:pending])
      new(::SimpleFin::Client.accounts(**options), pending_since:).call
    end

    def initialize(payload, pending_since: nil)
      @payload = payload || {}
      @pending_since = pending_since
      @transaction_count = 0
      @created_count = 0
    end

    def call
      accounts = ::Array.wrap(@payload["accounts"])
      errors = ::Array.wrap(@payload["errlist"])
      accounts.each { |data| upsert_account(data, complete: errors.empty?) }

      # A 200 with a non-empty errlist means some institution did not refresh.
      # Its accounts still come back, carrying their previous balance and an
      # unchanged balance-date — which is why balance_date is stored verbatim
      # rather than stamped with the sync time.
      if errors.present?
        ::Rails.logger.warn("[SimpleFin::Sync] #{errors.size} upstream error(s): #{errors.inspect}")
      end

      # Kept in lockstep with the rows deliberately — a dashboard reading a
      # balance the tables no longer agree with is the failure worth avoiding.
      ::SimpleFin::DashboardCache.refresh!
      announce_total
      # And the spending bars, for the same reason: the rows this sync just
      # wrote are what they are summed from.
      ::SpendingHealth.refresh!

      Result.new(
        accounts:     accounts.size,
        transactions: @transaction_count,
        created:      @created_count,
        errors:       errors,
      )
    end

    private

    def upsert_account(data, complete: true)
      account = ::BankAccount.find_or_initialize_by(simplefin_id: data["id"])
      # `kind` is deliberately absent: it is set by hand and a resync must not
      # clobber it.
      account.assign_attributes(
        conn_id:                 data["conn_id"],
        name:                    data["name"],
        last4:                   ::BankAccount.last4_from(data["name"]),
        currency:                data["currency"].presence || "USD",
        balance_cents:           cents(data["balance"]),
        available_balance_cents: cents(data["available-balance"]),
        balance_date:            timestamp(data["balance-date"]),
        last_synced_at:          ::Time.current,
      )
      account.save!
      # Announced from the sync rather than read on a schedule: the balance is
      # only knowable at the moment it arrives, and the Bridge will re-serve
      # transactions but never a past balance.
      announce_balance(account)

      rows = ::Array.wrap(data["transactions"])
      @payload_ids = rows.pluck("id").compact
      rows.each { |row| upsert_transaction(account, row) }
      drop_vanished_pending(account) if complete
    end

    # A pending charge the bank no longer lists. Either it posted under a new
    # id, and that row has already taken this one over, or the hold was
    # released and the money never moved. Left in place it would sit yellow
    # forever and count in every total.
    #
    # Only from a fetch that asked for pending charges, and only one where
    # every institution answered: an institution that failed to refresh sends
    # its accounts back with no transactions, which is not the bank saying
    # they are gone. A row an alert also described goes back to being that
    # alert's row rather than disappearing with its category and notes.
    def drop_vanished_pending(account)
      return if @pending_since.nil?

      vanished = account.bank_transactions.where(pending: true, occurred_at: @pending_since..)
      vanished.where.not(simplefin_id: @payload_ids).find_each { |row|
        next row.destroy! if row.action_event_id.nil?

        row.update!(simplefin_id: nil, pending: false, posted_at: nil)
      }
    end

    # Every sync, for whatever is listening to record. `slug` is the account's
    # name in a form a reading key can use; `total` tells the dashboard figure
    # apart from a single account's.
    def announce_balance(account)
      return if account.balance_cents.nil?

      balance = {
        total:        false,
        id:           account.id,
        name:         account.display_name,
        slug:         account.display_name.parameterize(separator: "_"),
        last4:        account.last4,
        kind:         account.kind,
        balance:      dollars(account.balance_cents),
        available:    dollars(account.available_balance_cents),
        balance_date: account.balance_date,
      }
      ::Arcana.invoke(::User.me, :bank_balance, balance, auth: :invoke)
    end

    def announce_total
      cents = ::SimpleFin::DashboardCache.projected_cents
      return if cents.nil?

      total = {
        total:   true,
        name:    "Total",
        slug:    :total,
        balance: dollars(cents),
      }
      ::Arcana.invoke(::User.me, :bank_balance, total, auth: :invoke)
    end

    def dollars(cents)
      (cents / 100.0).round(2) unless cents.nil?
    end

    def upsert_transaction(account, row)
      transaction = ::BankTransaction.find_or_initialize_by(simplefin_id: row["id"])
      # A Chase alert may already have landed this purchase, minutes after it
      # was made and up to a day before the bank cleared it. That row is the
      # same transaction, carrying the category it was given at the time, so
      # the bank's version merges INTO it rather than appearing beside it.
      transaction = adopt(account, row) || transaction if transaction.new_record?
      created = transaction.new_record?
      transaction.assign_attributes(
        # Set here rather than left to find_or_initialize_by, because an
        # adopted row was found by other means and still has none.
        simplefin_id:  row["id"],
        bank_account:  account,
        posted_at:     timestamp(row["posted"]),
        # A pending charge can arrive with neither time set. It happened, and
        # recently, so it keeps the time it was first seen rather than having
        # nowhere to sit in the table.
        transacted_at: timestamp(row["transacted_at"]) || first_seen_at(transaction, row),
        amount_cents:  cents(row["amount"]),
        description:   row["description"],
        # The bank's name for the merchant wins, but not a blank one — an
        # adopted row already carries the name the alert gave it.
        payee:         row["payee"].presence || transaction.payee,
        memo:          row["memo"],
        mcc:           row["mcc"],
        pending:       row["pending"].present?,
      )
      transaction.save!
      # Only for a row the bank has just told us about. An Amazon charge that
      # matches something on the delivery board picks up its order number, item
      # id, item name and a category better than "shopping" — the same three
      # things the order-history backfill wrote, by the same rules.
      ::SimpleFin::AmazonEnrichment.apply(transaction) if created
      @transaction_count += 1
      @created_count += 1 if created
    end

    # Matched on the transacted timestamp when the payload carries one, since
    # that is the same instant the alert fired on. `posted` can trail it by
    # days, which would push a genuine pair outside the merge window.
    #
    # A posted charge tries the bank's own pending rows first: some
    # institutions give a charge a new id when it posts, and the pending row it
    # replaces is the same purchase, possibly already categorized. Only a
    # pending row this payload no longer lists, so two charges that are both
    # still pending never swallow each other.
    def adopt(account, row)
      if row["pending"].blank?
        replaced = ::BankTransaction.where(pending: true).where.not(simplefin_id: @payload_ids)
        found = claim(account, row, replaced)
        return found if found.present?
      end

      claim(account, row, ::BankTransaction.event_sourced)
    end

    def claim(account, row, candidates)
      ::SimpleFin::EventTransaction.claim(
        bank_account: account,
        amount_cents: cents(row["amount"]),
        occurred_at:  timestamp(row["transacted_at"]) || timestamp(row["posted"]),
        description:  row["description"],
        candidates:   candidates,
      )
    end

    # Amounts arrive as numeric strings. BigDecimal, never to_f — a float
    # round-trip on "337183.97" is exactly how a mortgage ends up off by a
    # cent.
    def cents(value)
      return nil if value.blank?

      (BigDecimal(value.to_s) * 100).round
    end

    def first_seen_at(transaction, row)
      return nil if timestamp(row["posted"]).present?

      transaction.transacted_at || ::Time.current
    end

    # A pending charge has not posted, and says so with a `posted` of 0.
    def timestamp(unix)
      return nil if unix.nil? || unix.to_i.zero?

      ::Time.at(unix.to_i).utc
    end
  end
end

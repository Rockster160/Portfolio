module SimpleFin
  # Keeps a BankTransaction in step with the Chase-alert ActionEvent that
  # describes the same purchase, creating one when nothing else has.
  #
  # This is what makes bank_transactions the single table worth querying. It
  # used to hold only what SimpleFIN reported, which meant a purchase was
  # invisible there until the bank got round to clearing it — up to a day — and
  # anything on a closed card, or from an alert format that names no account,
  # was invisible forever. Category lived on the event for the same reason, so
  # the historical backfill's rows could never hold one at all.
  #
  # Now the alert lands a row immediately and the bank merges into it later.
  # Which side owns which field is the whole design:
  #
  #   the bank owns the FACTS   amount, payee, description, posted/pending,
  #                             account — it is the institution's own record
  #                             and it corrects itself as a charge settles
  #   the alert owns the JUDGEMENT   category, and the notes typed into the
  #                             categorization prompt
  #
  # So a merged row takes its numbers from SimpleFIN and its meaning from the
  # event, and neither overwrites the other.
  class EventTransaction
    EVENT_NAME = ::SimpleFin::EventMatcher::EVENT_NAME

    # How close two alert-sourced rows have to be before the second is read as
    # a second copy of one alert rather than a second purchase. See
    # `duplicate_alert_row`.
    TWIN_WINDOW = 1.minute

    # How far a charge can grow between the authorization an alert reports and
    # what the bank posts. A restaurant authorizes the bill and posts it with
    # the tip, so the two never agree to the cent; across thirty real pairs the
    # posted figure ran 1.04x to 1.43x the alert.
    TIP_CEILING = BigDecimal("1.5")

    # An alert names the merchant by the bank's own description cut to twenty
    # characters. Shorter than this and a shared prefix stops meaning the same
    # merchant.
    MERCHANT_KEY_MIN = 6

    # What the Jil task reading Venmo's emails puts in `source`, and what a
    # Chase alert calls a transfer out to Venmo.
    VENMO_SOURCE = :venmo
    VENMO_MERCHANT = /\AVENMO\z/i

    class << self
      # The one entry point, called from ActionEventNotifier for every add and
      # change. Idempotent, and a no-op for anything that is not a Transaction
      # event. Returns the transaction, or nil.
      def sync(event)
        return nil if event.blank? || event.name.to_s != EVENT_NAME

        existing = ::BankTransaction.find_by(action_event_id: event.id)
        return update!(existing, event) if existing.present?

        # A wallet's money never reaches a bank feed, so there is nothing there
        # to match, and an account-less search would find a stranger's twin.
        unless account_for(event)&.wallet?
          matched = ::SimpleFin::EventMatcher.link_event(event)
          return update!(matched, event) if matched.present?
        end

        twin = duplicate_alert_row(event)
        return update!(twin, event) if twin.present?

        venmo = venmo_pair(event)
        return venmo if venmo.present?

        create!(event)
      end

      # The row an EARLIER alert already landed for this same purchase.
      #
      # The bank sometimes sends one alert twice, down two delivery paths: two
      # emails with the same subject, amount, account and quoted purchase time
      # become two events, two prompts and two rows,
      # so the projected balance runs low until `balance_date` moves past
      # them. Six pairs have come through since Feb (four Amazon, one Venmo,
      # this one), every one of them alert-sourced and none from the feed.
      #
      # Same reasoning as `claim`, one step earlier: an alert that describes a
      # purchase already in the table ANNOTATES that row rather than adding a
      # second one. What makes it safe is the window - a second genuine charge
      # at the same merchant, on the same card, for the same cent amount,
      # inside a minute is not a thing a person does, while two copies of one
      # alert land seconds apart by construction.
      def duplicate_alert_row(event)
        cents    = amount_cents_for(event)
        occurred = event.timestamp
        merchant = event.data&.dig("merchant").presence
        # A named merchant is what makes two of these the SAME purchase rather
        # than two purchases that agree on a number. One alert format names no
        # merchant at all, and an amount and a minute is not enough to spend a
        # row on - so those go through as they always have.
        return nil if cents.nil? || occurred.blank? || merchant.blank?

        scope = ::BankTransaction.event_sourced.linked.where(
          amount_cents:    cents,
          bank_account_id: account_for(event)&.id,
          payee:           merchant,
          occurred_at:     (occurred - TWIN_WINDOW)..(occurred + TWIN_WINDOW),
        )
        closest(scope.where.not(action_event_id: event.id), occurred)
      end

      # The alert-sourced row that this incoming SimpleFIN transaction is the
      # bank's own record of — the merge that stops one purchase being listed
      # twice, once from the alert and once from the bank.
      #
      # Amounts are compared SIGNED, not on magnitude. A refund is the same
      # magnitude as the charge it reverses and lands within days of it, so
      # matching on magnitude is how a $45 refund gets merged into the $45
      # purchase and both disappear into one row.
      #
      # An exact account match wins outright; a row that names no account is
      # only considered when nothing else fits. Where several fit, the closest
      # in time takes it — refusing would leave the bank's copy to be inserted
      # alongside the alert's, which is a phantom transaction in every total.
      # See EventMatcher.nearest for why proximity is trustworthy here.
      #
      # Failing an exact amount, a tipped one: see `tipped`.
      #
      # `candidates` widens or narrows what may be claimed. Sync passes the
      # bank's own pending rows through here too, since a charge that posts
      # under a new id is the same purchase it reported as pending.
      def claim(
        bank_account:,
        amount_cents:,
        occurred_at:,
        description: nil,
        candidates: ::BankTransaction.event_sourced)
        return nil if amount_cents.nil? || occurred_at.blank?

        scope = candidates.where(
          amount_cents: amount_cents,
          occurred_at:  merge_window(occurred_at),
        )

        exact = closest(scope.where(bank_account_id: bank_account&.id), occurred_at)
        exact ||= closest(scope.where(bank_account_id: nil), occurred_at)
        exact || tipped(bank_account, amount_cents, occurred_at, description, candidates)
      end

      # The alert row for a charge that posted larger than it was authorized.
      # Without this, every restaurant visit is two rows: the alert's pre-tip
      # amount, categorized, and the bank's tipped amount beside it,
      # uncategorized — the meal counted twice.
      #
      # Narrower than an exact match on every other axis, because the amount no
      # longer identifies anything by itself: the account must be named and
      # the same, it must be spending, the alert must be smaller by no more
      # than TIP_CEILING, and the alert's merchant must be the start of the
      # bank's description.
      def tipped(bank_account, amount_cents, occurred_at, description, candidates)
        key = merchant_key(description)
        return nil if bank_account.nil? || !amount_cents.negative?
        return nil if key.length < MERCHANT_KEY_MIN

        smallest = (BigDecimal(amount_cents) / TIP_CEILING).floor
        scope = candidates.where(
          bank_account_id: bank_account.id,
          amount_cents:    (amount_cents + 1)..smallest,
          occurred_at:     merge_window(occurred_at),
        )
        same_merchant = scope.select { |row|
          alert_key = merchant_key(row.payee)
          alert_key.length >= MERCHANT_KEY_MIN && key.start_with?(alert_key)
        }
        closest(same_merchant, occurred_at)
      end

      # "TORO RAMEN &amp; SUSHI" and "Toro Ramen & Sushi" are one merchant.
      def merchant_key(text)
        ::CGI.unescapeHTML(text.to_s).downcase.gsub(/[^a-z0-9]/, "")
      end

      # An event that goes away takes its row with it — but only if the row is
      # nothing BUT the event. Once SimpleFIN has reported the same purchase
      # the row is the bank's record and outlives the annotation, which is what
      # the FK's ON DELETE SET NULL already says.
      def forget(event)
        return nil if event.blank? || event.name.to_s != EVENT_NAME

        ::BankTransaction.event_sourced.where(action_event_id: event.id).destroy_all
      end

      # Events store the amount unsigned-by-convention and INVERTED relative to
      # the bank: an alert reads "you spent 14.65" as +14.65, while the account
      # it left records -14.65. Verified against all 306 currently-linked pairs
      # — 305 agree on the flip, and the one that does not is a refund the
      # alert recorded as a purchase.
      def amount_cents_for(event)
        raw = event.data&.dig("amount")
        return nil if raw.blank?

        -(BigDecimal(raw.to_s) * 100).round
      rescue ::ArgumentError
        nil
      end

      # Stored as written rather than cast to the vocabulary. Everything in the
      # data today is one of the 22, and if something ever writes one that is
      # not, keeping it is what lets `unknown_in_use` show it — casting would
      # quietly erase the evidence.
      def category_for(event)
        event.data&.dig("category").presence&.to_s&.downcase
      end

      # Nil rather than a guess. 433 events come from an alert format that
      # names no account, and two more name cards that were closed before
      # SimpleFIN was connected — for those the honest answer is that the row
      # does not know, not that it is probably checking.
      #
      # An account string with no digits in it is matched on the account's
      # name instead: a wallet has no card number, so "Venmo" is how a Venmo
      # email names the one it moved money in.
      def account_for(event)
        named = event.data&.dig("account").to_s.strip
        last4 = ::BankAccount.last4_from(named)
        return ::BankAccount.find_by(last4: last4) if last4.present?
        return nil if named.blank?

        ::BankAccount.where(
          "LOWER(name) = :name OR LOWER(friendly_name) = :name", name: named.downcase
        ).order(:id).first
      end

      # A Venmo payment funded from the bank is reported twice before the bank
      # posts it: once by Venmo's own email, the moment it is sent, and once by
      # the Chase alert for the transfer, hours later and saying only "VENMO".
      # They are one row. Venmo's email names the person and carries the note,
      # so it is the one that describes it, whichever arrives first.
      #
      # Returns the row the event now belongs to, or nil when it has no partner.
      def venmo_pair(event)
        if venmo_email?(event)
          row = venmo_partner(event, from_venmo: false)
          return nil if row.nil?

          attrs = event_facts(event).merge(action_event: event, category: category_for(event))
          row.update!(attrs.compact)
          row
        elsif event.data&.dig("merchant").to_s.match?(VENMO_MERCHANT)
          # The Venmo row already holds everything this alert says, and better.
          venmo_partner(event, from_venmo: true)
        end
      end

      def venmo_email?(event)
        event.data&.dig("source").to_s == VENMO_SOURCE.to_s
      end

      # The other half of a bank-funded Venmo payment: same account, same
      # amount, inside the window the bank itself has to post it in, and
      # reported by the other feed.
      def venmo_partner(event, from_venmo:)
        cents = amount_cents_for(event)
        account = account_for(event)
        return nil if cents.nil? || event.timestamp.blank? || account.nil? || account.wallet?

        scope = ::BankTransaction.event_sourced.where(
          bank_account_id: account.id,
          amount_cents:    cents,
          occurred_at:     merge_window(event.timestamp),
        ).where.not(action_event_id: event.id)
        rows = scope.includes(:action_event).select { |row|
          venmo_row = row.action_event.present? && venmo_email?(row.action_event)
          next venmo_row if from_venmo

          !venmo_row && row.payee.to_s.match?(VENMO_MERCHANT)
        }
        closest(rows, event.timestamp)
      end

      private

      def merge_window(occurred_at)
        window = ::SimpleFin::EventMatcher::WINDOW
        (occurred_at - window)..(occurred_at + window)
      end

      # `id` breaks an exact tie so the choice cannot vary between runs.
      def closest(scope, occurred_at)
        scope.to_a.min_by { |row| [(row.occurred_at - occurred_at).abs, row.id] }
      end

      def create!(event)
        cents = amount_cents_for(event)
        return nil if cents.nil? || event.timestamp.blank?

        build!(event, cents).tap { |row| ::SimpleFin::AmazonEnrichment.apply(row) }
      end

      def build!(event, cents)
        ::BankTransaction.create!(
          action_event:  event,
          bank_account:  account_for(event),
          amount_cents:  cents,
          # The alert fires when the purchase is made, so this is the
          # transacted side. `posted_at` stays nil until the bank says when it
          # cleared — a date invented here would be wrong by up to four days.
          transacted_at: event.timestamp,
          payee:         event.data&.dig("merchant").presence,
          category:      category_for(event),
        )
      end

      # Only what the event owns. A merged row's amount and payee belong to the
      # bank, and re-deriving them here would undo the corrections SimpleFIN
      # makes as a charge settles.
      #
      # `compact` so an event that has stopped saying something does not erase
      # what is already stored: clearing the category field on an alert is not
      # a request to uncategorize the transaction it produced.
      def update!(transaction, event)
        return nil if transaction.blank?

        attrs = { category: category_for(event) }
        attrs.merge!(event_facts(event)) if transaction.simplefin_id.blank?
        transaction.update!(attrs.compact)
        transaction
      end

      def event_facts(event)
        {
          amount_cents:  amount_cents_for(event),
          transacted_at: event.timestamp,
          payee:         event.data&.dig("merchant").presence,
          bank_account:  account_for(event),
        }
      end
    end
  end
end

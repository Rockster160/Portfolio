# Feeds the dashboard's Spending cell: how much of the month's money is left,
# on three nested clocks — the month, the week (Monday to Sunday), and today.
#
# It publishes DAILY BUCKETS rather than the three totals it is asked for,
# because the totals are the one thing that can go stale with nothing having
# happened. A total is wrong the moment the perceived day rolls over at 3am,
# and nothing writes to bank_transactions to say so — there is no record change
# to hang a refresh off. Buckets are dated, so the cell sums them against its
# own clock and a page left open overnight lands on the right day by itself.
#
# It also means a stale cache is still a CORRECT cache: a day nobody spent on
# has no bucket, and a missing bucket reads as zero, which is what it was.
#
# Same publish route as SimpleFin::DashboardCache — write the key, invoke the
# Spell that owns the cell — so what the dashboard displays stays editable
# without a deploy.
module SpendingHealth
  CRYSTAL_KEY = :spending
  # What a month's spending is measured against. Not derived from anything: it
  # is the number the household picked. The day and week budgets come off it —
  # a day is the month split evenly, a week is seven of those — so a 31-day
  # month gets a slightly smaller daily allowance than a 30-day one, which is
  # the point of dividing rather than fixing a number.
  MONTHLY_CENTS = 400_000
  # The top bar: everything there is, against what it is meant to hold, over
  # the stretch it has to last. From the layoff to the end of the year. `from`
  # and `through` are both whole perceived days, so the range runs from 3am on
  # the first to 3am after the last.
  BALANCE_GOAL = {
    cents:   4_000_000,
    from:    "2026-09-11",
    through: "2026-12-31",
  }.freeze
  # How far back the buckets reach beyond the start of the month. The week can
  # begin on a Monday in the previous one.
  LOOKBACK_DAYS = 7
  # Bills, not spending. The month/week/day bars are what is being chosen, and
  # nobody chooses the power bill or the mortgage — they land whatever the week
  # was like. `card payment` is money moving between accounts that the transfer
  # pairing missed.
  BILL_CATEGORIES = [:utilities, :mortgage, :"card payment", :insurance, :taxes].freeze
  # Loan payments carry no category of their own (the Nissan lease reads as
  # nothing, and "NISSAN" alone would call it car), so they are caught by what
  # the bank calls them.
  LOAN_PATTERN = /\b(loan|lease|mortgage)\b/i
  # What the OpenAI account's auto-recharge brings its prepaid credit back up
  # to. Every model call the app makes, wherever it was made, spends from it.
  GPT_TOP_UP_MICROS = 20_000_000

  class << self
    def refresh!(user: ::User.me)
      data = payload(user)
      previous = user.crystals.get(CRYSTAL_KEY)
      user.crystals.dig_set(CRYSTAL_KEY, data)

      publish!(user) if previous.as_json != data.as_json

      data
    end

    # Cents spent per perceived day, plus the budget those days are measured
    # against. Dates are ISO strings because that is what survives the trip
    # through JSON and back out to the cell.
    #
    # The balance is the home cell's figure — cumulative and projected, see
    # SimpleFin::DashboardCache — and nil when an account has none yet, which
    # the cell draws as nothing rather than as a smaller total.
    #
    # The day's caffeine rides along: it is the bottom bar of the same cell,
    # and one cell wants one payload and one broadcast rather than a second
    # channel that can arrive out of step with this one.
    def payload(user)
      {
        budget_cents:  MONTHLY_CENTS,
        balance_cents: ::SimpleFin::DashboardCache.projected_cents,
        balance_goal:  BALANCE_GOAL,
      }.merge(
        buckets(user),
        ::CaffeineIntake.payload(user),
        gpt: gpt_credit,
      )
    end

    # What the OpenAI account holds, against what its auto-recharge fills it
    # back up to. OpenAI has no API for the balance, so it is worked out: full
    # at the last top-off, less every call since. Evals and localhost count:
    # they arrive here from the laptop and spend the same credit. An Oracle
    # call made on someone else's key is their bill, not this one.
    #
    # Empty until a top-off has been seen — without one there is nothing to
    # count down from.
    def gpt_credit
      topped_up_at = gpt_topped_up_at
      return {} if topped_up_at.nil?

      scope = ::FamiliarUsage.billed.since(topped_up_at).where("model LIKE ?", "#{Familiar::Oracle::Pricing::OPENAI_PREFIX}%")
      scope = scope.where.not(kind: :arcana).or(scope.where(kind: :arcana, user: ::User.me))

      {
        balance_micros: GPT_TOP_UP_MICROS - scope.spend_micros,
        top_up_micros:  GPT_TOP_UP_MICROS,
      }
    end

    # A top-off is a card charge from OpenAI that isn't the ChatGPT
    # subscription. Timed by `created_at`: the row is written the moment the
    # bank's alert lands, and the times the bank sends later carry no zone.
    def gpt_topped_up_at
      scope = ::BankTransaction.countable.spending.where("payee ILIKE ?", "openai")
      scope = scope.where("COALESCE(description, '') NOT ILIKE ?", "%chatgpt%")
      scope.maximum(:created_at)
    end

    # Grouped in Ruby rather than SQL: a perceived day is local-3am to
    # local-3am, so grouping in Postgres means an AT TIME ZONE dance around a
    # column that carries no zone, and it is ~150 rows a month.
    #
    # Bills and loan payments are left out: they are not what the budget is a
    # budget of. Everything else counts on the day it landed, whatever its size
    # — the mortgage and the lease were what a size cutoff was really keeping
    # off the bars, and those are filtered by what they ARE now.
    def buckets(user)
      zone = ::Familiar::Day.zone(user)
      today = ::Familiar::Day.today(user)
      from = ::Familiar::Day.range(user, date: today.beginning_of_month - LOOKBACK_DAYS).first
      to = ::Familiar::Day.range(user, date: today).last

      scope = ::BankTransaction.countable.spending.where(occurred_at: from...to)
      scope = scope.where.not(category: BILL_CATEGORIES).or(scope.where(category: nil))
      rows = scope.pluck(:occurred_at, :amount_cents, :payee, :description)
      rows = rows.reject { |*, payee, description| LOAN_PATTERN.match?("#{payee} #{description}") }
      days = rows.each_with_object({}) { |(at, cents), acc|
        key = ::Familiar::Day.perceived_date(at.in_time_zone(zone)).to_s
        acc[key] = acc.fetch(key, 0) + cents.abs
      }

      { days: days }
    end

    # Writing the crystal key moves nothing on screen by itself — the spell
    # listening on `monitor:spending` is what reads it and broadcasts, so
    # without this the cell only picks up a new figure the next time the
    # dashboard asks for the channel.
    #
    # `auth:` is passed explicitly so the data hash is not the trailing
    # argument; a bare trailing hash there is read as keyword arguments.
    def publish!(user)
      ::Arcana.invoke(user, :monitor, { channel: :spending, refresh: true }, auth: :invoke)
    rescue ::StandardError => e
      # The buckets are already stored and correct. A spell that fails while
      # re-rendering the cell must not take a sync — or the alert that produced
      # it — down with it.
      ::Rails.logger.warn("[SpendingHealth] spending refresh failed: #{e.message}")
    end
  end
end

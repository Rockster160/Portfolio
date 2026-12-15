require "rails_helper"

RSpec.describe ChartBuilder do
  let(:user) { create(:user) }
  let(:tz)   { ActiveSupport::TimeZone["America/Denver"] }

  def event(name, at:, notes: nil, data: {})
    user.action_events.create!(name: name, timestamp: at, notes: notes, data: data)
  end

  def chart(query:, **config)
    CustomChart.create!(user: user, name: "Test", query: query, config: config)
  end

  describe "notes sum, month buckets (Pullups)" do
    it "sums notes-as-int into month buckets across a dense range" do
      event("Pullups", at: tz.local(2026, 1, 10, 12), notes: "5")
      event("Pullups", at: tz.local(2026, 1, 20, 12), notes: "10")
      event("Pullups", at: tz.local(2026, 2, 5, 12), notes: "5")
      event("Other",   at: tz.local(2026, 1, 15, 12), notes: "99") # filtered out

      result = described_class.new(
        chart(query: "name::Pullups", value_source: :notes, metric: :sum, bucket: :month, chart_type: :bar),
        start_at: "2026-01-01", end_at: "2026-02-28",
      ).call

      expect(result[:labels]).to eq(["Jan 2026", "Feb 2026"])
      expect(result[:datasets].length).to eq(1)
      expect(result[:datasets].first[:data]).to eq([15, 5])
      expect(result[:stats][:total]).to eq(20)
      expect(result[:stats][:count]).to eq(3)
    end
  end

  # A check-in reports only the sliders that were touched, so an event
  # without a key didn't answer it - it isn't a zero.
  describe "data_keys over events that leave keys out" do
    it "averages each key over the events that carry it" do
      event("Check-in", at: tz.local(2026, 1, 10, 9), data: { "Feeling" => "8", "Sound" => "2" })
      event("Check-in", at: tz.local(2026, 1, 10, 10), data: { "Feeling" => "6" })

      result = described_class.new(
        chart(query: "name::Check-in", series_by: :data_keys, metric: :avg, bucket: :day),
        start_at: "2026-01-10", end_at: "2026-01-10",
      ).call

      sets = result[:datasets].to_h { |set| [set[:label], set[:data]] }
      expect(sets).to eq("Feeling" => [7], "Sound" => [2])
    end
  end

  describe "markers in their own colors" do
    it "colors each marker by its event name" do
      event("Period",   at: tz.local(2026, 1, 10, 9))
      event("Meltdown", at: tz.local(2026, 1, 11, 9))

      result = described_class.new(
        chart(
          query:        "name::Check-in",
          marker_query: "name::Period OR name::Meltdown",
          colors:       "Period = #e5484d",
          bucket:       :day,
        ),
        start_at: "2026-01-01", end_at: "2026-01-31",
      ).call

      marks = result[:markers].to_h { |mark| [mark[:name], mark[:color]] }
      expect(marks).to eq("Period" => "#e5484d", "Meltdown" => nil)
    end
  end

  describe "data_keys series, point mode (Feelings)" do
    it "emits one dataset per data key with a point per event" do
      event("Feeling", at: tz.local(2026, 1, 10, 12), data: { "Happy" => "80", "Calm" => "40" })
      event("Feeling", at: tz.local(2026, 1, 12, 12), data: { "Happy" => "60", "Calm" => "50" })

      result = described_class.new(
        chart(query: "name::Feeling", series_by: :data_keys, metric: :avg, bucket: :none, chart_type: :line),
        start_at: "2026-01-01", end_at: "2026-01-31",
      ).call

      expect(result[:time_axis]).to be(true)
      labels = result[:datasets].pluck(:label)
      expect(labels).to contain_exactly("Happy", "Calm")

      happy = result[:datasets].find { |ds| ds[:label] == "Happy" }
      expect(happy[:data].pluck(:y)).to eq([80.0, 60.0])
    end
  end

  describe "sign split, month buckets (Transactions)" do
    it "splits positive vs negative amounts into two datasets" do
      event("Transaction", at: tz.local(2026, 1, 5, 12),  data: { "amount" => 100.0 })
      event("Transaction", at: tz.local(2026, 1, 8, 12),  data: { "amount" => 50.0 })
      event("Transaction", at: tz.local(2026, 1, 20, 12), data: { "amount" => -30.0 })

      result = described_class.new(
        chart(
          query: "name::Transaction", value_source: :data, data_key: "amount",
          series_by: :sign, metric: :sum, bucket: :month, chart_type: :bar, unit: "$"
        ),
        start_at: "2026-01-01", end_at: "2026-01-31",
      ).call

      positive = result[:datasets].find { |ds| ds[:label] == "Positive" }
      negative = result[:datasets].find { |ds| ds[:label] == "Negative" }
      expect(positive[:data]).to eq([150.0])
      # Magnitude, not the signed sum — so it compares against the positive arm.
      expect(negative[:data]).to eq([30.0])
      expect(positive[:color]).to eq(described_class::POSITIVE_COLOR)
    end
  end

  describe "break_outliers" do
    it "breaks the axis unless the chart turns it off" do
      on = described_class.new(chart(query: "name::Pullups")).call
      off = described_class.new(chart(query: "name::Pullups", break_outliers: false)).call

      expect(on[:break_outliers]).to be(true)
      expect(off[:break_outliers]).to be(false)
    end
  end

  describe "invert_sign" do
    def transactions
      event("Transaction", at: tz.local(2026, 1, 5, 12),  data: { "amount" => 100.0 })
      event("Transaction", at: tz.local(2026, 1, 8, 12),  data: { "amount" => 50.0 })
      event("Transaction", at: tz.local(2026, 1, 20, 12), data: { "amount" => -30.0 })
    end

    def build(invert)
      described_class.new(
        chart(
          query: "name::Transaction", value_source: :data, data_key: "amount",
          series_by: :sign, metric: :sum, bucket: :month, chart_type: :bar, unit: "$",
          invert_sign: invert
        ),
        start_at: "2026-01-01", end_at: "2026-01-31",
      ).call
    end

    it "moves source-negative values into the Positive arm" do
      transactions
      result = build(true)

      positive = result[:datasets].find { |ds| ds[:label] == "Positive" }
      negative = result[:datasets].find { |ds| ds[:label] == "Negative" }
      expect(positive[:data]).to eq([30.0])
      expect(negative[:data]).to eq([150.0])
    end

    it "swaps the arm colors so the source's charges stay warm" do
      transactions
      result = build(true)

      positive = result[:datasets].find { |ds| ds[:label] == "Positive" }
      negative = result[:datasets].find { |ds| ds[:label] == "Negative" }
      expect(positive[:color]).to eq(described_class::NEGATIVE_COLOR)
      expect(negative[:color]).to eq(described_class::POSITIVE_COLOR)
    end

    it "flips the total and average headline" do
      transactions

      expect(build(false)[:stats]).to include(total: 120.0, average: 40.0)
      expect(build(true)[:stats]).to include(total: -120.0, average: -40.0)
    end

    it "leaves the chart untouched when off" do
      transactions

      expect(build(false)[:datasets].find { |ds| ds[:label] == "Positive" }[:data]).to eq([150.0])
      expect(build(false)[:datasets].find { |ds| ds[:label] == "Positive" }[:color]).to(
        eq(described_class::POSITIVE_COLOR),
      )
    end

    it "does not render zero as -0" do
      event("Transaction", at: tz.local(2026, 1, 5, 12), data: { "amount" => 0.0 })

      stats = described_class.new(
        chart(
          query: "name::Transaction", value_source: :data, data_key: "amount",
          metric: :sum, bucket: :month, chart_type: :bar, invert_sign: true
        ),
        start_at: "2026-01-01", end_at: "2026-01-31",
      ).call[:stats]

      expect(stats[:total].to_s).to eq("0.0")
    end

    it "flips a plain single-series chart too" do
      transactions

      result = described_class.new(
        chart(
          query: "name::Transaction", value_source: :data, data_key: "amount",
          metric: :sum, bucket: :month, chart_type: :bar, invert_sign: true
        ),
        start_at: "2026-01-01", end_at: "2026-01-31",
      ).call

      expect(result[:datasets].first[:data]).to eq([-120.0])
    end
  end

  describe "gap metric, point mode (nail cadence)" do
    it "plots days between consecutive matching events" do
      event("Shower", at: tz.local(2026, 1, 1, 12),  data: { "actions" => ["Cut Finger Nails"] })
      event("Shower", at: tz.local(2026, 1, 15, 12), data: { "actions" => ["Cut Finger Nails"] })
      event("Shower", at: tz.local(2026, 1, 29, 12), data: { "actions" => ["Washed Body"] }) # no match

      result = described_class.new(
        chart(query: 'name::Shower action:"Cut Finger Nails"', metric: :gap, bucket: :none, chart_type: :line),
        start_at: "2026-01-01", end_at: "2026-02-28",
      ).call

      ys = result[:datasets].first[:data].pluck(:y)
      expect(ys).to eq([14.0])
    end
  end

  describe "notes series (one series per distinct note)" do
    it "splits matching events into a series per notes value" do
      event("Z", at: tz.local(2026, 1, 5, 12), notes: "cardio")
      event("Z", at: tz.local(2026, 1, 9, 12), notes: "cardio")
      event("Z", at: tz.local(2026, 1, 20, 12), notes: "strength")

      result = described_class.new(
        chart(query: "name::Z", series_by: :notes, metric: :count, bucket: :month, chart_type: :line),
        start_at: "2026-01-01", end_at: "2026-01-31",
      ).call

      labels = result[:datasets].pluck(:label)
      expect(labels).to contain_exactly("cardio", "strength")
      expect(result[:datasets].find { |d| d[:label] == "cardio" }[:data]).to eq([2])
      expect(result[:datasets].find { |d| d[:label] == "strength" }[:data]).to eq([1])
    end
  end

  describe "multiple queries as separate series" do
    it "builds one dataset per query line" do
      event("X", at: tz.local(2026, 1, 10, 12))
      event("X", at: tz.local(2026, 1, 20, 12))
      event("Z", at: tz.local(2026, 1, 15, 12))

      result = described_class.new(
        chart(query: "", metric: :count, bucket: :month, chart_type: :line, queries: "X = name::X\nZ = name::Z"),
        start_at: "2026-01-01", end_at: "2026-01-31",
      ).call

      labels = result[:datasets].pluck(:label)
      expect(labels).to eq(["X", "Z"])
      expect(result[:datasets].find { |d| d[:label] == "X" }[:data]).to eq([2])
      expect(result[:datasets].find { |d| d[:label] == "Z" }[:data]).to eq([1])
    end
  end

  describe "negated and synthetic-daily series (calorie balance)" do
    it "negates a burn series and adds a flat @daily baseline per bucket" do
      event("Food", at: tz.local(2026, 1, 6, 12), data: { "Calories" => 700 })
      event("Workout", at: tz.local(2026, 1, 7, 12), data: { "Calories" => 250 })

      series = ["In = name::Food", "- Burn = name::Workout", "- Base = @daily 1800"].join("\n")
      result = described_class.new(
        chart(
          query: "", value_source: :data, data_key: "Calories", metric: :sum,
          bucket: :week, chart_type: :stacked_bar, queries: series
        ),
        start_at: "2026-01-05", end_at: "2026-01-11",
      ).call

      intake = result[:datasets].find { |d| d[:label] == "In" }
      burn = result[:datasets].find { |d| d[:label] == "Burn" }
      base = result[:datasets].find { |d| d[:label] == "Base" }

      expect(intake[:data].compact.sum).to eq(700)
      expect(burn[:data].compact.sum).to eq(-250)
      expect(base[:data].compact.sum).to eq(-12_600)

      # Intake sits in its own stack; burn + baseline share the other → side-by-side bars.
      expect(intake[:stack]).to eq("pos")
      expect(burn[:stack]).to eq("neg")
      expect(base[:stack]).to eq("neg")
    end
  end

  describe "marker query" do
    it "returns marker events with name/notes/date and bucket epochs for overlay lines" do
      event("X", at: tz.local(2026, 1, 10, 12))
      event("K", at: tz.local(2026, 1, 18, 9), notes: "milestone")

      result = described_class.new(
        chart(query: "name::X", metric: :count, bucket: :month, chart_type: :bar, marker_query: "name::K"),
        start_at: "2026-01-01", end_at: "2026-01-31",
      ).call

      expect(result[:markers].length).to eq(1)
      marker = result[:markers].first
      expect(marker[:ts]).to eq(tz.local(2026, 1, 18, 9).to_i * 1000)
      expect(marker[:name]).to eq("K")
      expect(marker[:notes]).to eq("milestone")
      expect(marker[:date]).to be_present
      expect(result[:buckets_ms]).to eq([tz.local(2026, 1, 1).beginning_of_month.to_i * 1000])
    end
  end

  describe "custom colors" do
    it "overrides a series color by its label" do
      event("X", at: tz.local(2026, 1, 10, 12))
      event("Z", at: tz.local(2026, 1, 12, 12))

      result = described_class.new(
        chart(
          query: "", metric: :count, bucket: :month, chart_type: :line,
          queries: "X = name::X\nZ = name::Z", colors: "Z = #abcdef"
        ),
        start_at: "2026-01-01", end_at: "2026-01-31",
      ).call

      expect(result[:datasets].find { |d| d[:label] == "Z" }[:color]).to eq("#abcdef")
      # Unspecified series fall back to the palette.
      expect(result[:datasets].find { |d| d[:label] == "X" }[:color]).to eq(described_class::PALETTE.first)
    end
  end

  describe "[group] stack tags (side-by-side, both positive)" do
    it "puts grouped series in shared stacks with positive values" do
      event("Food", at: tz.local(2026, 1, 6, 12), data: { "Calories" => 700 })
      event("Workout", at: tz.local(2026, 1, 7, 12), data: { "Calories" => 250 })

      series = [
        "[in] Intake = name::Food",
        "[burn] Workout = name::Workout",
        "[burn] RMR = @daily 1800",
      ].join("\n")
      result = described_class.new(
        chart(
          query: "", value_source: :data, data_key: "Calories", metric: :sum,
          bucket: :week, chart_type: :stacked_bar, queries: series
        ),
        start_at: "2026-01-05", end_at: "2026-01-11",
      ).call

      intake = result[:datasets].find { |d| d[:label] == "Intake" }
      workout = result[:datasets].find { |d| d[:label] == "Workout" }
      rmr = result[:datasets].find { |d| d[:label] == "RMR" }

      expect(intake[:stack]).to eq("in")
      expect(workout[:stack]).to eq("burn")
      expect(rmr[:stack]).to eq("burn")
      # No "-" negation, so burn is positive (up), side by side with intake.
      expect(workout[:data].compact.sum).to eq(250)
      expect(rmr[:data].compact.sum).to eq(12_600)
    end
  end

  describe "range presets" do
    it "resolves 1wk and 1mo windows" do
      travel_to(Time.zone.local(2026, 3, 15, 12)) do
        week = described_class.new(chart(query: "name::X", bucket: :day), range: "1wk").call
        month = described_class.new(chart(query: "name::X", bucket: :day), range: "1mo").call

        week_days = (week[:window][:end] - week[:window][:start]) / 86_400_000.0
        month_days = (month[:window][:end] - month[:window][:start]) / 86_400_000.0

        expect(week_days).to be_within(1).of(7)
        expect(month_days).to be_within(2).of(30)
      end
    end

    it "resolves 1day as the last 24 hours, not two calendar days" do
      travel_to(tz.local(2026, 3, 15, 2)) do
        day = described_class.new(chart(query: "name::X", bucket: :none), range: "1day").call

        expect(day[:window]).to eq(
          start: tz.local(2026, 3, 14, 2).to_i * 1000,
          end:   tz.local(2026, 3, 15, 2).to_i * 1000,
        )
      end
    end

    it "takes an exact window in epoch ms, for stepping a rolling day back" do
      from = tz.local(2026, 3, 13, 2).to_i * 1000
      to = tz.local(2026, 3, 14, 2).to_i * 1000
      result = described_class.new(chart(query: "name::X"), from_ms: from.to_s, to_ms: to.to_s).call

      expect(result[:window]).to eq(start: from, end: to)
    end
  end

  describe "hour buckets" do
    it "counts into each hour of a short range" do
      event("X", at: tz.local(2026, 3, 14, 9, 10))
      event("X", at: tz.local(2026, 3, 14, 9, 40))
      event("X", at: tz.local(2026, 3, 14, 11, 5))

      result = described_class.new(
        chart(query: "name::X", bucket: :hour, metric: :count),
        from_ms: (tz.local(2026, 3, 14, 9).to_i * 1000).to_s,
        to_ms:   (tz.local(2026, 3, 14, 11, 59).to_i * 1000).to_s,
      ).call

      expect(result[:bucket]).to eq(:hour)
      expect(result[:labels]).to eq(%w[9am 10am 11am])
      expect(result[:datasets].first[:data]).to eq([2, 0, 1])
    end

    it "falls back to days over a range with too many hours to draw" do
      event("X", at: tz.local(2026, 3, 14, 9))
      result = described_class.new(chart(query: "name::X", bucket: :hour), range: "3mo").call

      expect(result[:bucket]).to eq(:day)
    end
  end

  describe "guarding" do
    it "degrades gracefully on odd query syntax instead of raising" do
      builder = described_class.new(chart(query: "name:::::((", bucket: :month))
      result = nil
      expect { result = builder.call }.not_to raise_error
      expect(result[:datasets]).to be_an(Array)
    end

    it "rescues a StatementInvalid into an error payload" do
      builder = described_class.new(chart(query: "name::Pullups", bucket: :month))
      allow(builder).to receive(:series_defs).and_raise(ActiveRecord::StatementInvalid)
      result = builder.call
      expect(result[:datasets]).to eq([])
      expect(result[:error]).to be_present
    end
  end

  describe "series_by :data_value" do
    def spend
      event(
        "Transaction", at: tz.local(2026, 1, 5, 12),
        data: { "amount" => 100.0, "category" => "groceries" }
      )
      event(
        "Transaction", at: tz.local(2026, 1, 8, 12),
        data: { "amount" => 40.0, "category" => "eat out" }
      )
      event(
        "Transaction", at: tz.local(2026, 1, 20, 12),
        data: { "amount" => 300.0, "category" => "groceries" }
      )
    end

    def build(**overrides)
      described_class.new(
        chart(
          query: "name::Transaction", value_source: :data, data_key: "amount",
          series_by: :data_value, metric: :sum, bucket: :month, **overrides
        ),
        start_at: "2026-01-01", end_at: "2026-01-31",
      ).call
    end

    it "splits into one series per distinct value of the series key" do
      spend
      labels = build(series_key: "category")[:datasets].pluck(:label)

      expect(labels).to eq(["Groceries", "Eat Out"])
    end

    # The stored value is a storage identifier — "eat out", "pay check". A
    # legend is not where those belong.
    it "titleizes the label without touching the stored value" do
      spend
      labels = build(series_key: "category")[:datasets].pluck(:label)

      expect(labels).to all(match(/\A[A-Z]/))
      expect(ActionEvent.pluck(Arel.sql("data->>'category'"))).to include("eat out")
    end

    # The color map is keyed by the stored value, so titleizing the label would
    # silently cost every category its color if the lookup were exact.
    it "still finds a color keyed by the stored value" do
      spend
      datasets = build(series_key: "category", colors: "eat out = #ff0000")[:datasets]

      expect(datasets.find { |d| d[:label] == "Eat Out" }[:color]).to eq("#ff0000")
    end

    it "sums only that series' events into each bucket" do
      spend
      datasets = build(series_key: "category")[:datasets]

      expect(datasets.find { |d| d[:label] == "Groceries" }[:data]).to eq([400.0])
      expect(datasets.find { |d| d[:label] == "Eat Out" }[:data]).to eq([40.0])
    end

    it "orders biggest first" do
      spend
      datasets = build(series_key: "category")[:datasets]

      expect(datasets.first[:label]).to eq("Groceries")
    end

    it "keeps a series' color when the ordering changes" do
      spend
      before = build(series_key: "category")[:datasets]
      groceries_color = before.find { |d| d[:label] == "Groceries" }[:color]

      # Push "eat out" past "groceries" so the two swap places in the dataset list.
      event(
        "Transaction", at: tz.local(2026, 1, 25, 12),
        data: { "amount" => 5_000.0, "category" => "eat out" }
      )
      after = build(series_key: "category")[:datasets]

      expect(after.first[:label]).to eq("Eat Out")
      expect(after.find { |d| d[:label] == "Groceries" }[:color]).to eq(groceries_color)
    end

    it "gives a brand new category a color without any configuration" do
      spend
      event(
        "Transaction", at: tz.local(2026, 1, 26, 12),
        data: { "amount" => 60.0, "category" => "childcare" }
      )
      datasets = build(series_key: "category", colors: "groceries = #ff0000")[:datasets]
      childcare = datasets.find { |d| d[:label] == "Childcare" }

      expect(described_class::PALETTE).to include(childcare[:color])
    end

    it "never auto-assigns a color the chart already spent on an override" do
      spend
      event(
        "Transaction", at: tz.local(2026, 1, 26, 12),
        data: { "amount" => 60.0, "category" => "childcare" }
      )
      # Claim the whole palette, the way a fully-seeded category chart does.
      seeded = described_class::PALETTE.each_with_index.map { |hex, i| "cat#{i} = #{hex}" }
      datasets = build(series_key: "category", colors: seeded.join("\n"))[:datasets]

      expect(datasets.pluck(:color)).to all(satisfy { |c| described_class::PALETTE.exclude?(c) })
      expect(datasets.pluck(:color).uniq.length).to eq(datasets.length)
    end

    it "keeps an overflow color stable and legible" do
      spend
      event(
        "Transaction", at: tz.local(2026, 1, 26, 12),
        data: { "amount" => 60.0, "category" => "childcare" }
      )
      seeded = described_class::PALETTE.each_with_index.map { |hex, i| "cat#{i} = #{hex}" }
      colors = 2.times.map {
        datasets = build(series_key: "category", colors: seeded.join("\n"))[:datasets]
        datasets.find { |d| d[:label] == "Childcare" }[:color]
      }

      expect(colors.first).to match(/\A#[0-9a-f]{6}\z/)
      expect(colors.uniq.length).to eq(1)
    end

    it "lets a per-label color override win over the palette" do
      spend
      datasets = build(series_key: "category", colors: "groceries = #ff0000")[:datasets]

      expect(datasets.find { |d| d[:label] == "Groceries" }[:color]).to eq("#ff0000")
    end

    it "labels events missing the key rather than dropping them" do
      event("Transaction", at: tz.local(2026, 1, 5, 12), data: { "amount" => 10.0 })
      datasets = build(series_key: "category")[:datasets]

      expect(datasets.pluck(:label)).to eq(["(none)"])
      expect(datasets.first[:data]).to eq([10.0])
    end

    it "falls back to a single series when no series key is set" do
      spend
      datasets = build[:datasets]

      expect(datasets.length).to eq(1)
      expect(datasets.first[:data]).to eq([440.0])
    end

    it "puts money in and money out in separate stacks, side by side" do
      spend
      event(
        "Transaction", at: tz.local(2026, 1, 2, 12),
        data: { "amount" => -2_000.0, "category" => "pay check" }
      )
      datasets = build(series_key: "category", invert_sign: true)[:datasets]
      by_label = datasets.index_by { |d| d[:label] }

      expect(by_label["Pay Check"][:stack]).to eq("in")
      expect(by_label["Groceries"][:stack]).to eq("out")
      expect(by_label["Eat Out"][:stack]).to eq("out")
    end

    it "plots both stacks as magnitudes so neither hangs below zero" do
      spend
      event(
        "Transaction", at: tz.local(2026, 1, 2, 12),
        data: { "amount" => -2_000.0, "category" => "pay check" }
      )
      datasets = build(series_key: "category", invert_sign: true)[:datasets]

      expect(datasets.flat_map { |d| d[:data] }).to all(be >= 0)
      expect(datasets.find { |d| d[:label] == "Pay Check" }[:data]).to eq([2_000.0])
      expect(datasets.find { |d| d[:label] == "Groceries" }[:data]).to eq([400.0])
    end

    it "leaves the headline net signed even though the bars are magnitudes" do
      spend
      event(
        "Transaction", at: tz.local(2026, 1, 2, 12),
        data: { "amount" => -2_000.0, "category" => "pay check" }
      )

      # 2000 in, 440 out, inverted → net +1560.
      expect(build(series_key: "category", invert_sign: true)[:stats][:total]).to eq(1_560.0)
    end

    it "keeps a single stack when every series points the same way" do
      spend
      datasets = build(series_key: "category")[:datasets]

      expect(datasets.pluck(:stack).uniq).to eq(["in"])
    end

    it "reads values through invert_sign, which now shows up as the stack chosen" do
      spend

      # Source-positive spend reads as money OUT once inverted, so it moves stacks
      # while the bar height (a magnitude) stays put.
      plain_sets = build(series_key: "category")[:datasets]
      inverted_sets = build(series_key: "category", invert_sign: true)[:datasets]
      plain = plain_sets.find { |d| d[:label] == "Groceries" }
      inverted = inverted_sets.find { |d| d[:label] == "Groceries" }

      expect(plain[:stack]).to eq("in")
      expect(inverted[:stack]).to eq("out")
      expect(inverted[:data]).to eq([400.0])
    end
  end

  describe "readings" do
    def reading(key, value, at:, until_at: nil)
      result = Readings::Record.call(user, key, value, at: at)
      result.reading.update!(last_seen_at: until_at) if until_at
    end

    it "splits a prefix into one series per key and counts a held value in every day it spans" do
      reading("tesla.tire_pressure.front_right", 41, at: tz.local(2026, 1, 3, 8))
      held = { at: tz.local(2026, 1, 1, 8), until_at: tz.local(2026, 1, 3, 8) }
      reading("tesla.tire_pressure.front_left", 42, **held)
      reading("tesla.tire_pressure.front_right", 40, at: tz.local(2026, 1, 2, 8))
      reading("tesla.odometer", 1000, at: tz.local(2026, 1, 2, 8))

      config = { source: :readings, metric: :avg, series_by: :name, bucket: :day }
      result = described_class.new(
        chart(query: "tesla.tire_pressure", **config),
        start_at: "2026-01-01",
        end_at:   "2026-01-03",
      ).call

      series = result[:datasets].to_h { |dataset| [dataset[:label], dataset[:data]] }
      expect(series).to eq(
        "Front left"  => [42.0, 42.0, 42.0],
        "Front right" => [nil, 40.0, 41.0],
      )
    end

    it "draws a held value as a flat run from where it starts to where it was last seen" do
      reading("phone.battery", 80, at: tz.local(2026, 1, 1, 8), until_at: tz.local(2026, 1, 1, 9))
      reading("phone.battery", 70, at: tz.local(2026, 1, 1, 10), until_at: tz.local(2026, 1, 1, 11))

      result = described_class.new(
        chart(query: "phone.battery", source: :readings, metric: :avg, bucket: :none),
        start_at: "2026-01-01", end_at: "2026-01-01",
      ).call

      expect(result[:datasets].first[:data].first(2)).to eq([
        { x: tz.local(2026, 1, 1, 8).to_i * 1000, y: 80.0 },
        { x: tz.local(2026, 1, 1, 9).to_i * 1000, y: 80.0 },
      ])
    end

    it "holds a key's latest value past its last report, to now, as a held stretch" do
      travel_to(tz.local(2026, 1, 1, 15)) {
        reading("thermostat.upstairs.temperature", 66, at: tz.local(2025, 12, 28, 8))

        result = described_class.new(
          chart(query: "thermostat.upstairs", source: :readings, metric: :avg, bucket: :none),
          start_at: "2026-01-01", end_at: "2026-01-01",
        ).call

        expect(result[:datasets].sole[:data]).to eq([
          { x: tz.local(2026, 1, 1).to_i * 1000, y: 66.0 },
          { x: tz.local(2026, 1, 1, 15).to_i * 1000, y: 66.0, held: true },
        ])
      }
    end

    describe "yes/no readings" do
      def ms(hour) = tz.local(2026, 1, 1, hour).to_i * 1000

      before do
        reading("device.phone.battery", 30, at: tz.local(2026, 1, 1, 8), until_at: tz.local(2026, 1, 1, 9))
        reading("device.phone.charging", false, at: tz.local(2026, 1, 1, 7))
        reading("device.phone.charging", true, at: tz.local(2026, 1, 1, 8), until_at: tz.local(2026, 1, 1, 9))
        reading("device.phone.charging", false, at: tz.local(2026, 1, 1, 11), until_at: tz.local(2026, 1, 1, 12))
      end

      def build(**config)
        described_class.new(
          chart(query: "device", source: :readings, series_by: :name, **config),
          start_at: "2026-01-01", end_at: "2026-01-01",
        ).call
      end

      it "draws as the spans it was true, held until the next row says otherwise" do
        charging = build(bucket: :none)[:datasets].find { |dataset| dataset[:label] == "Phone charging" }

        expect(charging).to include(band: true, data: [], spans: [[ms(8), ms(11)]])
      end

      it "leaves the numbers beside it as lines, and out of the average" do
        result = build(bucket: :none, metric: :avg)
        battery = result[:datasets].find { |dataset| dataset[:label] == "Phone battery" }

        expect(battery).not_to have_key(:band)
        expect(result[:stats][:average]).to eq(30.0)
      end

      it "goes by the key's own name when it has one" do
        ReadingKey.find_by!(user: user, key: "device.phone.battery").update!(name: "iPhone")

        expect(build(bucket: :none)[:datasets].map { |dataset| dataset[:label] }).to contain_exactly(
          "iPhone",
          "Phone charging",
        )
      end

      it "gives each line its latest value for the legend, and the low and high for the header" do
        reading("device.phone.battery", 60, at: tz.local(2026, 1, 1, 10))
        result = build(bucket: :none)
        battery = result[:datasets].find { |dataset| dataset[:label] == "Phone battery" }

        expect(battery[:latest]).to eq(60.0)
        expect(result[:stats]).to include(low: 30.0, high: 60.0, average: 45.0)
      end

      it "rings another device's dots while it charges, and shades only the ones named" do
        reading("device.mac.battery", 76, at: tz.local(2026, 1, 1, 7), until_at: tz.local(2026, 1, 1, 9))
        reading("device.mac.battery", 80, at: tz.local(2026, 1, 1, 10), until_at: tz.local(2026, 1, 1, 12))
        reading("device.mac.charging", true, at: tz.local(2026, 1, 1, 8), until_at: tz.local(2026, 1, 1, 12))
        datasets = build(bucket: :none, bands: "Phone charging\n")[:datasets]
        mac = datasets.find { |dataset| dataset[:label] == "Mac battery" }

        expect(datasets.pluck(:label)).not_to include("Mac charging")
        expect(datasets.find { |dataset| dataset[:label] == "Phone charging" }).to include(band: true)
        expect(mac[:flagged]).to be(true)
        expect(mac[:data].map { |point| [point[:x], point[:flag]] }.first(3)).to eq([
          [ms(7), nil],
          [ms(9), true],
          [ms(10), true],
        ])
      end

      it "stays a number when bucketed" do
        charging = build(bucket: :day, metric: :max)[:datasets].find { |dataset|
          dataset[:label] == "Phone charging"
        }

        expect(charging).not_to have_key(:band)
        expect(charging[:data]).to eq([1.0])
      end
    end

    it "counts the times a yes/no turned on, on the day it turned on" do
      running = ->(value, day, hour) {
        reading("hass.running.litter_box", value, at: tz.local(2026, 1, day, hour))
      }
      running.call(true, 1, 8)
      running.call(false, 1, 9)
      running.call(true, 1, 23)
      running.call(false, 2, 1)
      running.call(true, 2, 12)
      running.call(false, 2, 13)
      reading("tesla.charge_state", "Starting", at: tz.local(2026, 1, 1, 8))
      reading("tesla.charge_state", "Charging", at: tz.local(2026, 1, 1, 9))
      reading("tesla.charge_state", "Complete", at: tz.local(2026, 1, 1, 11))

      result = described_class.new(
        chart(
          query:   "",
          source:  :readings,
          queries: "Litter = hass.running.litter_box\nCharge = tesla.charge_state = Charging, Starting\n",
          metric:  :count,
          bucket:  :day,
        ),
        start_at: "2026-01-01", end_at: "2026-01-03",
      ).call

      series = result[:datasets].to_h { |dataset| [dataset[:label], dataset[:data]] }
      expect(series).to eq("Litter" => [2, 1, 0], "Charge" => [1, 0, 0])
    end

    it "shades a state while it says one of the values asked for" do
      reading("tesla.charge_state", "Starting", at: tz.local(2026, 1, 1, 8))
      reading("tesla.charge_state", "Charging", at: tz.local(2026, 1, 1, 9))
      reading("tesla.charge_state", "Complete", at: tz.local(2026, 1, 1, 11), until_at: tz.local(2026, 1, 1, 12))
      reading("tesla.battery", 80, at: tz.local(2026, 1, 1, 8))

      result = described_class.new(
        chart(
          query:   "",
          source:  :readings,
          queries: "Battery = tesla.battery\nCharging = tesla.charge_state = Charging, Starting\n",
          bucket:  :none,
        ),
        start_at: "2026-01-01", end_at: "2026-01-01",
      ).call
      charging = result[:datasets].find { |dataset| dataset[:label] == "Charging" }

      ms = ->(hour) { tz.local(2026, 1, 1, hour).to_i * 1000 }
      expect(charging).to include(band: true, spans: [[ms[8], ms[11]]])
    end

    describe "shades" do
      def at(hour) = tz.local(2026, 1, 1, hour)
      def ms(hour) = at(hour).to_i * 1000
      def ends = at(0).end_of_day.to_i * 1000

      let(:queries) {
        <<~TXT
          Main temperature = thermostat.main.temperature
          Main low = thermostat.main.target_low
          Main high = thermostat.main.target_high
        TXT
      }

      before do
        reading("thermostat.main.target_low", 64, at: at(8), until_at: at(12))
        reading("thermostat.main.target_high", 70, at: at(6), until_at: at(10))
        reading("thermostat.main.temperature", 66, at: at(9))
      end

      def build(**config)
        described_class.new(
          chart(
            query:      "",
            source:     :readings,
            queries:    queries,
            shades:     "Main = main low .. Main high",
            y_min:      "60",
            y_max:      "",
            **config,
          ),
          start_at: "2026-01-01", end_at: "2026-01-01",
        ).call
      end

      it "fills between the two series wherever both held a value" do
        area = build(bucket: :none)[:areas].sole

        expect(area).to include(
          label:  "Main",
          low:    "Main low",
          high:   "Main high",
          latest: [64.0, 70.0],
        )
        expect(area[:steps]).to eq([[ms(8), ends, 64.0, 70.0]])
      end

      it "holds each side until its next reading, as a target stays set until it changes" do
        reading("thermostat.main.target_low", 62, at: at(11), until_at: at(12))
        reading("thermostat.main.target_high", 72, at: at(11), until_at: at(12))

        expect(build(bucket: :none)[:areas].sole[:steps]).to eq([
          [ms(8), ms(11), 64.0, 70.0],
          [ms(11), ms(12), 62.0, 72.0],
        ])
      end

      it "marks the two series as its edges and leaves them out of the header" do
        result = build(bucket: :none)
        edges = result[:datasets].select { |dataset| dataset[:edge] }.pluck(:label)

        expect(edges).to contain_exactly("Main low", "Main high")
        expect(result[:stats]).to include(low: 66.0, high: 66.0)
      end

      it "leaves a bucketed chart to fill between its lines" do
        area = build(bucket: :day)[:areas].sole

        expect(area).not_to have_key(:steps)
      end

      it "sends the axis span it was given, and nothing for a blank end" do
        result = build(bucket: :none)

        expect(result).to include(y_min: 60.0, y_max: nil)
      end
    end
  end
end

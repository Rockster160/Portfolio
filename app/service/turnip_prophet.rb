# Animal Crossing turnip price predictions: given the Sunday buy price and
# whichever half-day sell prices are known, which of the four weekly patterns
# the island is on and the range every remaining half-day can land in.
#
# A line-for-line port of predictions.js from mikebryant/ac-nh-turnip-prices
# (Turnip Prophet), Apache License 2.0. The order of every floating point
# operation is kept, so the probabilities match the site's to the last digit
# or so; spec/services/turnip_prophet_spec.rb holds answers taken from it.
#
# Prices are the game's 14 half-days: Sunday AM and PM are both the buy price,
# then Monday AM through Saturday PM. A nil is a half-day not known yet.
class TurnipProphet
  PATTERNS = ["Fluctuating", "Large spike", "Decreasing", "Small spike"].freeze
  DAYS = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat"].freeze
  LABELS = DAYS.flat_map { |day| ["#{day} AM", "#{day} PM"] }.freeze

  # How likely each pattern is this week, given last week's.
  PROBABILITY_MATRIX = [
    [0.20, 0.30, 0.15, 0.35],
    [0.50, 0.05, 0.20, 0.25],
    [0.25, 0.45, 0.05, 0.25],
    [0.45, 0.25, 0.15, 0.15],
  ].freeze
  # The long-run share of each pattern, for a week whose previous one isn't known.
  STEADY_STATE = [4530 / 13_082.0, 3236 / 13_082.0, 1931 / 13_082.0, 3385 / 13_082.0].freeze

  RATE_MULTIPLIER = 10_000.0
  COLORS = {
    "Price" => "#FACC15",
    "High"  => "#3FB950",
    "Low"   => "#F85149",
  }.freeze

  # Sums floats with Neumaier's compensation, so the many tiny probabilities
  # a decay adds up don't lose their low bits.
  def self.float_sum(input)
    sum = 0.0
    lost = 0.0
    input.each { |cur|
      total = sum + cur
      lost += sum.abs >= cur.abs ? (sum - total) + cur : (cur - total) + sum
      sum = total
    }
    sum + lost
  end

  # Running sums as [sum, lost bits] pairs, kept apart so subtracting two of
  # them doesn't throw the lost bits away.
  def self.prefix_float_sum(input)
    prefix = [[0.0, 0.0]]
    sum = 0.0
    lost = 0.0
    input.each { |cur|
      total = sum + cur
      lost += sum.abs >= cur.abs ? (sum - total) + cur : (cur - total) + sum
      sum = total
      prefix << [sum, lost]
    }
    prefix
  end

  def self.range_length(range)
    range[1] - range[0]
  end

  def self.range_intersect(first, second)
    return nil if first[0] > second[1] || first[1] < second[0]

    [[first[0], second[0]].max, [first[1], second[1]].min]
  end

  def self.range_intersect_length(first, second)
    return 0 if first[0] > second[1] || first[1] < second[0]

    range_length(range_intersect(first, second))
  end

  # A rate's probability density, approximated as a uniform chance across each
  # whole-number step: prob[i] covers [value_start + i, value_start + i + 1).
  # Rates are on the RATE_MULTIPLIER scale.
  #
  # The probabilities are only worked out when a known price narrows the rate.
  # A decay moves the bounds at once and holds its spreading until then: most
  # come after the last known price, where only the bounds are ever read, and
  # spreading those was nearly all the work. Deferred, they run in the same
  # order on the same numbers, so nothing changes.
  class Pdf
    attr_reader :value_start, :value_end

    def initialize(low, high)
      @value_start = low.floor
      @value_end = high.ceil
      @pending = []
      @start_range = [low, high]
      @prob = nil
    end

    def prob
      spread!
      @prob
    end

    def range_of(idx)
      [@value_start + idx, @value_start + idx + 1]
    end

    def min_value
      @value_start
    end

    def max_value
      @value_end
    end

    def normalize
      total = TurnipProphet.float_sum(@prob)
      @prob = @prob.map { |p| p / total }
      total
    end

    # Narrows the rate to `range` and returns how likely it was to be in it.
    def range_limit(range)
      spread!
      first = [range[0], min_value].max
      last = [range[1], max_value].min
      if first >= last
        @value_start = @value_end = 0
        @prob = []
        return 0
      end

      first = first.floor
      last = last.ceil
      start_idx = first - @value_start
      end_idx = last - @value_start
      (start_idx...end_idx).each { |i|
        @prob[i] *= TurnipProphet.range_intersect_length(range_of(i), range)
      }
      @prob = @prob[start_idx...end_idx]
      @value_start = first
      @value_end = last
      normalize
    end

    # Takes a uniform random amount in [decay_min, decay_max] off the rate,
    # both rounded to whole steps.
    def decay(decay_min, decay_max)
      decay_min = decay_min.round
      decay_max = decay_max.round
      @pending << (decay_max - decay_min)
      @value_start -= decay_max
      @value_end -= decay_min
    end

    private

    def spread!
      @prob ||= uniform(@start_range)
      @pending.each { |width| @prob = convolve(@prob, width) }
      @pending = []
    end

    # Read before any decay, so the steps are the ones the range was made on.
    def uniform(range)
      total = TurnipProphet.range_length(range)
      start = range[0].floor
      Array.new(range[1].ceil - start) { |i|
        TurnipProphet.range_intersect_length([start + i, start + i + 1], range) / total
      }
    end

    # The sum of this piecewise uniform density with a uniform one `max_y`
    # steps wide, worked out a step at a time from a prefix sum.
    def convolve(prob, max_y)
      prefix = TurnipProphet.prefix_float_sum(prob)
      max_x = prob.length
      Array.new(prob.length + max_y) { |i|
        left = [0, i - max_y].max
        right = [max_x - 1, i].min
        numbers = [prefix[right + 1][0], prefix[right + 1][1], -prefix[left][0], -prefix[left][1]]
        # Each end of the window counts half.
        numbers << (-prob[left] / 2) if left == i - max_y
        numbers << (-prob[right] / 2) if right == i
        TurnipProphet.float_sum(numbers) / max_y
      }
    end
  end

  # `prices` is the 12 sell prices, Monday AM first, as an Array or as a Hash
  # keyed "Mon AM" (any case, spacing or full day name). `previous` is last
  # week's pattern name, blank when it isn't known.
  def initialize(buy: nil, prices: [], previous: nil, first_buy: false)
    @buy = positive(buy)
    @sells = self.class.normalize_prices(prices)
    @previous = PATTERNS.index { |name| name.casecmp?(previous.to_s.strip) }
    @first_buy = first_buy
    @fudge_factor = 0
  end

  def self.normalize_prices(prices)
    if prices.is_a?(Hash)
      by_key = prices.to_h.transform_keys { |key| key_for(key) }
      return LABELS.map { |label| positive_price(by_key[key_for(label)]) }
    end

    Array(prices).first(12).then { |list| list + ([nil] * (12 - list.length)) }.map { |value|
      positive_price(value)
    }
  end

  # "Mon AM", "monday_am" and "MONAM" are all "monam".
  def self.key_for(label)
    letters = label.to_s.downcase.gsub(/[^a-z]/, "")
    "#{letters.first(3)}#{letters.last(2)}"
  end

  def self.positive_price(value)
    number = value.to_s.strip.to_i
    number.positive? ? number : nil
  end

  # Every pattern and set of phase lengths the prices still fit, with its
  # probability, highest pattern first; the first row is the overall range.
  def analyze
    given = [@buy, @buy, *@sells]
    possibilities = []
    6.times { |fudge|
      @fudge_factor = fudge
      possibilities = generate_possibilities(given)
      break if possibilities.any?
    }
    return [] if possibilities.empty?

    total = possibilities.sum { |poss| poss[:probability] }
    possibilities.each { |poss|
      poss[:probability] /= total
      mins = []
      maxes = []
      poss[:prices][2..].each { |day|
        if day[:min] == day[:max]
          # A known price after unknown ones means a missed half-day: only
          # what comes after it is still ahead.
          mins = []
          maxes = []
        else
          mins << day[:min]
          maxes << day[:max]
        end
      }
      if mins.empty?
        mins << poss[:prices].last[:min]
        maxes << poss[:prices].last[:max]
      end
      poss[:week_guaranteed_minimum] = mins.max
      poss[:week_max] = maxes.max
    }

    totals = (0..3).index_with { |pattern|
      possibilities.select { |poss| poss[:pattern] == pattern }.sum { |poss| poss[:probability] }
    }
    possibilities.each { |poss| poss[:category_total_probability] = totals[poss[:pattern]] }
    possibilities = possibilities.each_with_index.sort_by { |poss, index|
      [-poss[:category_total_probability], -poss[:probability], index]
    }.map(&:first)

    overall = Array.new(14) { |day|
      {
        min: possibilities.map { |poss| poss[:prices][day][:min] }.min,
        max: possibilities.map { |poss| poss[:prices][day][:max] }.max,
      }
    }
    [
      {
        pattern:                 4,
        prices:                  overall,
        week_guaranteed_minimum: possibilities.pluck(:week_guaranteed_minimum).min,
        week_max:                possibilities.pluck(:week_max).max,
      },
      *possibilities,
    ]
  end

  # What a page or a Jil task shows: the chance of each pattern, the range of
  # every half-day, a summary line and a chart in the shape a Jil panel takes.
  def predict
    rows = analyze
    return no_match if rows.empty?

    overall = rows.first
    chances = rows.drop(1).group_by { |row| row[:pattern] }.map { |pattern, group|
      { "name" => PATTERNS[pattern], "chance" => group.first[:category_total_probability] }
    }
    days = LABELS.each_with_index.map { |label, i|
      day = overall[:prices][i + 2]
      { "label" => label, "low" => day[:min], "high" => day[:max], "price" => @sells[i] }
    }
    {
      "buy"      => @buy,
      "patterns" => chances,
      "pattern"  => settled(chances),
      "low"      => overall[:week_guaranteed_minimum],
      "high"     => overall[:week_max],
      "days"     => days,
      "summary"  => summary(chances, overall),
      "chart"    => chart(days),
    }
  end

  # The pattern the prices pin down, or "" while more than one still fits.
  def pattern
    predict["pattern"]
  end

  private

  def positive(value)
    self.class.positive_price(value)
  end

  def settled(chances)
    chances.find { |row| row["chance"] > 0.999 }&.dig("name").to_s
  end

  def no_match
    {
      "buy"      => @buy,
      "patterns" => [],
      "pattern"  => "",
      "low"      => nil,
      "high"     => nil,
      "days"     => LABELS.each_with_index.map { |label, i|
        { "label" => label, "low" => nil, "high" => nil, "price" => @sells[i] }
      },
      "summary"  => "These prices don't fit any pattern. One of them may be mistyped.",
      "chart"    => chart([]),
    }
  end

  def summary(chances, overall)
    shown = chances.select { |row| row["chance"] >= 0.005 }
    odds = shown.each_with_index.map { |row, i|
      text = "#{row["name"]} #{(row["chance"] * 100).round}%"
      i.zero? ? "**#{text}**" : text
    }
    range = "At least #{overall[:week_guaranteed_minimum]}, up to #{overall[:week_max]}"
    range += " · bought at #{@buy}" if @buy
    range += " · last week #{PATTERNS[@previous].downcase}" if @previous
    "#{odds.join(" · ")}\n#{range}"
  end

  def chart(days)
    # Prices first, so the line is drawn over the range, with a gap for each
    # half-day not known yet.
    points = { "Price" => "price", "High" => "high", "Low" => "low" }.flat_map { |series, key|
      days.map { |day| { "x" => day["label"], "y" => day[key], "series" => series } }
    }
    {
      "kind"   => "line",
      "points" => points,
      "colors" => COLORS,
      "areas"  => [{ "low" => "Low", "high" => "High", "color" => COLORS["High"] }],
    }
  end

  def intceil(value)
    (value + 0.99999).truncate
  end

  def rate_range_from_given_and_base(given, buy)
    [
      RATE_MULTIPLIER * (given - 0.99999) / buy,
      RATE_MULTIPLIER * (given + 0.00001) / buy,
    ]
  end

  def get_price(rate, buy)
    intceil(rate * buy / RATE_MULTIPLIER)
  end

  def out_of_range?(price, min_pred, max_pred)
    price < min_pred - @fudge_factor || price > max_pred + @fudge_factor
  end

  # Each half-day an independent uniform rate. Returns how likely the known
  # prices were, or 0 when one couldn't happen; appends the predicted ranges.
  def generate_individual_random_price(given, predicted, start, length, rate_min, rate_max)
    rate_min *= RATE_MULTIPLIER
    rate_max *= RATE_MULTIPLIER
    buy = given[0]
    rate_range = [rate_min, rate_max]
    prob = 1

    (start...(start + length)).each { |i|
      min_pred = get_price(rate_min, buy)
      max_pred = get_price(rate_max, buy)
      unless given[i].nil?
        return 0 if out_of_range?(given[i], min_pred, max_pred)

        real = rate_range_from_given_and_base(given[i].clamp(min_pred, max_pred), buy)
        prob *= self.class.range_intersect_length(rate_range, real) / self.class.range_length(rate_range)
        min_pred = max_pred = given[i]
      end
      predicted << { min: min_pred, max: max_pred }
    }
    prob
  end

  # One starting rate that drops by a random amount every half-day.
  def generate_decreasing_random_price(given, predicted, start, length, start_min, start_max, decay_min, decay_max)
    start_min *= RATE_MULTIPLIER
    start_max *= RATE_MULTIPLIER
    decay_min *= RATE_MULTIPLIER
    decay_max *= RATE_MULTIPLIER
    buy = given[0]
    rate_pdf = Pdf.new(start_min, start_max)
    prob = 1

    (start...(start + length)).each { |i|
      min_pred = get_price(rate_pdf.min_value, buy)
      max_pred = get_price(rate_pdf.max_value, buy)
      unless given[i].nil?
        return 0 if out_of_range?(given[i], min_pred, max_pred)

        real = rate_range_from_given_and_base(given[i].clamp(min_pred, max_pred), buy)
        prob *= rate_pdf.range_limit(real)
        return 0 if prob.zero?

        min_pred = max_pred = given[i]
      end
      predicted << { min: min_pred, max: max_pred }
      rate_pdf.decay(decay_min, decay_max)
    }
    prob
  end

  # A peak of three: the middle at the peak rate, either side a random rate
  # under it, less one.
  def generate_peak_price(given, predicted, start, rate_min, rate_max)
    rate_min *= RATE_MULTIPLIER
    rate_max *= RATE_MULTIPLIER
    buy = given[0]
    prob = 1
    rate_range = [rate_min, rate_max]

    middle = given[start + 1]
    unless middle.nil?
      min_pred = get_price(rate_min, buy)
      max_pred = get_price(rate_max, buy)
      return 0 if out_of_range?(middle, min_pred, max_pred)

      real = rate_range_from_given_and_base(middle.clamp(min_pred, max_pred), buy)
      prob *= self.class.range_intersect_length(rate_range, real) / self.class.range_length(rate_range)
      return 0 if prob.zero?

      rate_range = self.class.range_intersect(rate_range, real)
    end

    # The rate X is uniform on [A, B] and each side Y uniform on [C, X], so
    # Z = Y - C is U(0, 1) * U(A - C, B - C), with
    # P(Z <= t) = (F(t, Z2) - F(t, Z1)) / (Z2 - Z1) for the F below.
    [given[start], given[start + 2]].each { |price|
      next if price.nil?

      min_pred = get_price(rate_min, buy) - 1
      max_pred = get_price(rate_range[1], buy) - 1
      return 0 if out_of_range?(price, min_pred, max_pred)

      rate2 = rate_range_from_given_and_base(price.clamp(min_pred, max_pred) + 1, buy)
      big_f = ->(t, zz) {
        next 0 if t <= 0

        zz < t ? zz : t - (t * (Math.log(t) - Math.log(zz)))
      }
      low, high = rate_range
      floor = rate_min
      z1 = low - floor
      z2 = high - floor
      py = ->(t) { (big_f.call(t - floor, z2) - big_f.call(t - floor, z1)) / (z2 - z1) }
      prob *= py.call(rate2[1]) - py.call(rate2[0])
      return 0 if prob.zero?
    }

    min_pred = get_price(rate_min, buy) - 1
    max_pred = get_price(rate_max, buy) - 1
    min_pred = max_pred = given[start] unless given[start].nil?
    predicted << { min: min_pred, max: max_pred }

    min_pred = predicted[start][:min]
    max_pred = get_price(rate_max, buy)
    min_pred = max_pred = given[start + 1] unless given[start + 1].nil?
    predicted << { min: min_pred, max: max_pred }

    min_pred = get_price(rate_min, buy) - 1
    max_pred = predicted[start + 1][:max] - 1
    min_pred = max_pred = given[start + 2] unless given[start + 2].nil?
    predicted << { min: min_pred, max: max_pred }

    prob
  end

  def opening(given)
    [{ min: given[0], max: given[0] }, { min: given[0], max: given[0] }]
  end

  def found(pattern, predicted, probability)
    [{ pattern: pattern, prices: predicted, probability: probability }]
  end

  def scaled(rows, factor)
    rows.each { |row| row[:probability] *= factor }
  end

  # Fluctuating: high, decreasing, high, decreasing, high.
  def fluctuating_with_lengths(given, high1, dec1, high2, dec2, high3)
    predicted = opening(given)
    probability = 1

    probability *= generate_individual_random_price(given, predicted, 2, high1, 0.9, 1.4)
    return [] if probability.zero?

    probability *= generate_decreasing_random_price(given, predicted, 2 + high1, dec1, 0.6, 0.8, 0.04, 0.1)
    return [] if probability.zero?

    probability *= generate_individual_random_price(given, predicted, 2 + high1 + dec1, high2, 0.9, 1.4)
    return [] if probability.zero?

    probability *= generate_decreasing_random_price(
      given, predicted, 2 + high1 + dec1 + high2, dec2, 0.6, 0.8, 0.04, 0.1
    )
    return [] if probability.zero?

    raise ArgumentError, "Phase lengths don't add up" if 2 + high1 + dec1 + high2 + dec2 + high3 != 14

    before = 2 + high1 + dec1 + high2 + dec2
    probability *= generate_individual_random_price(given, predicted, before, 14 - before, 0.9, 1.4)
    return [] if probability.zero?

    found(0, predicted, probability)
  end

  def fluctuating(given)
    (2...4).flat_map { |dec1|
      (0...7).flat_map { |high1|
        (0...(7 - high1)).flat_map { |high3|
          rows = fluctuating_with_lengths(given, high1, dec1, 7 - high1 - high3, 5 - dec1, high3)
          scaled(rows, 1.0 / (4 - 2) / 7 / (7 - high1))
        }
      }
    }
  end

  # Large spike: decreasing, then a spike up to six times the buy price, then low.
  def large_spike_with_peak(given, peak_start)
    predicted = opening(given)
    probability = 1

    probability *= generate_decreasing_random_price(given, predicted, 2, peak_start - 2, 0.85, 0.9, 0.03, 0.05)
    return [] if probability.zero?

    min_randoms = [0.9, 1.4, 2.0, 1.4, 0.9, 0.4, 0.4, 0.4, 0.4, 0.4, 0.4]
    max_randoms = [1.4, 2.0, 6.0, 2.0, 1.4, 0.9, 0.9, 0.9, 0.9, 0.9, 0.9]
    (peak_start...14).each { |i|
      probability *= generate_individual_random_price(
        given, predicted, i, 1, min_randoms[i - peak_start], max_randoms[i - peak_start]
      )
      return [] if probability.zero?
    }
    found(1, predicted, probability)
  end

  def large_spike(given)
    (3...10).flat_map { |peak_start|
      scaled(large_spike_with_peak(given, peak_start), 1.0 / (10 - 3))
    }
  end

  # Decreasing all week.
  def decreasing(given)
    predicted = opening(given)
    probability = generate_decreasing_random_price(given, predicted, 2, 14 - 2, 0.85, 0.9, 0.03, 0.05)
    return [] if probability.zero?

    found(2, predicted, probability)
  end

  # Small spike: decreasing, a spike to around twice the buy price, decreasing.
  def small_spike_with_peak(given, peak_start)
    predicted = opening(given)
    probability = 1

    probability *= generate_decreasing_random_price(given, predicted, 2, peak_start - 2, 0.4, 0.9, 0.03, 0.05)
    return [] if probability.zero?

    probability *= generate_individual_random_price(given, predicted, peak_start, 2, 0.9, 1.4)
    return [] if probability.zero?

    probability *= generate_peak_price(given, predicted, peak_start + 2, 1.4, 2.0)
    return [] if probability.zero?

    if peak_start + 5 < 14
      probability *= generate_decreasing_random_price(
        given, predicted, peak_start + 5, 14 - (peak_start + 5), 0.4, 0.9, 0.03, 0.05
      )
      return [] if probability.zero?
    end

    found(3, predicted, probability)
  end

  def small_spike(given)
    (2...10).flat_map { |peak_start|
      scaled(small_spike_with_peak(given, peak_start), 1.0 / (10 - 2))
    }
  end

  def generate_all_patterns(given)
    transition = @previous ? PROBABILITY_MATRIX[@previous] : STEADY_STATE
    [
      fluctuating(given),
      large_spike(given),
      decreasing(given),
      small_spike(given),
    ].each_with_index.flat_map { |rows, pattern| scaled(rows, transition[pattern]) }
  end

  # Without a buy price every one from 90 to 110 is equally likely; a first
  # week on the island is always a small spike.
  def generate_possibilities(given)
    return generate_all_patterns(given) unless @first_buy || given[0].nil?

    (90..110).flat_map { |buy|
      candidate = given.dup
      candidate[0] = candidate[1] = buy
      @first_buy ? small_spike(candidate) : generate_all_patterns(candidate)
    }
  end
end

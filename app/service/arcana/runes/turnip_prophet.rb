# Arcana's way into TurnipProphet, so a spell can turn logged turnip prices into
# the week's predictions and hand them to a page or a widget.
class Arcana::Runes::TurnipProphet < Arcana::Runes::Base
  def transmute(value)
    @casting.transmute(value, :Hash)
  end

  # TurnipProphet.predict(98, { "Mon AM" => 87 }, "Small spike", false, sunday)
  # -> the chance of each pattern, every half-day's range, and the week laid
  # out for a monitor card: title, summary, chart and sections.
  def predict(buy, prices, previous=nil, first_buy=nil, week=nil)
    prophet(buy, prices, previous: previous, first_buy: first_buy, week: week).predict
  end

  # The pattern a week's prices pin down, or "" while more than one still
  # fits: last week's, for this week's `previous`.
  def pattern(buy, prices)
    prophet(buy, prices).pattern
  end

  private

  def prophet(buy, prices, previous: nil, first_buy: false, week: nil)
    ::TurnipProphet.new(
      week:      week.presence && @casting.transmute(week, :Date),
      buy:       buy,
      prices:    prices.is_a?(::Hash) ? prices : Array(prices),
      previous:  previous,
      first_buy: first_buy == true,
    )
  end
end

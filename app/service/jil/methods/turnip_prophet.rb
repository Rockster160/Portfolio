# Jil's way into TurnipProphet, so a task can turn logged turnip prices into
# the week's predictions and hand them to a page or a widget.
class Jil::Methods::TurnipProphet < Jil::Methods::Base
  def cast(value)
    @jil.cast(value, :Hash)
  end

  # TurnipProphet.predict(98, { "Mon AM" => 87 }, "Small spike", false) -> the
  # chance of each pattern, every half-day's range, a markdown summary and a
  # chart in the shape Monitor data and Widget.set take.
  def predict(buy, prices, previous=nil, first_buy=nil)
    prophet(buy, prices, previous: previous, first_buy: first_buy).predict
  end

  # The pattern a week's prices pin down, or "" while more than one still
  # fits: last week's, for this week's `previous`.
  def pattern(buy, prices)
    prophet(buy, prices).pattern
  end

  private

  def prophet(buy, prices, previous: nil, first_buy: false)
    ::TurnipProphet.new(
      buy:       buy,
      prices:    prices.is_a?(::Hash) ? prices : Array(prices),
      previous:  previous,
      first_buy: first_buy == true,
    )
  end
end

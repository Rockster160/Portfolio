# A week's turnip predictions laid out for a page, in the keys a monitor card
# on the Quests page draws (and a phone widget, for the chart):
#
#   title     the week, "Week 50, 2026"
#   summary   the odds and the week's range as two lines of markdown
#   chart     the range every half-day can land in as a shaded band, the
#             known prices over it and the buy price across it
#   sections  the week's prices as boxes to type into, keyed "Buy" and
#             "Mon AM"…"Sat PM"; each pattern's chance with its own range; the
#             pattern this week and last
class TurnipProphet::Panel
  BAND = "#8B949E".freeze
  PRICE = "#BC8CFF".freeze
  BUY = "#D2A679".freeze
  WEEKDAYS = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"].freeze

  def initialize(prophet, result)
    @prophet = prophet
    @result = result
  end

  def to_h
    {
      "title"    => title,
      "summary"  => summary,
      "chart"    => chart,
      "sections" => [prices_section, predictions_section, pattern_section],
    }
  end

  private

  def week
    @prophet.week
  end

  # Named for its Monday, as the game's calendar counts weeks.
  def title
    return "This week" if week.nil?

    monday = week + 1
    "Week #{monday.cweek}, #{monday.cwyear}"
  end

  def percent(chance)
    return "<0.1%" if chance.positive? && chance < 0.001

    "#{(chance * 100).round(1)}%"
  end

  def summary
    chances = @result["patterns"]
    return "These prices don't fit any pattern. One of them may be mistyped." if chances.empty?

    odds = chances.select { |row| row["chance"] >= 0.005 }.each_with_index.map { |row, i|
      text = "#{row["name"]} #{(row["chance"] * 100).round}%"
      i.zero? ? "**#{text}**" : text
    }
    range = "At least #{@result["low"]}, up to #{@result["high"]}"
    range += " · bought at #{@prophet.buy}" if @prophet.buy
    "#{odds.join(" · ")}\n#{range}"
  end

  # Known prices first, so they're drawn over the band; a gap wherever a
  # half-day isn't known. The axis names each day once, at its AM.
  def chart
    days = @result["days"]
    points = { "Price" => "price", "High" => "high", "Low" => "low" }.flat_map { |series, key|
      days.map { |day| { "x" => day["label"], "y" => day[key], "series" => series } }
    }
    {
      "kind"   => "line",
      "points" => points,
      "colors" => { "Price" => PRICE, "High" => BAND, "Low" => BAND },
      "styles" => { "High" => { "dots" => false, "width" => 0 }, "Low" => { "dots" => false, "width" => 0 } },
      "areas"  => [{ "low" => "Low", "high" => "High", "color" => BAND }],
      "lines"  => @prophet.buy ? [{ "y" => @prophet.buy, "color" => BUY, "label" => "Bought at #{@prophet.buy}" }] : [],
      "ticks"  => TurnipProphet::DAYS.to_h { |day| ["#{day} AM", day] },
      "legend" => false,
    }
  end

  def day_title(name, offset)
    week ? "#{name}, #{(week + offset).strftime("%-d %b")}" : name
  end

  def prices_section
    sells = @prophet.sells
    rows = WEEKDAYS.each_with_index.map { |name, i|
      {
        "label"  => day_title(name, i + 1),
        "inputs" => [
          { "key" => "#{TurnipProphet::DAYS[i]} AM", "value" => sells[i * 2], "placeholder" => "AM" },
          { "key" => "#{TurnipProphet::DAYS[i]} PM", "value" => sells[(i * 2) + 1], "placeholder" => "PM" },
        ],
      }
    }
    buy = { "label" => day_title("Sunday", 0), "inputs" => [{ "key" => "Buy", "value" => @prophet.buy, "placeholder" => "Buy" }] }
    { "rows" => [buy, *rows] }
  end

  def predictions_section
    rows = @result["patterns"].map { |row|
      {
        "label"  => row["name"],
        "detail" => "Min: #{row["low"]} – Max: #{row["high"]}",
        "value"  => percent(row["chance"]),
      }
    }
    if rows.empty?
      rows << { "label" => "No pattern fits these prices", "detail" => "One of them may be mistyped." }
    end
    { "title" => "Predictions", "rows" => rows }
  end

  def pattern_section
    {
      "title" => "Pattern",
      "rows"  => [
        { "label" => "Current pattern", "value" => @result["pattern"].presence || "Unknown" },
        { "label" => "Previous pattern", "value" => @result["previous"].presence || "Unknown" },
      ],
    }
  end
end

class Arcana::Runes::Date < Arcana::Runes::Base
  TIME_INDICES = %w[wday mday yday zday].freeze
  TIMEPIECES = %w[second minute hour day week month year].freeze

  # Nothing, or something that isn't a date, stays nothing, so a date that was
  # never set reads as false and the methods below hand back nothing for it.
  def transmute(value)
    return if value.blank?

    case value
    when Numeric then value < 10**10 ? Time.zone.at(value) : Time.zone.at(value / 1000.to_f)
    when String then value.in_time_zone(@casting.user.timezone)
    else value.to_datetime.in_time_zone(@casting.user.timezone)
    end
  rescue Date::Error, TypeError, NoMethodError
    nil
  end

  def init(line)
    Time.zone.local(*evalargs(line.args))
  end

  def now
    Time.current
  end

  def piece(date, timepiece)
    return unless timepiece.gsub(/s$/, "").in?(TIMEPIECES + TIME_INDICES)
    return if (date = transmute(date)).nil?

    if timepiece == "zday"
      date.to_date.jd
    else
      date.send(timepiece)
    end
  end

  def ago(num, interval)
    return unless interval.gsub(/s$/, "").in?(TIMEPIECES)

    @casting.transmute(num, :Numeric).send(interval).ago
  end

  def from_now(num, interval)
    return unless interval.gsub(/s$/, "").in?(TIMEPIECES)

    @casting.transmute(num, :Numeric).send(interval).from_now
  end

  # Extracts a date/time from a natural-language phrase. `context` biases the
  # resolution of ambiguous times (e.g. "8:30am" said at 11pm).
  #   "future" — roll past matches forward (use for scheduling commands)
  #   "past"   — roll future matches backward (use for logging commands)
  #   "any"    — let Chronic decide based on its own heuristics
  def parse(text, context=nil)
    ctx = { future: :future, past: :past }[context.to_s.downcase.to_sym]
    opts = ctx ? { context: ctx } : {}
    @casting.user.timezone {
      ::Parsing::Times.extract_time(text.to_s, opts).last || Time.current
    }
  end

  # Extract a duration in minutes from a natural-language phrase. Supports
  # "for 20 minutes", "1h 30m", "90m", "1.5 hours", "an hour", "half hour",
  # etc. Returns 0 if no duration atom is found.
  def extract_minutes(text)
    ::Parsing::Durations.extract(text.to_s)
  end

  # Returns the phrase with every duration atom (and optional leading "for")
  # removed. Useful for pulling the name/location portion out.
  def strip_duration(text)
    ::Parsing::Durations.strip(text.to_s)
  end

  def adjust(date, direction, duration)
    return unless direction.in?(["+", "-"])
    return if (date = transmute(date)).nil?

    date.send(direction, duration.to_f)
  end

  def add(date, num, timepiece)
    return unless timepiece.gsub(/s$/, "").in?(TIMEPIECES)
    return if (date = transmute(date)).nil?

    date + @casting.transmute(num, :Numeric).send(timepiece)
  end

  def subtract(date, num, timepiece)
    return unless timepiece.gsub(/s$/, "").in?(TIMEPIECES)
    return if (date = transmute(date)).nil?

    date - @casting.transmute(num, :Numeric).send(timepiece)
  end

  def round(date, direction, interval)
    return if (date = transmute(date)).nil?

    direction = direction.to_sym
    interval = interval.gsub(/s$/, "").to_sym

    return unless interval.to_s.in?(TIMEPIECES)
    return unless direction.in?([:beginning, :end, :nearest])

    if direction.to_sym == :nearest
      lower = TIMEPIECES[TIMEPIECES.index(interval.to_s) - 1].to_sym
      maxes = {
        second: 60,
        minute: 60,
        hour:   24,
        day:    7,
        week:   Date.new(date.year, date.month, -1).day,
        month:  12,
      }

      direction = date.send(lower) > maxes[lower] / 2.to_f ? :end : :beginning
    end

    transmute(date).send("#{direction}_of_#{interval}")
  end

  def format(date, str)
    transmute(date)&.strftime(str.to_s)
  end
end

# [Date]::datetime-local
#   #new(Numeric:year Numeric:month Numeric:day Numeric:hour Numeric:min Numeric:sec)
#   #now
#   #ago(Numeric ["seconds" "minutes" "hours" "days" "weeks" "months" "years"])
#   #from_now(Numeric ["seconds" "minutes" "hours" "days" "weeks" "months" "years"])
#   #parse(String ["any" "future" "past"])
#   .piece(["second" "minute" "hour" "day" "week" "month" "year"])::Numeric
#   .adjust(["+", "-"], Duration|Numeric)
#   .round("TO" ["beginning" "end" "nearest"] "OF" ["minute" "hour" "day" "week" "month" "year"])
#   .format(String)::String

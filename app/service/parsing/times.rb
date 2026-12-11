module ::Parsing::Times
  module_function

  STRONG_DAY_WORDS = (Date::DAYNAMES + Date::ABBR_DAYNAMES + [:today, :tomorrow, :yesterday, :tonight])
                       .map { |w| w.to_s.downcase }.freeze
  WEAK_DAY_WORDS = %w[morning afternoon evening night].freeze
  MONTH_WORDS = (Date::MONTHNAMES + Date::ABBR_MONTHNAMES).compact.freeze

  # "(on|for) the 16th" \u2192 "June 16" (or "July 16" if the 16th has already
  # passed this month). Pre-processing it into a month/day shape lets the
  # existing month-name regex + Chronic handle it without a parallel
  # custom resolver branch. Bare "16th" (no leading "on"/"for") is left
  # alone \u2014 too noisy a hook ("the 4th of July" should stay intact, and
  # an ordinal embedded in unrelated prose shouldn't suddenly become a
  # date).
  ORDINAL_DAY_RX = /\b(?:on|for) the (\d{1,2})(?:st|nd|rd|th)?\b/i
  # The offset is optional: without one, the timestamp is in the caller's zone.
  ISO_TIMESTAMP_RX = /\b\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)?(?:Z|[+-]\d{2}:?\d{2})?/

  def extract_time(words, chronic_opts={})
    rx = ::Parsing::Regex
    drx = /\d+(?:\.\d+)?/
    # Strip quoted sections so time-like text inside quotes isn't matched
    words = words.gsub(/(?<!\S)["\u201C\u201D].*["\u201C\u201D]/m, " ").squish
    # A full timestamp already says exactly when. Left to the phrase matchers,
    # "at 2026-11-13T12:30:00" reads its year as the clock time 20:26.
    iso = words.match(/(?:\bat )?(#{ISO_TIMESTAMP_RX})/)
    return [iso[0], ::Time.zone.parse(iso[1])] if iso

    words = words.gsub(rx.words(:later), "today")
    words = resolve_ordinal_day(words)
    month_words_regex = /(?<![\w-])(?:#{MONTH_WORDS.join("|")})(?![\w-])/i
    strong_day_regex = /(?<![\w-])(?:#{STRONG_DAY_WORDS.join("|")})(?![\w-])/i
    weak_day_regex = /(?<![\w-])(?:#{WEAK_DAY_WORDS.join("|")})(?![\w-])/i
    day_words_regex = /(?<![\w-])(?:#{(STRONG_DAY_WORDS + WEAK_DAY_WORDS).join("|")})(?![\w-])/i
    noon_midnight_regex = /(?<![\w-])(?:noon|midnight)(?![\w-])/i
    time_words = [:second, :minute, :hour, :day, :week, :month, :year]
    rel_words_regex = rx.words(time_words, suffix: "s?")
    and_some = /(?: (?:and )?(?:an? )?(#{drx})?(?: ?\bhalf\b ?)?(?: (#{rel_words_regex}))?)?/
    time_words_regex = /(#{rel_words_regex})#{and_some}/
    clock_time = /(?:#{noon_midnight_regex}|\d+:?\d*(?: ?(?:am|pm))?)/
    time_str = words[/\bin (#{drx}|an?) #{time_words_regex}(?: ?(#{drx}))?/]
    time_str ||= words[/\bin (#{drx}|an?)#{and_some}(#{rel_words_regex})/]
    time_str ||= words[/(\b(?:on|next|last) )?(#{month_words_regex} \d{1,2}(\w{2})?(,? '?\d{2,4})? )?((in the )?(#{day_words_regex} ?)+ )?\b(at) #{clock_time}( (#{day_words_regex} ?)+)?/]
    time_str ||= words[/(\b(?:on|next|last) )?#{month_words_regex} \d{1,2}(\w{2})?(,? '?\d{2,4})?/]
    time_str ||= words[/(\b(?:on|next|last))(?:^| )?\d{1,2}\/\d{1,2}(\/(\d{2}|\d{4})\b)?/]
    time_str ||= words[/(\b(?:on|next|last))(?:^| )#{strong_day_regex}/]
    time_str ||= words[/(?<![\w-])(?:this|tomorrow|tonight) #{weak_day_regex}/i]
    time_str ||= words[/in the #{weak_day_regex}/]
    time_str ||= words[/(#{drx}|an?) #{time_words_regex} \b(from now|ago)\b/]
    time_str ||= words[/((next|last) )?#{strong_day_regex}(?: #{weak_day_regex})?/]

    pre_sub = time_str

    # Need to clean up a little bit for Chronic syntax
    time_str = time_str.to_s.gsub(/an? (#{time_words_regex})/, '1 \1') # an hour → 1 hour
    time_str = time_str.gsub(/^(.*?)(at \d+(?::\d+)?(?: ?(?:a|p)m)?)(.*?)$/) { |_found|
      # If two day words are found here, only 1 is moved to the front
      "#{Regexp.last_match(1)} #{Regexp.last_match(3)} #{Regexp.last_match(2)}"
    }
    time_str = time_str.gsub(/(#{drx})( #{time_words_regex})? and (?:a )?half/, '\1.5 \2') # 3 and a half hours → 3.5 hours
    time_str = time_str.to_s.gsub(/ ?\b(at|on)\b ?/, " ").squish
    [pre_sub, safe_date_parse(time_str.squish, chronic_opts)].then { |pre_text, parsed_time|
      if parsed_time.present?
        parsed_time += 12.hours if time_str.include?("morning") && parsed_time.hour == 21
      else
        m = time_str.match(/(#{drx})\s+(#{rel_words_regex})#{and_some}/)
        parsed_time = m&.to_a&.then { |_, n1, t1, n2, t2|
          interval = (n1 || 1).to_f.send(t1 || :hours)
          interval += n2.to_i.send(t2 || :minutes)
          interval = -interval if chronic_opts[:context] == :past
          Time.current + interval
        }
      end

      [pre_text, parsed_time]
    }
  end

  def safe_date_parse(timestamp, chronic_opts={})
    # Force override the context if using `in x time` or `x time ago`
    chronic_opts[:context] = :past if timestamp.match?(/\b(ago)\s*$/)
    chronic_opts[:context] ||= :future if timestamp.match?(/^\s*in\b/)
    chronic_opts[:context] ||= :future if timestamp.match?(/\b(from now)\s*$/)
    opts = chronic_opts.reverse_merge(ambiguous_time_range: 8)
    ::Chronic.time_class = ::ActiveSupport::TimeZone.new("Mountain Time (US & Canada)")
    ::Chronic.parse(timestamp, opts)&.then { |time|
      skip = timestamp.match?(/(a|p)m/) ? 24.hours : 12.hours
      time += skip while chronic_opts[:context] == :future && time < Time.current
      time -= skip while chronic_opts[:context] == :past && time > Time.current
      time
    }
  rescue StandardError => e
    ### Rescue various Chronic errors, specifically
    # -- https://github.com/mojombo/chronic/issues/415
    #   ::Chronic.parse("3 hours and 30 minutes before")
    #   → NoMethodError: undefined method `start=' for nil:NilClass
  end

  # Substitutes "(on|for) the Nth" with a concrete "Month N" so Chronic
  # has something familiar to parse. Picks the current month if N is
  # still future this month (day not yet passed); otherwise rolls forward
  # one month. Skips replacement for absurd day numbers and leaves the
  # original substring intact so downstream regexes can decide whether
  # they want it.
  def resolve_ordinal_day(text)
    text.gsub(ORDINAL_DAY_RX) do |original|
      day = Regexp.last_match(1).to_i
      next original if day < 1 || day > 31

      now = Time.current
      candidate = (Date.new(now.year, now.month, day) rescue nil)
      target = if candidate && candidate >= now.to_date
        candidate
      else
        # Next month — find the first month forward that has this day
        # (e.g. "the 30th" from Jan should land on Feb 30 → invalid, so
        # roll to March).
        cursor = now.to_date.beginning_of_month
        result = nil
        1.upto(12) do
          cursor = cursor >> 1
          result = (Date.new(cursor.year, cursor.month, day) rescue nil)
          break if result
        end
        result
      end
      target ? target.strftime("%B %-d") : original
    end
  end
end

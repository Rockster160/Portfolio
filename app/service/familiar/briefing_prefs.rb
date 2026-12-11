module Familiar
  # What a person has asked their Today briefing to carry, as one prompt they
  # write and edit.
  #
  # Each line is either one of the built-in parts by its marker (`[weather]`)
  # or their own words, which go into the briefing as an instruction. Their
  # words can carry live data with `[arcana:N]`, the marker markdown pages use:
  # the spell runs as the briefing is gathered and what it returns goes in
  # (#run). Any line can end in braces saying how often it comes up (#rules).
  #
  # Kept on `User#familiar_prefs` under `briefing`. Absent, or saved empty, is
  # DEFAULT_PROMPT: the briefing as it always was.
  module BriefingPrefs
    module_function

    KEY = "briefing".freeze

    # Each built-in part, by the marker that puts it in the prompt, with what
    # it brings (Familiar::BriefingFacts.build). The notes are the page's ⓘ and
    # what Familiar reads back.
    PARTS = {
      checked: { marker: "feeling", note: "Your answers, when a morning check-in comes before the briefing." },
      today:   { marker: "plans", note: "Today's events and reminders, with when to leave for them." },
      jobs:    { marker: "chores", note: "Chores due today." },
      weather: { marker: "weather", note: "Today's sky when it's worth a mention, and the week's forecast under the message." },
      week:    { marker: "coming up", note: "One-offs tomorrow and the day after." },
      waiting: { marker: "questions", note: "Something someone in the house asked you that's still waiting." },
      stash:   { marker: "stashed", note: "One idea you stashed and haven't come back to." },
    }.freeze

    DEFAULT_PROMPT = <<~TXT.strip.freeze
      [feeling]
      [plans]
      [chores]
      [weather]
      [coming up]
      [questions]
      [stashed] {max 1 per 3 days}
    TXT

    # Long enough for a page of their own, short enough that the seed stays a
    # prompt the model reads all of.
    PROMPT_MAX = 2000

    ARCANA_EMBED = /\[arcana:\s*(\d+)(?:\?([^\]\s]*))?\]/
    MARKER_RX = /\A\[([a-z ]+)\]\z/i
    RULES_RX  = /\s*\{([^{}]*)\}\s*\z/

    DAY_NAMES = {
      "sun" => 0, "mon" => 1, "tue" => 2, "wed" => 3, "thu" => 4, "fri" => 5, "sat" => 6
    }.freeze

    # How long a day's record of which lines went out is kept. Longer than any
    # window anybody writes, short enough that the record stays small.
    HISTORY_DAYS = 60

    def prefs(user)
      user&.familiar_prefs.to_h[KEY].to_h
    end

    def prompt(user)
      prefs(user)["prompt"].presence || DEFAULT_PROMPT
    end

    # Saved empty goes back to the default, so there's always something to
    # edit and a briefing is never asked to be about nothing.
    def save!(user, prompt:)
      text = prompt.to_s.strip.gsub(/\r\n?/, "\n")
      raise ArgumentError, "Keep it under #{PROMPT_MAX} characters" if text.length > PROMPT_MAX

      lines(text).each { |line|
        begin
          rules(line[:rules])
        rescue ArgumentError => e
          raise ArgumentError, "#{line[:raw]}: #{e.message}"
        end
      }
      text = "" if text == DEFAULT_PROMPT
      current = prefs(user)
      saved   = current.merge("prompt" => text).compact_blank
      user.update!(familiar_prefs: user.familiar_prefs.to_h.merge(KEY => saved)) if saved != current
      self.prompt(user)
    end

    # ---- reading the prompt ------------------------------------------------

    # Every non-blank line: its text without the braces, the braces' contents,
    # and the part it names when it's a marker on its own.
    def lines(text)
      text.to_s.lines.map(&:strip).compact_blank.map { |raw|
        rules = raw[RULES_RX, 1]
        body  = raw.sub(RULES_RX, "").strip
        name  = body[MARKER_RX, 1]&.downcase&.squish
        part  = PARTS.find { |_key, info| info[:marker] == name }&.first
        { raw: raw, body: body, rules: rules, part: part, key: line_key(body) }
      }
    end

    # Which line a record is about, by its words. Changing how often a line
    # comes up keeps its history; changing what it says starts a new one.
    def line_key(body)
      Digest::SHA1.hexdigest(body.to_s.downcase.squish).first(12)
    end

    # The braces at the end of a line, as terms separated by a comma and a
    # space:
    #
    #   {25%}                  a 1 in 4 chance on any briefing
    #   {max 2 per week}       at most twice in any 7 days, counting the
    #                          briefings it went out in
    #   {cron: * * 1-5}        only on days the cron matches; the time fields
    #                          of a five-field cron are ignored, since a
    #                          briefing comes when it comes
    #   {weekdays} {weekends} {mon wed fri}
    #
    # Unknown terms raise, so a typo is refused at save rather than quietly
    # ignored every morning.
    def rules(text)
      out = {}
      text.to_s.split(/,\s+/).map(&:strip).compact_blank.each { |term|
        case term.downcase
        when /\A(\d{1,3})\s*%\z/
          out[:chance] = Regexp.last_match(1).to_i.clamp(0, 100)
        when /\Amax\s+(\d+)\s+(?:per|in)\s+(\d+\s+)?(day|week)s?\z/
          count, span, unit = Regexp.last_match.captures
          days = (span.presence || 1).to_i * (unit == "week" ? 7 : 1)
          raise ArgumentError, "max needs at least 1 per at least 1 day" if count.to_i < 1 || days < 1

          out[:max] = [count.to_i, days]
        when /\Acron:\s*(.+)\z/
          out[:cron] = cron!(Regexp.last_match(1))
        when "weekdays" then out[:cron] = cron!("* * 1-5")
        when "weekends" then out[:cron] = cron!("* * 0,6")
        when /\A(?:(?:sun|mon|tue|wed|thu|fri|sat)[a-z]*\s*)+\z/
          days = term.downcase.split.map { |day| DAY_NAMES.fetch(day.first(3)) }
          out[:cron] = cron!("* * #{days.uniq.sort.join(",")}")
        else
          raise ArgumentError, "don't know #{term.inspect}; try 25%, max 1 per 3 days, weekdays, mon wed fri or cron: * * 1-5"
        end
      }
      out
    end

    # Day of month, month and day of week; a five-field cron's minute and hour
    # are dropped.
    def cron!(text)
      fields = text.split
      fields = fields.last(3) if fields.length == 5
      raise ArgumentError, "cron needs day-of-month, month and weekday" unless fields.length == 3

      line = "0 0 #{fields.join(" ")}"
      raise ArgumentError, "#{text.inspect} isn't a cron" if ::Fugit::Cron.parse(line).nil?

      line
    end

    # ---- deciding a day ----------------------------------------------------

    # The lines that go out in this briefing, in the order they were written:
    # each `{ part: }` or `{ text:, key: }`, plus what the spells asked to have
    # shown under the message.
    #
    # The stash keeps its own count, from when an idea was actually SAID
    # (Familiar::BriefingFacts.stash_due), so its `max` sets that spacing instead
    # of being counted here.
    def plan(user, now: Time.current, rng: Random)
      today   = Familiar::Day.today(user, now: now)
      history = prefs(user)["shown"].to_h
      order   = []
      show    = []
      lines(prompt(user)).each { |line|
        terms = safe_rules(line[:rules])
        next unless due?(terms, today, history[line[:key]], line[:part] == :stash, rng)

        if line[:part]
          order << { part: line[:part], key: line[:key] }
        else
          shown = render(user, line[:body])
          show.concat(shown[:show])
          order << { text: shown[:prompt], key: line[:key] } if shown[:prompt].present?
        end
      }
      { order: order, show: show }
    end

    def due?(terms, today, dates, own_count, rng)
      return false if terms[:cron] && !::Fugit::Cron.parse(terms[:cron]).match?(today.in_time_zone.beginning_of_day)
      return false if terms[:max] && !own_count && over?(terms[:max], today, dates)
      return false if terms[:chance] && rng.rand(100) >= terms[:chance]

      true
    end

    def over?((count, days), today, dates)
      from = today - (days - 1)
      Array(dates).count { |date| date_of(date)&.between?(from, today) } >= count
    end

    # A line saved before a term was understood is due on every rule it does
    # have; save! refuses new ones.
    def safe_rules(text)
      rules(text)
    rescue ArgumentError
      {}
    end

    def date_of(value)
      Date.iso8601(value.to_s)
    rescue Date::Error
      nil
    end

    # The stash's spacing, off its line's `max`: once in 3 days is 3 days, twice
    # a week is three and a half. Nil without one, which is the default.
    def stash_spacing(user)
      line = lines(prompt(user)).find { |l| l[:part] == :stash }
      max  = line && safe_rules(line[:rules])[:max]
      max && (max[1].days / max[0])
    end

    # Written when the briefing goes out, so a line's `max` counts briefings
    # it was in, never previews of the prompt.
    def stamp!(user, keys, now: Time.current)
      keys = Array(keys).compact_blank.uniq
      return if user.nil? || keys.empty?

      today   = Familiar::Day.today(user, now: now)
      cutoff  = today - HISTORY_DAYS
      shown   = prefs(user)["shown"].to_h.transform_values { |dates|
        Array(dates).select { |date| date_of(date)&.>(cutoff) }
      }
      keys.each { |key| shown[key] = (Array(shown[key]) | [today.iso8601]) }
      shown = shown.compact_blank
      user.update!(familiar_prefs: user.familiar_prefs.to_h.merge(KEY => prefs(user).merge("shown" => shown)))
    end

    # ---- their own lines ---------------------------------------------------

    # A line with every `[arcana:N]` cast and replaced, and whatever the spells
    # asked to have shown under the message.
    #
    # A spell returning a String is text in the line. A Hash gives `prompt` for
    # the line and `show` for markdown put under the reply exactly as written -
    # a chart, a table - the way the forecast table goes on. A line left with
    # nothing in it is left out.
    #
    # Only the person's own spells are cast. A marker naming anything else, or a
    # spell that fails, leaves nothing behind: one broken spell costs its own line and
    # never the briefing.
    def render(user, text)
      show = []
      out = text.to_s.gsub(ARCANA_EMBED) {
        id, query = Regexp.last_match(1), Regexp.last_match(2)
        result = run(user, id, query)
        show << result[:show] if result[:show].present?
        result[:prompt]
      }
      { prompt: out.squish, show: show }
    end

    def run(user, id, query)
      spell = user.accessible_spells.find_by(id: id)
      return {} if spell.nil?

      params = Rack::Utils.parse_nested_query(query.to_s)
      raw    = spell.execute({ briefing: true, params: params }, auth: :familiar, auth_id: user.id, invoked_scope: :briefing)
      result = raw.ctx[:return_val]
      return { prompt: text_of(result) } unless result.is_a?(::Hash)

      result = result.with_indifferent_access
      { prompt: text_of(result[:prompt] || result[:content]), show: text_of(result[:show]) }
    rescue StandardError => e
      Rails.logger.warn("[Familiar::BriefingPrefs] spell #{id} failed: #{e.class}: #{e.message}")
      {}
    end

    def text_of(value)
      case value
      when nil, false then ""
      when ::Array then value.map { |v| text_of(v) }.compact_blank.join("\n")
      else value.to_s.strip
      end
    end

    # ---- Familiar's side (the edit_briefing talent) ---------------------------

    def prompt_lines(user)
      lines(prompt(user)).pluck(:raw)
    end

    # The one line holding these words.
    def line!(user, words)
      want  = words.to_s.downcase.squish
      found = prompt_lines(user).select { |line| line.downcase.squish.include?(want) }
      raise "nothing in their briefing says #{words.inspect}" if found.empty?
      raise "more than one line says #{words.inspect}; say more of it" if found.many?

      found.first
    end
  end
end

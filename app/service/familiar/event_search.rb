module Familiar
  # One person's ActionEvents, searched with the app's own query syntax — the
  # same `query` scope the events page and Arcana's `ActionEvent.search` use, so a
  # filter that works in either of those works here too.
  #
  # `query` builds its SQL against `unscoped` (see ApplicationRecord), which
  # DROPS whatever relation it was called on. Ownership and the time window are
  # therefore re-applied after it, never before — skipping that is how a search
  # reaches another household member's log.
  module EventSearch
    module_function

    DEFAULT_DAYS = 14
    MAX_DAYS     = 730
    LIMIT        = 15

    # `names` is for callers that already know which events they want
    # (Familiar::PrintHistory), leaving `query` free to mean what the person said.
    def call(user:, query: nil, days: DEFAULT_DAYS, limit: LIMIT, names: nil)
      window = window_for(query, days)
      scope  = filtered(user, query)
      scope  = scope.where(user_id: user.id, timestamp: window..)
      scope  = scope.where(name: Array.wrap(names).map(&:to_s)) if names.present?

      {
        events: scope.order(timestamp: :desc).limit(limit).to_a,
        total:  scope.count,
        sums:   sums(scope),
        usual:  usual(scope),
      }
    end

    # What the matches WERE, counted, most often first: each event by its
    # notes, or by its name when it has none. Every drink is a `Drink` with
    # the drink in the notes, so the rows - the newest fifteen - are one
    # afternoon's worth, and the drinks somebody has every week are only
    # visible as a count across all of them.
    USUAL_LIMIT = 20

    def usual(scope)
      label = Arel.sql("COALESCE(NULLIF(TRIM(action_events.notes), ''), action_events.name)")
      counts = ::ActionEvent.where(id: scope.select(:id)).group(label).count
      counts.sort_by { |what, count| [-count, what.to_s] }.first(USUAL_LIMIT).to_h
    end

    # Every number logged on the matches, added up across ALL of them rather
    # than the rows shown. An event only counts toward a key it carries, so the
    # day's caffeine is the day's events summed on `Caffeine` - the drinks and
    # the chocolate, never the deploys. Ids and clocks are numbers nobody adds.
    SUM_VALUE_RX = '^-?[0-9]+(\.[0-9]+)?$'.freeze
    UNSUMMED_KEY_RX = /(\A|_)id\z|_time\z|\Atimestamp\z/i

    def sums(scope)
      totals = ::ActionEvent.where(id: scope.select(:id)).where(
        "jsonb_typeof(action_events.data) = 'object'",
      ).joins(
        "CROSS JOIN LATERAL jsonb_each_text(action_events.data) AS kv",
      ).where(
        "kv.value ~ ?", SUM_VALUE_RX,
      ).group("kv.key").sum("kv.value::numeric")

      totals.reject { |key, _| key.match?(UNSUMMED_KEY_RX) }.transform_values { |total|
        total.to_d == total.to_i ? total.to_i : total.to_f.round(2)
      }
    end

    # A `timestamp` term in the query means the QUERY owns the range, and `days`
    # steps out of the way.
    #
    # These used to be ANDed, and the default is fourteen. "How much Celsius did
    # I drink last month vs this one?" came back "I couldn't find any Celsius
    # entries to total up" against fifty-eight of them, because the query said
    # `timestamp>2026-07-01 timestamp<2026-08-01` and the window said nothing
    # older than two weeks. Every row was excluded by an argument the person
    # never gave and the model had no reason to raise — the talent's own
    # description says a timestamp bound is the ALTERNATIVE to widening `days`.
    #
    # An upper bound alone is the same trap from the other end: `timestamp<` a
    # month ago intersects a fourteen-day floor to nothing at all.
    TIMESTAMP_TERM_RX = /\btimestamp\s*[:<>=]/i

    def window_for(query, days)
      return MAX_DAYS.days.ago if query.to_s.match?(TIMESTAMP_TERM_RX)

      days.to_i.clamp(1, MAX_DAYS).days.ago
    end

    # `timestamp:today` is what the model reaches for, and the parser has no
    # word for it: the term produces NO SQL and vanishes, leaving a query that
    # answers a broader question than the one asked, in silence. Same failure as
    # the `:>` spelling below, and the same reason to fix it here rather than
    # hope nobody writes it.
    #
    # Resolved in the PERSON's zone, never the server's. Time.zone is UTC
    # app-wide and their day starts six hours later, so at 9pm Denver the two
    # calendars disagree about what "today" is — which is exactly when somebody
    # is most likely to be asking about it.
    RELATIVE_DAYS = { "today" => 0, "yesterday" => -1, "tomorrow" => 1 }.freeze
    RELATIVE_RX   = /(?<=timestamp)(?<op>[:<>=]{1,2})(?<word>today|yesterday|tomorrow)\b/i

    def dated(query, user)
      zone = ActiveSupport::TimeZone[user.timezone.to_s] || Time.zone
      today = Time.current.in_time_zone(zone).to_date

      query.gsub(RELATIVE_RX) { |_|
        match = Regexp.last_match
        "#{match[:op]}#{(today + RELATIVE_DAYS.fetch(match[:word].downcase)).iso8601}"
      }
    end

    # A comparison is written `timestamp>2026-07-01`, but `timestamp:>2026-07-01`
    # is what anyone reaching for it types first — and the parser reads that as
    # a single `:>` operator, which matches nothing it knows and gets DROPPED.
    # The query then runs unbounded and answers a question nobody asked, in
    # silence. Cheaper to accept both spellings than to catch it downstream.
    COLON_COMPARISON_RX = /:(?=[<>=])/

    # Anything the person could type into the events page. A query the parser
    # chokes on falls back to a plain contains-match rather than failing the
    # turn: the model writes these, and a stray bracket shouldn't cost them the
    # lookup.
    def filtered(user, query)
      q = dated(query.to_s.strip.gsub(COLON_COMPARISON_RX, ""), user)
      return user.action_events if q.blank?

      user.action_events.query(q)
    rescue StandardError => e
      Rails.logger.warn("[Familiar::EventSearch] unparseable query #{q.inspect}: #{e.class}: #{e.message}")
      user.action_events.search(q)
    end

    # One line per hit. The id leads because it's what edit_event and
    # delete_event take, and acting on what turned up is the point of looking.
    def rows(events, user)
      events.map { |event| row(event, user) }
    end

    def row(event, user)
      notes = event.notes.to_s.strip
      named = notes.present? ? "#{event.name} (#{notes.truncate(40)})" : event.name.to_s
      data  = data_phrase(event)
      [
        "##{event.id}",
        named,
        when_phrase(event.timestamp, user),
        data.presence,
      ].compact.join(" · ")
    end

    # The numbers logged WITH an event ("Caffeine 200, Calories 10"), which is
    # what a "how much caffeine today" sums. Only short scalar values: travel
    # coordinates, deploy messages and shas are structure, not something
    # anyone totals, and would bury the row.
    DATA_VALUE_MAX = 24

    def data_phrase(event)
      data = event.data
      return "" unless data.is_a?(Hash)

      data.filter_map { |key, value|
        parts = breakdown(value)
        next "#{key}: #{parts}" if parts
        next "#{key}: #{value.join(", ")}" if short_words?(value)
        next if value.is_a?(Hash) || value.is_a?(Array)
        next if value.to_s.strip.blank? || value.to_s.length > DATA_VALUE_MAX

        "#{key} #{value}"
      }.join(", ")
    end

    # A small set of named whole numbers, like a meal's Items with each one's
    # calories, is what an edit to that meal has to send back whole, so it
    # is shown in brackets after its key. Coordinates are fractions, and stay
    # out.
    BREAKDOWN_MAX = 8

    def breakdown(value)
      return unless value.is_a?(Hash) && value.any? && value.length <= BREAKDOWN_MAX
      return unless value.values.all? { |amount| amount.is_a?(Integer) || amount.to_s.match?(/\A\d+\z/) }

      "(#{value.map { |item, amount| "#{item} #{amount}" }.join(", ")})"
    end

    # A few short words, like a game's winners or a shower's actions, read as
    # a list after their key.
    def short_words?(value)
      return false unless value.is_a?(Array) && value.any? && value.length <= BREAKDOWN_MAX

      value.all? { |word| word.is_a?(String) && word.present? && word.length <= DATA_VALUE_MAX }
    end

    def when_phrase(time, user)
      "#{time.in_time_zone(user.timezone).strftime("%a %-m/%-d")} #{Familiar::Clock.at(time, zone: user.timezone)}"
    end
  end
end

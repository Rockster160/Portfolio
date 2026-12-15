class ChartBuilder
  # Validated categorical palette (dark surface #161B22): worst adjacent CVD
  # ΔE 8.4, normal-vision ΔE 19.3, all >= 3:1 contrast. See the dataviz skill.
  PALETTE = %w[#3987e5 #008300 #d55181 #c98500 #199e70 #d95926 #9085e9 #e66767].freeze
  # Sign split reads as polarity: charges (positive) warm/red, deposits (negative) cool/blue.
  POSITIVE_COLOR = "#e66767".freeze
  NEGATIVE_COLOR = "#3987e5".freeze

  # A reading in the shape the event code paths read: `timestamp` for where
  # it starts, `until` for how long it holds, and `name` the key's label so a
  # prefix splits into one series per key. `seen` is the last report of it,
  # which a key's latest row holds past, up to now.
  ReadingPoint = ::Struct.new(
    :id,
    :timestamp,
    :until,
    :seen,
    :value,
    :name,
    :kind,
    :key,
    keyword_init: true,
  ) do
    def notes = ""
    def data = {}
    def flag? = kind == :boolean
  end

  # A bucket of an hour over more than this many days is too many to draw, and
  # falls back to days.
  HOURLY_LIMIT = 31.days

  def initialize(
    chart,
    start_at: nil,
    end_at: nil,
    from_ms: nil,
    to_ms: nil,
    bucket: nil,
    range: nil
  )
    @chart = chart
    @override_start = start_at
    @override_end = end_at
    @override_from = from_ms
    @override_to = to_ms
    @override_bucket = bucket.presence&.to_sym
    @override_range = range.presence
  end

  def call
    @chart.user.timezone {
      all_defs = series_defs
      flags = outlines(all_defs)
      defs = all_defs - flags.values
      edges = shade_edges(defs)
      datasets = defs.map.with_index { |sdef, idx|
        band = band?(sdef)
        flag = flags[sdef]
        {
          label:   sdef[:label],
          data:    flagged_data(series_data(sdef, band), flag),
          band:    (true if band),
          spans:   (band_spans(sdef) if band),
          edge:    (true if edges.include?(sdef)),
          latest:  (latest(sdef) unless band),
          flagged: (true if flag && latest(flag).to_f.positive?),
          # User-defined color for this series wins, then a semantic color (sign),
          # then the validated categorical palette.
          color: @chart.color_for(sdef[:label]).presence || sdef[:color] || PALETTE[idx % PALETTE.size],
          # Stack group: an explicit [group] wins; otherwise negated (burn) series
          # share one bar and positive another. Distinct groups render side by side.
          stack: (sdef[:group].presence || (sdef[:negate] ? "neg" : "pos")),
        }.compact
      }

      {
        labels:         (bucket == :none ? nil : labels),
        datasets:       datasets,
        time_axis:      bucket == :none,
        chart_type:     @chart.chart_type,
        unit:           @chart.unit,
        break_outliers: @chart.break_outliers,
        zero_based:     @chart.zero_based,
        y_min:          @chart.y_min,
        y_max:          @chart.y_max,
        readings:       @chart.readings?,
        areas:          areas(defs, datasets),
        metric:         @chart.metric,
        bucket:         bucket,
        range_label:    range_label,
        window:         window_bounds,
        markers:        markers,
        buckets_ms:     buckets_ms,
        stats:          stats(defs, edges),
      }
    }
  rescue ActiveRecord::StatementInvalid
    {
      labels:     [],
      datasets:   [],
      time_axis:  false,
      chart_type: @chart.chart_type,
      unit:       @chart.unit,
      stats:      {},
      error:      "Invalid query syntax",
    }
  end

  private

  def bucket
    @bucket ||= (
      chosen = @override_bucket || @chart.bucket
      chosen == :hour && too_long_for_hours? ? :day : chosen
    )
  end

  def too_long_for_hours?
    span = range || full_span
    span.nil? || span.last - span.first > HOURLY_LIMIT
  end

  def load(query)
    @chart.readings? ? load_readings(query) : load_events(query)
  end

  # Events matching one breaker query. For :gap we need full history (so a gap
  # straddling the range start is still accurate) and filter afterward; otherwise
  # we limit in SQL. Memoized per query string so multi-query charts don't reload.
  # Markers always read here, whatever the chart plots.
  def load_events(query)
    @loaded ||= {}
    @loaded[query] ||= (
      scope = @chart.user.action_events
      scope = scope.query(query) if query.present?
      # `query` drops the relation scope, so re-apply user filtering (see #pullups).
      scope = scope.where(user: @chart.user).order(:timestamp)
      scope = scope.where(timestamp: range) if range && @chart.metric != :gap
      scope.to_a
    )
  end

  # Rows at a key, or at every key under a prefix, whose span touches the
  # range. A row held since before the range began still belongs in it, and a
  # key's latest row holds to now: a source that only reports a change has
  # said nothing new since.
  #
  # `key = Value` asks whether the key says that value (or any of a comma
  # list), so a state like a charger's plots as yes/no.
  def load_readings(query)
    @loaded ||= {}
    @loaded[[:readings, query]] ||= (
      prefix, wanted = query.to_s.split("=", 2).map(&:strip)
      wanted = wanted&.split(",")&.map(&:strip)
      keys = ::ReadingKey.where(user: @chart.user).under(prefix)
      scope = ::Reading.where(reading_key: keys).includes(:reading_key).chronological
      scope = held_in_range(scope, keys) if range
      scope.filter_map { |reading| reading_point(reading, prefix, wanted) }
    )
  end

  def reading_point(reading, prefix, wanted)
    value = (wanted ? matched(reading, wanted) : reading.plotted)
    return if value.nil?

    reading_key = reading.reading_key
    latest = reading_key.open_reading_id == reading.id
    ReadingPoint.new(
      id:        reading.id,
      timestamp: reading.recorded_at,
      until:     (latest ? [reading.last_seen_at, ::Time.current].max : reading.last_seen_at),
      seen:      reading.last_seen_at,
      value:     value,
      name:      reading_key.name.presence || self.class.key_label(reading.key, prefix),
      kind:      (wanted ? :boolean : reading_key.kind.to_sym),
      key:       reading.key,
    )
  end

  def matched(reading, wanted)
    wanted.include?(reading.value.to_s) ? 1.0 : 0.0
  end

  # Rows touching the range, and each key's latest row from before it,
  # however long ago it was last reported, since it still holds.
  def held_in_range(scope, keys)
    latest = scope.where(id: keys.select(:open_reading_id)).where(recorded_at: ..range.last)
    scope.overlapping(range).or(latest)
  end

  # An unnamed key in a legend, said as what tells it apart from the rest of the
  # chart: under `tesla.tire_pressure`, `tesla.tire_pressure.front_left` is
  # "Front left". A chart of one key falls back to that key's last word.
  def self.key_label(key, prefix)
    prefix = prefix.to_s.strip.delete_suffix(".")
    rest = key.to_s.delete_prefix("#{prefix}.")
    rest = key.to_s.split(".").last if rest == key.to_s
    rest.tr("._", "  ").squish.capitalize
  end

  # Every matched event (union across queries), for full-span and header stats.
  def all_events
    @all_events ||= (
      if @chart.queries.present?
        @chart.queries.flat_map { |q| q[:query] ? load(q[:query]) : [] }.uniq(&:id)
      else
        load(@chart.query)
      end
    )
  end

  def in_range_events
    @in_range_events ||= all_events.select { |evt| in_range?(evt.timestamp) || spans_range?(evt) }
  end

  # Splits the matched events into one definition per dataset.
  def series_defs
    # Explicit multi-query charts: each query is its own series (X vs Z as lines).
    if @chart.queries.present?
      return @chart.queries.map { |q|
        {
          label:  q[:label],
          events: (q[:query] ? load(q[:query]) : []),
          negate: q[:negate],
          daily:  q[:daily],
          group:  q[:group],
        }
      }
    end

    case @chart.series_by
    when :name
      all_events.group_by(&:name).map { |name, evts| { label: name, events: evts } }
    when :notes
      # One series per distinct notes value (e.g. a line per note across all Z events).
      grouped = all_events.group_by { |evt| evt.notes.to_s.strip }
      grouped.map { |note, evts| { label: note.presence || "(no notes)", events: evts } }
    when :data_keys
      keys = all_events.flat_map { |evt| evt.data.is_a?(Hash) ? evt.data.keys : [] }.uniq
      # Only the events that carry the key: one that left it out didn't
      # answer it, and reading that as a zero would drag every average down.
      keys.map { |key|
        { label: key, events: all_events.select { |evt| evt.data.is_a?(Hash) && evt.data.key?(key) }, data_key: key }
      }
    when :data_value
      series_by_data_value
    when :sign
      # Plot magnitudes (abs) so the two arms sit on one shared axis and their
      # heights compare directly — never a second/mirrored y-axis.
      # Colour tracks the source, not the orientation: inverting swaps which arm
      # is "positive", so swap the colours with it and charges stay warm/red.
      up, down = (
        @chart.invert_sign ? [NEGATIVE_COLOR, POSITIVE_COLOR] : [POSITIVE_COLOR, NEGATIVE_COLOR]
      )
      [
        { label: "Positive", events: all_events.select { |evt| value_for(evt) >= 0 }, color: up, abs: true },
        { label: "Negative", events: all_events.select { |evt| value_for(evt).negative? }, color: down, abs: true },
      ]
    else
      [{ label: @chart.name, events: all_events }]
    end
  end

  # One series per distinct value of `series_key` — a category, a source, a
  # status. Ordered biggest-first so the leading (validated) palette colors land
  # on the series that dominate the chart rather than on whichever value
  # happened to appear first; per-label overrides in `colors` still win.
  def series_by_data_value
    key = @chart.series_key
    return [{ label: @chart.name, events: all_events }] if key.blank?

    grouped = all_events.group_by { |evt| evt.data.is_a?(Hash) ? evt.data[key].to_s : "" }
    ordered = grouped.sort_by { |_, evts| -evts.sum { |evt| value_for(evt).abs } }
    taken = @chart.colors.values.map { |hex| hex.to_s.downcase }
    ordered.map { |value, evts|
      # A series_key splits on a stored label — a category, a source, a status.
      # Those are storage identifiers ("eat out", "pay check"), and a legend is
      # not where storage identifiers belong. Color still resolves, because
      # `color_for` matches on a normalized form rather than the exact string.
      label = value.presence&.titleize || "(none)"
      # Money in and money out get their own stack, so they stand side by side
      # instead of one column crossing zero — where the two halves can only be
      # compared by carrying your eye across the axis, and neither reads as a
      # whole. Magnitudes, so both grow upward on the one shared scale (never a
      # second or mirrored y-axis). A set of series that all point the same way
      # lands in a single group and stacks exactly as before.
      {
        label:  label,
        events: evts,
        color:  auto_color(label, taken),
        group:  (evts.sum { |evt| value_for(evt) }.negative? ? "out" : "in"),
        abs:    true,
      }
    }
  end

  # Colour for a value-split series the chart has no explicit override for.
  #
  # Derived from the LABEL, never the position. These series are ordered by
  # magnitude, so a position-based colour would hand two categories each other's
  # colour the moment one overtook the other, and the chart would appear to change
  # meaning between date ranges. CRC32 rather than String#hash, which is seeded per
  # process and so would differ between web workers.
  #
  # Only draws from palette entries the chart hasn't already spent on an override —
  # otherwise a newly added category lands on a colour another series is already
  # wearing, which is exactly the case where nobody has told it what to use.
  def auto_color(label, taken)
    free = PALETTE - taken
    return free[::Zlib.crc32(label.to_s) % free.size] if free.any?

    generated_color(label)
  end

  # Overflow once every palette colour is spoken for, so a chart can carry more
  # categories than the palette has entries. A hue spun off the label at fixed
  # saturation/lightness, so it still reads against the dark surface rather than
  # coming out near-black or washed out.
  def generated_color(label)
    hue = (::Zlib.crc32("#{label}-overflow") % 360) / 360.0
    chroma = (1 - ((2 * 0.62) - 1).abs) * 0.55
    second = chroma * (1 - (((hue * 6) % 2) - 1).abs)
    base = 0.62 - (chroma / 2)

    triple = (
      case (hue * 6).floor % 6
      when 0 then [chroma, second, 0]
      when 1 then [second, chroma, 0]
      when 2 then [0, chroma, second]
      when 3 then [0, second, chroma]
      when 4 then [second, 0, chroma]
      else [chroma, 0, second]
      end
    )
    red, green, blue = triple.map { |part| ((part + base) * 255).round }
    format("#%<red>02x%<green>02x%<blue>02x", red: red, green: green, blue: blue)
  end

  # The number a single event contributes. `data_key` (from a data_keys series)
  # overrides the chart's configured value_source.
  def value_for(event, data_key=nil)
    key = data_key || (@chart.value_source == :data ? @chart.data_key : nil)

    raw = (
      if event.is_a?(ReadingPoint)
        event.value
      elsif key.present?
        event.data.is_a?(Hash) ? event.data[key].to_f : 0.0
      elsif @chart.value_source == :notes
        event.notes.to_f
      else
        1.0
      end
    )

    # Inverting is the single point where polarity flips — everything downstream
    # (sign split, magnitudes, stats) reads through here. Zero is left alone so
    # empty buckets don't render as "-0".
    @chart.invert_sign && !raw.zero? ? -raw : raw
  end

  def series_data(sdef, band)
    return [] if band
    return bucket_data(sdef) unless bucket == :none

    point_data(sdef)
  end

  # --- Bands: a yes/no reading on a time axis ---

  # A series made only of yes/no readings (charging, a door open) draws as the
  # stretches it was true, shaded behind the lines, rather than a line hopping
  # between 0 and 1 that would flatten against anything else on the chart.
  # Bucketed charts keep the number, where an average is the share of the
  # bucket it was true.
  def band?(sdef)
    return false unless @chart.readings? && bucket == :none

    sdef[:events].present? && sdef[:events].all?(&:flag?)
  end

  # Epoch-ms [from, to] pairs, clipped to the range. A true row holds until the
  # row after it says otherwise, since a report only comes when something
  # changes; the last one holds until it was last confirmed. True rows back to
  # back (a charger starting, then charging) are one span.
  def band_spans(sdef)
    points = sdef[:events].sort_by(&:timestamp)
    spans = points.each_with_index.filter_map { |point, idx|
      next unless point.value.positive?

      from = [point.timestamp, range&.first].compact.max
      to = [points[idx + 1]&.timestamp || point.until, range&.last].compact.min
      next if to <= from

      [from.to_i * 1000, to.to_i * 1000]
    }
    spans.each_with_object([]) { |span, joined|
      if joined.any? && span.first <= joined.last.last
        joined.last[1] = [joined.last.last, span.last].max
      else
        joined << span
      end
    }
  end

  # --- Shades: the area between two series, like a thermostat's low and high ---

  def shade_pairs(defs)
    @shade_pairs ||= (
      by_label = defs.index_by { |sdef| ::CustomChart.normalize_label(sdef[:label]) }
      @chart.shades.filter_map { |shade|
        low = by_label[::CustomChart.normalize_label(shade[:low])]
        high = by_label[::CustomChart.normalize_label(shade[:high])]
        [shade, low, high] if low && high
      }
    )
  end

  # The series a shade is drawn between, which draw as its edges.
  def shade_edges(defs)
    shade_pairs(defs).flat_map { |_shade, low, high| [low, high] }
  end

  def areas(defs, datasets)
    shade_pairs(defs).map { |shade, low, high|
      edge = datasets.find { |dataset| dataset[:label] == low[:label] }
      {
        label:  shade[:label],
        low:    low[:label],
        high:   high[:label],
        color:  @chart.color_for(shade[:label]).presence || edge[:color],
        latest: [latest(low), latest(high)],
        # On a time axis the client fills these; bucketed lines share their
        # buckets, so the client fills between the two lines themselves.
        steps:  (area_steps(low, high) if @chart.readings? && bucket == :none),
      }.compact
    }
  end

  # Epoch-ms [from, to, low, high] for every stretch both edges held a value,
  # clipped to the range.
  def area_steps(low, high)
    held(low).flat_map { |bottom_from, bottom_to, bottom|
      held(high).filter_map { |top_from, top_to, top|
        from = [bottom_from, top_from, range&.first].compact.max
        to = [bottom_to, top_to, range&.last].compact.min
        next if to <= from

        [from.to_i * 1000, to.to_i * 1000, bottom, top]
      }
    }
  end

  # [from, to, value] for each row of a series. Like a band, a value holds
  # until the row after it, since a report only comes when something changes;
  # the last one holds until it was last confirmed.
  def held(sdef)
    points = sdef[:events].sort_by(&:timestamp)
    points.each_with_index.map { |point, idx|
      to = points[idx + 1]&.timestamp || point.until
      [point.timestamp, to, signed(value_for(point), sdef)]
    }
  end

  # A reading's value now, or at the end of the range, for the legend.
  def latest(sdef)
    return unless @chart.readings?

    point = shown(sdef[:events]).max_by(&:timestamp)
    point && signed(value_for(point), sdef)
  end

  def shown(events)
    events.select { |evt| in_range?(evt.timestamp) || spans_range?(evt) }
  end

  # --- Point mode (bucket == :none): one mark per event, time x-axis ---

  def point_data(sdef)
    return [] if sdef[:daily] # synthetic daily series is bucket-only
    return reading_point_data(sdef) if @chart.readings?

    if @chart.metric == :gap
      gap_deltas(sdef[:events]).filter_map { |time, days|
        next unless in_range?(time)

        { x: time.to_i * 1000, y: signed(days, sdef) }
      }
    else
      sdef[:events].filter_map { |evt|
        next unless in_range?(evt.timestamp)

        value = value_for(evt, sdef[:data_key])
        { x: evt.timestamp.to_i * 1000, y: signed(sdef[:abs] ? value.abs : value, sdef) }
      }
    end
  end

  # A row is a value held from `timestamp` to `until`, so it draws as a flat
  # run between the two rather than a single dot, clipped to the range. The
  # stretch a latest row holds past its last report ends on a `held` point.
  def reading_point_data(sdef)
    sdef[:events].flat_map { |point|
      from = [point.timestamp, range&.first].compact.max
      to = [point.until, range&.last].compact.min
      next [] if to < from

      value = signed(value_for(point), sdef)
      seen = point.seen.clamp(from, to)
      ends = [from, seen].uniq.map { |time| { x: time.to_i * 1000, y: value } }
      ends << { x: to.to_i * 1000, y: value, held: true } if to > seen
      ends
    }
  end

  # --- Outlines: a yes/no series marking its own line rather than shading ---

  # The yes/no series that mark a line instead of shading, keyed by that line.
  # A chart that names which series shade sends every other one to the line
  # beside it, the one whose key shares its parent: `device.mac.charging`
  # marks `device.mac.battery`. One with no such line is keyed by itself, so
  # it isn't drawn at all.
  def outlines(defs)
    return {} unless @chart.readings? && @chart.bands.present?

    flags = defs.select { |sdef| band?(sdef) && !@chart.band_label?(sdef[:label]) }
    lines = defs - flags
    flags.each_with_object({}) { |flag, marked|
      parent = series_parent(flag)
      line = lines.find { |sdef| parent && !marked.key?(sdef) && series_parent(sdef) == parent }
      marked[line || flag] = flag
    }
  end

  def series_parent(sdef)
    keys = sdef[:events].map(&:key).uniq
    keys.first&.rpartition(".")&.first if keys.one?
  end

  # A line's points while its flag was true, ringed by the client.
  def flagged_data(data, flag)
    return data if flag.nil?

    spans = band_spans(flag)
    data.map { |point|
      next point unless point.is_a?(::Hash)

      spans.any? { |from, to| point[:x].between?(from, to) } ? point.merge(flag: true) : point
    }
  end

  # --- Bucket mode: aggregate into dense date buckets, category x-axis ---

  def bucket_data(sdef)
    # Synthetic flat series (e.g. RMR): N per day, summed over each bucket's days.
    return bucket_starts.map { |start| signed(sdef[:daily] * days_in_bucket(start), sdef) } if sdef[:daily]

    if @chart.metric == :gap
      grouped = gap_deltas(sdef[:events]).group_by { |time, _days| bucket_key(time) }
      bucket_starts.map { |start|
        deltas = grouped[start]
        next nil if deltas.blank?

        signed((deltas.sum { |_time, days| days } / deltas.length.to_f).round(1), sdef)
      }
    else
      grouped = (
        if @chart.readings? && @chart.metric == :count && sdef[:events].all?(&:flag?)
          turned_on(sdef[:events]).group_by { |point| bucket_key(point.timestamp) }
        elsif @chart.readings?
          readings_by_bucket(sdef[:events])
        else
          sdef[:events].group_by { |evt| bucket_key(evt.timestamp) }
        end
      )
      bucket_starts.map { |start| signed(aggregate(grouped[start] || [], sdef), sdef) }
    end
  end

  # A row counts in every bucket its span reaches, so a tire pressure held all
  # week shows on every day of it rather than only the day it was first seen.
  def readings_by_bucket(points)
    points.each_with_object(::Hash.new { |hash, key| hash[key] = [] }) { |point, grouped|
      from = [point.timestamp, range&.first].compact.max
      to = [point.until, range&.last].compact.min
      next if to < from

      current = bucket_key(from)
      while current <= to
        grouped[current] << point
        current = advance(current)
      end
    }
  end

  # Counting a yes/no series counts the times it turned on, in the bucket it
  # turned on in, rather than every row and every day a row reaches. True rows
  # back to back (a charger starting, then charging) are one time.
  def turned_on(points)
    was_on = false
    points.sort_by(&:timestamp).select { |point|
      on = point.value.positive?
      (on && !was_on).tap { was_on = on }
    }
  end

  # Negates a series value when the series is marked burn (leading "-").
  def signed(value, sdef)
    return value if value.nil?

    sdef[:negate] ? -value : value
  end

  def days_in_bucket(start)
    case bucket
    when :hour  then 1 / 24.0
    when :day   then 1
    when :week  then 7
    when :month then Time.days_in_month(start.month, start.year)
    when :year  then (Date.gregorian_leap?(start.year) ? 366 : 365)
    else 1
    end
  end

  def aggregate(events, sdef)
    key = sdef[:data_key]
    values = events.map { |evt| value_for(evt, key) }

    case @chart.metric
    when :count then events.length
    when :sum   then values.sum.round(2)
    when :avg   then values.empty? ? nil : (values.sum / values.length.to_f).round(2)
    when :min   then values.min
    when :max   then values.max
    end.then { |result|
      # Sign series plot magnitudes so both arms compare on one axis.
      result = result.abs if result && sdef[:abs]
      # Empty buckets read as 0 for additive metrics, as a line-gap otherwise.
      result || (@chart.metric.in?(%i[sum count]) ? 0 : nil)
    }
  end

  # Consecutive [time, days-since-previous] pairs over the full series history.
  def gap_deltas(events)
    events.sort_by(&:timestamp).each_cons(2).map { |prev, curr|
      [curr.timestamp, ((curr.timestamp - prev.timestamp) / 1.day).round(1)]
    }
  end

  # Events matching the marker query — drawn as vertical reference lines (e.g. every
  # K event) with name/notes/date carried through for the hover tooltip.
  def markers
    return [] if @chart.marker_query.blank?

    load_events(@chart.marker_query).filter_map { |evt|
      next unless in_range?(evt.timestamp)

      {
        ts:    evt.timestamp.to_i * 1000,
        name:  evt.name,
        notes: evt.notes.to_s,
        date:  evt.timestamp.strftime("%b %-d, %Y %-l:%M %p"),
        # By event name, so periods and meltdowns on one chart are told apart.
        color: @chart.color_for(evt.name),
      }.compact
    }
  end

  # Bucket-start epochs, so the client can place a marker into its bucket on a
  # category axis. Nil in point mode (the time axis places markers directly).
  def buckets_ms
    return nil if bucket == :none

    bucket_starts.map { |start| start.to_i * 1000 }
  end

  # --- Buckets / range ---

  def bucket_key(time)
    time.public_send("beginning_of_#{bucket}")
  end

  def labels
    @labels ||= bucket_starts.map { |start| label_for(start) }
  end

  def bucket_starts
    @bucket_starts ||= build_bucket_starts
  end

  def build_bucket_starts
    span = range || full_span
    return [] if span.nil?

    start = span.first.public_send("beginning_of_#{bucket}")
    stop = span.last.public_send("beginning_of_#{bucket}")
    [].tap { |starts|
      current = start
      while current <= stop
        starts << current
        current = advance(current)
      end
    }
  end

  def advance(time)
    case bucket
    when :hour then time + 1.hour
    when :day  then time + 1.day
    when :week then time + 1.week
    when :month then time.next_month
    when :year  then time.next_year
    end
  end

  def label_for(time)
    case bucket
    when :hour then time.strftime(hours_only? ? "%-l%P" : "%-m/%-d %-l%P")
    when :day, :week then time.strftime("%-m/%-d/%y")
    when :month then time.strftime("%b %Y")
    when :year  then time.strftime("%Y")
    end
  end

  def range
    @range ||= resolve_range
  end

  def hours_only?
    span = range || full_span
    span.present? && span.last - span.first <= 1.day
  end

  def resolve_range
    if @override_from.present? && @override_to.present?
      return (Time.zone.at(@override_from.to_i / 1000)..Time.zone.at(@override_to.to_i / 1000))
    end
    if @override_start.present? && @override_end.present?
      return (parse_time(@override_start).beginning_of_day..parse_time(@override_end).end_of_day)
    end

    now = Time.current
    case (@override_range || @chart.range).to_s
    when "all" then nil
    when "ytd" then now.beginning_of_year..now.end_of_day
    # Rolling, so a day's view at 2am still shows the day before it.
    when /\A(\d+)day\z/ then (now - Regexp.last_match(1).to_i.days)..now
    when /\A(\d+)mo\z/ then ((now - Regexp.last_match(1).to_i.months).beginning_of_day..now.end_of_day)
    when /\A(\d+)w(?:k)?\z/ then ((now - Regexp.last_match(1).to_i.weeks).beginning_of_day..now.end_of_day)
    when /\A(\d+)d\z/ then ((now - Regexp.last_match(1).to_i.days).beginning_of_day..now.end_of_day)
    else (now - 12.months).beginning_of_day..now.end_of_day
    end
  end

  # Earliest..latest matched event, used when range is "all".
  def full_span
    times = all_events.map(&:timestamp)
    return nil if times.empty?

    times.min..times.max
  end

  def in_range?(time)
    range.nil? || range.cover?(time)
  end

  def spans_range?(evt)
    return false unless evt.is_a?(ReadingPoint) && range.present?

    evt.timestamp < range.first && evt.until >= range.first
  end

  # The resolved window in epoch ms, so the client can shift prev/next by exactly
  # one span without re-deriving the range presets.
  def window_bounds
    span = range || full_span
    return nil if span.nil?

    { start: span.first.to_i * 1000, end: span.last.to_i * 1000 }
  end

  def range_label
    span = range || full_span
    return "All time" if range.nil? && span.nil?
    return "All time" if range.nil?

    "#{span.first.strftime("%b %-d, %Y")} – #{span.last.strftime("%b %-d, %Y")}"
  end

  def parse_time(value)
    Time.zone.parse(value.to_s)
  rescue ArgumentError, TypeError
    Time.current
  end

  # Header tiles. `total`/`average` use the primary configured value; `count` is
  # always the number of matched events in range. Readings add their low and
  # high, since a total of held values means nothing.
  def stats(defs, edges)
    events = (@chart.readings? ? measured_points(defs, edges) : in_range_events)
    return { count: 0, total: 0, average: 0 } if events.empty?

    values = events.map { |evt| value_for(evt) }
    {
      count:   events.length,
      total:   values.sum.round(2),
      average: (values.sum / values.length.to_f).round(2),
      low:     (values.min if @chart.readings?),
      high:    (values.max if @chart.readings?),
    }.compact
  end

  # The readings a person would call the measurement: not a charging flag
  # beside a battery level, which would pull it toward 0 and 1, and not the
  # targets a shade is drawn between, unless there is nothing else.
  def measured_points(defs, edges)
    points = shown(defs.flat_map { |sdef| sdef[:events] }).uniq(&:id).reject(&:flag?)
    plain = shown((defs - edges).flat_map { |sdef| sdef[:events] }).uniq(&:id).reject(&:flag?)
    plain.presence || points.presence || in_range_events
  end
end

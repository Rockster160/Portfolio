module Readings
  # A value refused before anything was written: a malformed key, or a value
  # of the wrong kind for its key. The message is what the writer reads.
  class Invalid < ::ArgumentError; end

  # Stores one value at one key at one time, through the key's rule. Nothing
  # else: what is worth recording, and under which key, is the writer's call.
  #
  # A value the rule calls "the same" extends the open row (`last_seen_at`,
  # `count`) instead of adding one, so a car parked all night is one row
  # spanning the night rather than five hundred identical ones.
  class Record
    NUMBER_RX = /\A-?\d+(\.\d+)?\z/
    KEY_HELP = (
      "Key must be lowercase words joined by dots, like tesla.tire_pressure.front_left"
    ).freeze

    Result = ::Struct.new(:reading, :extended, keyword_init: true)

    def self.call(user, key, value, at: nil, writer: nil)
      new(user, key, value, at: at, writer: writer).call
    end

    def initialize(user, key, value, at: nil, writer: nil)
      @user = user
      @key = key.to_s.strip
      @raw = value
      @at = at || ::Time.current
      @writer = writer
    end

    def call
      raise Invalid, KEY_HELP unless ::ReadingKey.valid_key?(@key)
      return nil if missing?(@raw)

      kind, value = normalize(@raw)
      reading_key = find_or_create_key(kind)
      unless reading_key.kind.to_sym == kind
        raise Invalid, "#{@key} holds #{reading_key.kind} values, not #{@raw.inspect}"
      end

      reading_key.with_lock { write(reading_key, value) }
    end

    private

    # A value the rule rules out is dropped, and a spike is held back until a
    # later report agrees with it. Everything else goes through as it came.
    def write(reading_key, value)
      rule = reading_key.rule
      return nil if rule&.outside?(value, reading_key.kind)
      return store(reading_key, value, @at) if rule.nil? || !spikes?(reading_key, rule)

      pending = reading_key.pending
      reading_key.update!(pending: nil) if pending
      held = pending && pending["value"].to_f
      if held && !rule.spike?(held, value, reading_key.kind)
        # Two reports in a row say it: the jump was real, from when it began.
        store(reading_key, held, ::Time.zone.parse(pending["at"]))
      elsif rule.spike?(reading_key.open_reading.value, value, reading_key.kind)
        reading_key.update!(pending: { value: value, at: @at.iso8601(6) })
        return nil
      end

      store(reading_key, value, @at)
    end

    # Spikes are judged against the open row, and only for reports that move
    # it forward; a late or backfilled value is stored as it is.
    def spikes?(reading_key, rule)
      open = reading_key.open_reading
      rule.spike.present? && open.present? && @at >= open.last_seen_at
    end

    def store(reading_key, value, at)
      open = reading_key.open_reading
      rule = reading_key.rule
      same = open.present? && rule.present? && rule.same?(open, value, reading_key.kind)

      result = (
        if same && at.between?(open.recorded_at, open.last_seen_at)
          # Inside the span and saying the same thing: a source re-announcing a
          # sample it already sent, still stamped with that sample's time. The
          # row already holds it, so counting it again would only inflate
          # `count`.
          Result.new(reading: open, extended: true)
        elsif open.nil? || at >= open.last_seen_at
          same ? extend!(open, at) : open!(reading_key, value, at)
        else
          # Older than the open row, or a different value inside its span. Kept
          # as a row of its own so a late or backfilled value can't rewrite a
          # span already recorded.
          Result.new(reading: insert(reading_key, value, at), extended: false)
        end
      )

      reading_key.update!(writer: @writer, written_at: ::Time.current) if @writer
      result
    end

    def extend!(open, at)
      open.update!(last_seen_at: at, count: open.count + 1)
      Result.new(reading: open, extended: true)
    end

    def open!(reading_key, value, at)
      reading = insert(reading_key, value, at)
      reading_key.update!(open_reading: reading)
      Result.new(reading: reading, extended: false)
    end

    def insert(reading_key, value, at)
      columns = (
        case reading_key.kind.to_sym
        when :number then { number: value }
        when :boolean then { number: (value ? 1 : 0) }
        when :state then { text: value }
        when :point then { lat: value[0], lng: value[1] }
        end
      )
      reading_key.readings.create!(**columns, recorded_at: at, last_seen_at: at)
    end

    # Two writers can reach a new key at once; the loser finds the winner's row.
    def find_or_create_key(kind)
      existing = ::ReadingKey.find_by(user: @user, key: @key)
      existing || ::ReadingKey.create!(user: @user, key: @key, kind: kind)
    rescue ::ActiveRecord::RecordNotUnique, ::ActiveRecord::RecordInvalid
      ::ReadingKey.find_by!(user: @user, key: @key)
    end

    # Nothing to record: a source that didn't report a field this time, or a
    # section that came through empty, or a whole payload handed over as a
    # point that carried no fix. Not `blank?`, which would swallow a real
    # `false`.
    def missing?(value)
      return true if value.nil?
      return value.strip.empty? if value.is_a?(::String)
      if value.is_a?(::Hash)
        return value.with_indifferent_access.values_at(:lat, :lng).all?(&:blank?)
      end

      value.respond_to?(:empty?) && value.empty?
    end

    # The kind a value is, and the value in that kind's form. A numeric or
    # true/false string counts as what it spells, because a form post or a
    # query string can't send anything but strings.
    def normalize(value)
      case value
      when true, false then [:boolean, value]
      when ::Numeric then [:number, value.to_f]
      when ::Array then [:point, point!(value)]
      when ::Hash then [:point, point!(value.with_indifferent_access.values_at(:lat, :lng))]
      when ::String then normalize_string(value.strip)
      else raise Invalid, "#{@key} can't hold #{value.inspect}"
      end
    end

    def normalize_string(text)
      return [:boolean, text.casecmp?("true")] if text.match?(/\A(true|false)\z/i)
      return [:number, text.to_f] if text.match?(NUMBER_RX)

      [:state, text]
    end

    def point!(pair)
      lat, lng = pair
      unless pair.length == 2 && [lat, lng].all? { |part| part.to_s.strip.match?(NUMBER_RX) }
        raise Invalid, "#{@key} needs a point as [lat, lng], not #{pair.inspect}"
      end

      [lat.to_f, lng.to_f]
    end
  end
end

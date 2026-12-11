module Enchantments
  # Durations are stored as seconds. People type them as "90m", "1h30m", "2h",
  # "45s", or a bare number, which means minutes - the unit every Whisper
  # schedule was already written in.
  module Duration
    module_function

    UNIT_SECONDS = { "d" => 86_400, "h" => 3_600, "m" => 60, "s" => 1 }.freeze
    PART_RX = /(\d+(?:\.\d+)?)\s*([dhms])/i

    # A bare Integer is already seconds (the stored form). A bare Numeric
    # String or a Float is minutes (the typed form).
    def seconds(raw)
      case raw
      when nil, "" then nil
      when ::Integer then raw
      when ::Float then (raw * 60).round
      when ::ActiveSupport::Duration then raw.to_i
      else parse(raw.to_s.strip)
      end
    end

    # What a person or an Arcana line hands over: any number is minutes.
    def typed(raw)
      raw.is_a?(::Numeric) ? (raw.to_f * 60).round : seconds(raw)
    end

    def minutes(raw)
      secs = seconds(raw)
      secs && (secs / 60.0).then { |m| (m % 1).zero? ? m.to_i : m.round(2) }
    end

    def parse(text)
      return (text.to_f * 60).round if text.match?(/\A-?\d+(\.\d+)?\z/)

      parts = text.scan(PART_RX)
      return nil if parts.empty?

      sign = text.start_with?("-") ? -1 : 1
      sign * parts.sum { |amount, unit| (amount.to_f * UNIT_SECONDS[unit.downcase]).round }
    end

    # Every second kept, run together ("1h1m30s"), for text that is read back
    # in by #parse.
    def exact(secs)
      return "" if secs.nil?

      hours, rest = secs.to_i.abs.divmod(3_600)
      mins, rest = rest.divmod(60)
      text = { "h" => hours, "m" => mins, "s" => rest }.filter_map { |unit, amount|
        "#{amount}#{unit}" if amount.positive?
      }.join
      text.presence || "0m"
    end

    def format(secs)
      return "" if secs.nil?

      secs = secs.to_i.abs
      return "#{secs}s" if secs < 60 && secs.positive?

      hours, rest = secs.divmod(3_600)
      mins = rest / 60
      parts = [hours.positive? ? "#{hours}h" : nil, mins.positive? ? "#{mins}m" : nil]
      parts.compact.join(" ").presence || "0m"
    end
  end
end

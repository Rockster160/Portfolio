module StateMachines
  # When a timer comes due. Pure arithmetic over a definition, an instance's
  # data and "now" - nothing here reads or writes the database.
  class Clock
    # How far ahead of its slot the runner may pick a trigger up
    # (ScheduledTrigger.ready), so a moment that close counts as arrived.
    EARLY = 5.seconds
    SLOT_DAYS = 8

    def initialize(spec, data, values:, now:)
      @spec = spec
      @data = data
      @values = values
      @now = now
    end

    def arrived?(time)
      time.present? && time <= @now + EARLY
    end

    # The moment this timer is next due for its current arming, or nil when it
    # has nothing left to do (fired and doesn't repeat, or skipped).
    def due(timer, record, armed_at)
      return nil if record["skipped"]

      every = seconds(timer["every"])
      if record["fired_at"].present?
        last = parse(record["fired_at"])
        override = parse(record["override"])
        return override if override.present? && override > last
        return nil if every.nil?

        return last + every
      end
      return parse(record["override"]) if record["override"].present?

      anchor(timer, record, armed_at)
    end

    private

    def anchor(timer, record, armed_at)
      at = timer["at"]
      base_time = record["restarted_at"].present? ? parse(record["restarted_at"]) : armed_at
      from = at["from"]

      base = (
        if from == "entered"
          base_time
        elsif @spec.timer(from)
          # `at` is where that timer was first due this time round, and stays
          # put after it fires, so a timer measured from it keeps its place.
          other = @data.dig("timers", from)
          other && parse(other["at"])
        elsif @spec.value(from)&.dig("type") == "schedule"
          gap = seconds(at["gap"]) || 0
          next_slot(@values[from], base_time + gap, record["skip"].to_i)
        else
          date = parse(@values[from])
          if (date.nil? || date <= base_time) && at["fallback"]
            return shift(base_time, at["fallback"]["sign"], seconds(at["fallback"]["amount"]))
          end

          date
        end
      )
      return nil if base.nil?

      shift(base, at["sign"], seconds(at["amount"]))
    end

    def shift(time, sign, amount)
      return time if amount.nil?

      sign == "-" ? time - amount : time + amount
    end

    # The first of the day's listed times at or after `earliest`, passing over
    # `skip` of them. A slot closer than the gap is skipped, never delayed.
    def next_slot(times, earliest, skip)
      times = Array.wrap(times)
      return nil if times.empty?

      day = earliest.in_time_zone.to_date
      slots = (0...SLOT_DAYS).flat_map { |offset|
        date = day + offset
        times.map { |time| ::Time.zone.parse("#{date} #{time}") }
      }.sort
      slots.select { |slot| slot >= earliest }[skip]
    end

    def seconds(amount)
      case amount
      when nil then nil
      when ::Integer then amount
      when ::String then @values[amount].to_i
      end
    end

    def parse(value)
      return nil if value.blank?
      return value if value.is_a?(::Time) || value.is_a?(::ActiveSupport::TimeWithZone)

      ::Time.zone.parse(value.to_s)
    rescue ::ArgumentError
      nil
    end
  end
end

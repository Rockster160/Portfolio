module StateMachines
  # When a timer comes due. Pure arithmetic over a definition, an instance's
  # data and "now" - nothing here reads or writes the database.
  class Clock
    # How far ahead of its slot the runner may pick a trigger up
    # (ScheduledTrigger.ready), so a moment that close counts as arrived.
    EARLY = 5.seconds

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

      if record["fired_at"].present?
        last = parse(record["fired_at"])
        override = parse(record["override"])
        return override if override.present? && override > last
        return slot_after(timer, record) if timer["each_slot"]

        repeat = every(timer)
        return repeat && (last + repeat)
      end
      return parse(record["override"]) if record["override"].present?

      anchor(timer, record, armed_at)
    end

    # How often the timer repeats, or nil when it doesn't. A value too short
    # to be a repeat, or one left empty, means it goes off once.
    def every(timer)
      amount = seconds(timer["every"])
      amount if amount && amount >= Definition::MIN_EVERY
    end

    # What a schedule timer's slots are worked out from. When it changes, the
    # slots are found again from that moment on.
    def schedule_key(timer)
      at = timer["at"]
      "#{Array.wrap(@values[at["from"]]).join(" ")}|#{seconds(at["gap"])}"
    end

    # The schedule slot a due time stands for, with the timer's offset taken
    # back off.
    def slot_of(timer, due)
      at = timer["at"]
      shift(due, at["sign"] == "-" ? "+" : "-", seconds(at["amount"]))
    end

    private

    # The first slot after the one that last went off, passing over `skip` of
    # them. Slots that came and went while it was going off late are passed
    # over too: they were missed, not still to come.
    def slot_after(timer, record)
      at = timer["at"]
      last = parse(record["slot"])
      fired = parse(record["fired_at"])
      return nil if last.nil?

      skip = record["skip"].to_i
      loop {
        slot = next_slot(@values[at["from"]], last + 1.second, 0)
        return nil if slot.nil?

        due = shift(slot, at["sign"], seconds(at["amount"]))
        last = slot
        next if due < fired - EARLY

        return due if skip.zero?

        skip -= 1
      }
    end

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
          # `floor` is when these slots were worked out: a slot before it had
          # already gone by then, so it is never one this timer waits for.
          gap = seconds(at["gap"]) || 0
          earliest = [base_time + gap, parse(record["floor"])].compact.max
          next_slot(@values[from], earliest, record["skip"].to_i)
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

      date = earliest.in_time_zone.to_date
      slots = []
      while slots.length <= skip
        day = times.map { |time| ::Time.zone.parse("#{date} #{time}") }.sort
        slots.concat(day.select { |slot| slot >= earliest })
        date += 1
      end
      slots[skip]
    end

    # A value standing in for an amount counts only while it holds a length:
    # an empty, zero or negative one is no amount at all.
    def seconds(amount)
      case amount
      when nil then nil
      when ::Integer then amount
      when ::String then @values[amount].to_i.then { |value| value.positive? ? value : nil }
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

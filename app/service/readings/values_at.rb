module Readings
  # What each of `times` opened with: the latest reading before it, as long as
  # that reading was still being confirmed within `fresh_within` of the time.
  # Older than that and the time gets nil, because a figure that stopped
  # arriving days ago is not what there was at that moment.
  #
  # `keys` are tried in order and the first with an answer wins, so a real
  # series can be backed by an estimated one for the days it doesn't cover.
  class ValuesAt
    def self.call(user, keys, times, fresh_within: 1.day)
      new(user, keys, times, fresh_within).call
    end

    def initialize(user, keys, times, fresh_within)
      @user = user
      @keys = Array(keys).map(&:to_s).compact_blank
      @times = times
      @fresh_within = fresh_within
    end

    def call
      return @times.map { nil } if @times.empty? || @keys.empty?

      @times.map { |time|
        @keys.lazy.filter_map { |key| value_at(rows_for(key), time) }.first
      }
    end

    private

    def value_at(rows, time)
      row = rows.select { |reading| reading.recorded_at < time }.max_by(&:recorded_at)
      return nil if row.nil? || row.last_seen_at < time - @fresh_within

      row.plotted
    end

    def rows_for(key)
      @rows ||= {}
      @rows[key] ||= load_rows(key)
    end

    def load_rows(key)
      reading_key = ::ReadingKey.find_by(user: @user, key: key)
      return [] if reading_key.nil?

      scope = reading_key.readings.includes(:reading_key)
      scope = scope.where(recorded_at: ...@times.max)
      scope.where(last_seen_at: (@times.min - @fresh_within)..).to_a
    end
  end
end

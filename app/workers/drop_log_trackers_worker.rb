class DropLogTrackersWorker
  include Sidekiq::Worker

  sidekiq_options retry: false

  RETENTION = 5.weeks
  BATCH_SIZE = 5_000
  # The same request seen more often than this in a day is a heartbeat or a
  # runaway loop rather than someone using the site, so it keeps one row per hour.
  REPEAT_LIMIT = 20
  # Two days back so yesterday is condensed whole: the run before it only saw
  # the part of that day that had happened by then.
  CONDENSE_WINDOW = 2.days

  def perform
    LogTracker.where(created_at: ..RETENTION.ago).in_batches(of: BATCH_SIZE).delete_all
    condense(since: CONDENSE_WINDOW.ago)
  end

  # Days are condensed one at a time so each DELETE stays a day's worth of
  # rows. The current hour is left alone: it is still filling, and the spam
  # check reads the last few seconds of it.
  def condense(since:)
    day = since.utc.beginning_of_day
    stop = Time.current.utc.beginning_of_hour
    deleted = 0

    while day < stop
      deleted += condense_range(day, [day + 1.day, stop].min)
      day += 1.day
    end

    deleted
  end

  private

  def condense_range(from, to)
    sql = <<~SQL.squish
      DELETE FROM log_trackers WHERE id IN (
        SELECT id FROM (
          SELECT
            id,
            ROW_NUMBER() OVER (
              PARTITION BY http_method, url, user_id, ip_address, DATE_TRUNC('hour', created_at)
              ORDER BY created_at, id
            ) AS hour_rank,
            COUNT(*) OVER (PARTITION BY http_method, url, user_id, ip_address) AS day_count
          FROM log_trackers
          WHERE created_at >= :from AND created_at < :to
        ) ranked
        WHERE hour_rank > 1 AND day_count > :limit
      )
    SQL

    LogTracker.connection.exec_delete(
      LogTracker.sanitize_sql([sql, { from: from, to: to, limit: REPEAT_LIMIT }]),
    )
  end
end

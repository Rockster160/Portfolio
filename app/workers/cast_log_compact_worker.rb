class CastLogCompactWorker
  include Sidekiq::Worker

  sidekiq_options retry: false

  RETENTION_PER_GROUP = 10
  BATCH_SIZE = 1000
  # Bounds on a worker that runs every minute and holds an advisory lock for
  # the duration. Whatever is left over is picked up on the next tick rather
  # than pinning a Sidekiq thread.
  MAX_BATCHES = 25
  TIME_BUDGET = 45.seconds

  def perform
    return if User.advisory_lock_exists?(lock_name)

    User.with_advisory_lock(lock_name, 0) {
      deadline = Time.current + TIME_BUDGET

      MAX_BATCHES.times do
        break if Time.current > deadline

        rows = candidate_rows
        break if rows.empty?

        compact_batch(rows)
        break if rows.length < BATCH_SIZE
      end
    }
  end

  private

  def lock_name
    "cast_log_compact_worker"
  end

  def candidate_rows
    sql = <<~SQL.squish
      SELECT id, payload_id FROM (
        SELECT id, payload_id,
          ROW_NUMBER() OVER (PARTITION BY user_id, spell_id, status ORDER BY started_at DESC) AS rn
        FROM cast_logs
        WHERE payload_id IS NOT NULL
      ) ranked
      WHERE rn > #{RETENTION_PER_GROUP.to_i}
      LIMIT #{BATCH_SIZE.to_i}
    SQL
    ::CastLog.connection.select_rows(sql)
  end

  def compact_batch(rows)
    cast_log_ids = rows.map(&:first)
    payload_ids = rows.map(&:last)

    ::CastLog.transaction do
      ::CastLogPayload.where(id: payload_ids).delete_all
      ::CastLog.where(id: cast_log_ids).update_all(payload_id: nil) # rubocop:disable Rails/SkipsModelValidations
    end
  end
end

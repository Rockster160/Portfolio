class ProphecyWorker
  include Sidekiq::Worker

  sidekiq_options retry: false

  def perform
    # Roll the AgendaSchedule materialization window forward so upcoming
    # occurrences (task/event/invocation) become real AgendaItem rows before
    # their start_at. Without this, recurring events stay phantom until
    # the past-window worker materializes them at start time, which is
    # too late for derived Vows (pre-event reminders) to
    # ever fire ahead of time.
    ::AgendaSchedule.find_each { |schedule| materialize(schedule) }

    ::Vow.not_scheduled.upcoming_soon.find_each do |vow|
      ::Arcana::Vows.add_job(vow)
    end

    ::Spell.active.enabled.pending.distinct.pluck(:user_id).each do |user_id|
      next if User.advisory_lock_exists?("vow_runner_#{user_id}")

      ::VowRunnerWorker.perform_async(user_id)
      break # Only need to enqueue one runner per user, so break after the first
    end

    if ::CastLog.exists?(started_at: 2.minutes.ago..)
      ::CastLogCompactWorker.perform_async
    end
  end

  # On its own, so one series that can't be drawn doesn't hold up the rest, or
  # the vows after them.
  def materialize(schedule)
    schedule.materialize_upcoming!
  rescue StandardError => e
    Rails.logger.error("[ProphecyWorker] series=#{schedule.id} #{e.class}: #{e.message}")
    raise unless Rails.env.production?
  end
end

module Arcana::Vows
  module_function

  def add_vows(users, execute_at, scope, data, auth: nil, auth_id: nil, condition: nil)
    Array.wrap(users).filter_map { |user|
      add_vow(user, execute_at, scope, data, auth: auth, auth_id: auth_id, condition: condition)
    }
  end

  # `condition` is a truthy check answered when this comes due rather than now —
  # see ScheduleCondition. Everything goes through here rather than calling
  # Vow.create! directly, because creating the row is only half of
  # it: `add_job` is what puts a runner on the clock, and a row without one sits
  # there until some unrelated spell happens to wake the runner for that user.
  def add_vow(user, execute_at, scope, data, auth: nil, auth_id: nil, condition: nil)
    return if scope.blank?

    vow = ::Vow.create!(
      user_id:      ::User.id_of(user),
      invoke:       scope,
      execute_at:   execute_at.presence || ::Time.current,
      data:         data,
      auth_type:    auth,
      auth_type_id: auth_id,
      condition:    ::ScheduleCondition.normalize(condition),
    )

    add_job(vow) unless far_future?(vow)
    broadcast(vow, :created)
  end

  def broadcast(vow, action)
    # An immediate vow is a sigil call that runs as soon as the runner reaches
    # it, so neither its creation nor its completion changes the list of what's
    # coming up. Broadcasting either one recomputes every `vow` attunement (the
    # Upcoming agenda, several seconds) once per async `Universal.vow`, serially, on
    # the same per-user runner every later vow is queued behind.
    return vow if immediate?(vow) && action.to_sym.in?([:created, :completed])

    ::Arcana.invoke(
      vow.user, :vow, { vow_id: vow.id, action: action },
      auth: vow.auth_type || :invoke, auth_id: vow.auth_type_id
    )
    vow
  end

  def update(vow) # Also run on create, but we need the vow id so it must be persisted.
    if vow.jid.present?
      job = existing_job(vow.jid)
      return if job && similar_time?(job.at, vow.execute_at)

      release(vow, job: job)
    end

    if far_future?(vow)
      vow.update!(jid: nil)
    else
      add_job(vow)
    end
  end

  def release(vow, job: nil)
    (job || existing_job(vow.jid))&.delete
  end

  def add_job(vow)
    user_id = vow.user_id
    run_at = vow.execute_at - 1.second

    # Only enqueue if no VowRunnerWorker is already queued/scheduled for this user
    unless runner_pending?(user_id, run_at)
      vow.update!(
        jid: ::VowRunnerWorker.perform_at(run_at, user_id),
      )
    end
  end

  def runner_pending?(user_id, run_at)
    # Check if already running
    return true if ::User.advisory_lock_exists?("vow_runner_#{user_id}")

    # Check Sidekiq scheduled set for a VowRunnerWorker within range
    ::Sidekiq::ScheduledSet.new.any? { |j|
      j.klass == ::VowRunnerWorker.name &&
        j.args == [user_id] &&
        similar_time?(j.at, run_at)
    }
  end

  def existing_job(jid)
    ::Sidekiq::ScheduledSet.new.find { |j| j.jid == jid && j.klass == ::VowRunnerWorker.name }
  end

  def immediate?(vow)
    vow.created_at + 2.seconds > vow.execute_at
  end

  def far_future?(vow)
    vow.execute_at > vow.created_at + ::Vow::REDIS_OFFSET
  end

  def similar_time?(time1, time2, coverage=6.seconds)
    time1.then { |t| ((t - coverage)..(t + coverage)) }.cover?(time2)
  end
end

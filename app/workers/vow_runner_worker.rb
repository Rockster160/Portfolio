class VowRunnerWorker
  include Sidekiq::Worker

  sidekiq_options retry: false

  def perform(user_id)
    return if User.advisory_lock_exists?("vow_runner_#{user_id}")

    # One runner serves every vow a person has, so it belongs to none of
    # them: each spell and each fire opens its own interaction below.
    ::Interaction.detached {
      User.with_advisory_lock("vow_runner_#{user_id}", 10.seconds) {
        execute_continually(User.find(user_id))
      }
    }
  end

  # An immediate vow (an async `Universal.vow`) is the rest of whatever
  # armed it, so it runs as part of that. One set for later is something the
  # clock did: a background interaction of its own, under the one that armed
  # it, so dispelling the original cancels a pending fire but never one that has
  # already happened.
  def within_interaction(vow, &)
    if vow.interaction_id && ::Arcana::Vows.immediate?(vow)
      return ::Interaction.resume(vow.interaction_id, &)
    end

    source = vow.auth_type.to_s == "agenda" ? :agenda : :timer
    ::Interaction.start(
      vow.user, source: source, label: vow.name.presence || vow.invoke,
      parent: vow.interaction,
      &
    )
  end

  def execute_continually(user)
    loop do
      executed_any = false

      user.spells.active.ordered.enabled.pending.each do |spell|
        executed_any = true
        ::Interaction.start(user, source: :prophecy, label: spell.name) { spell.execute(auth: :prophecy) }
      end

      # Execute all Vows that are ready
      user.vows.ready.order(:execute_at).each do |vow|
        executed_any = true
        vow.started!

        # A vow can carry a check answered HERE, at fire time, rather than
        # having been decided when it was scheduled - see ScheduleCondition.
        # `started!` then `completed!` with no `Arcana.invoke` between them is
        # deliberate: the row's whole lifecycle still runs, so a skipped vow
        # is a finished one rather than a stuck one, and nothing downstream has
        # to learn a third state.
        if vow.condition_met?
          within_interaction(vow) {
            ::Arcana.invoke(
              vow.user, vow.invoke,
              { timestamp: vow.execute_at }.merge(vow.data),
              auth: vow.auth_type || :invoke, auth_id: vow.auth_type_id
            )
          }
        else
          Rails.logger.info(
            "[VowRunner] skipped vow ##{vow.id} - #{ScheduleCondition.describe(vow.condition)}",
          )
          ScheduleCondition.announce_skip!(
            user:         vow.user,
            conversation: vow.familiar_conversation,
            condition:    vow.condition,
            subject:      vow.name.presence || vow.invoke,
          )
        end

        vow.completed!
        ::Arcana::Vows.broadcast(vow, :completed)
      end

      break unless executed_any
    end
  end
end

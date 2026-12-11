# Asks about one thing Familiar noted to come back to.
#
# Scheduled per-record with `perform_at` rather than swept by a cron. A check-in
# has a specific moment attached, so there is nothing for a periodic job to
# discover — and a minute-by-minute sweep for something that fires a handful of
# times a month is exactly the shape this codebase avoids elsewhere.
#
# Times move: a re-plan can push a check-in back when a weightier one arrives,
# and the fire-time gate can push it past a live conversation. So the job
# re-reads `check_in_at` and reschedules itself when it has drifted, the same
# way FamiliarCompileWorker and TimerFireWorker do. No jids are tracked and nothing
# is cancelled; a stale job finds a record that no longer wants asking about and
# exits.
class FamiliarCheckInWorker
  include Sidekiq::Worker

  sidekiq_options queue: :low, retry: 1

  def perform(lore_id)
    lore = Lore.find_by(id: lore_id)
    return if lore.nil?

    due_at = lore.check_in_at
    return if due_at.nil?

    # Its time moved after this job was queued. Exit rather than rescheduling:
    # whatever moved it enqueued a job for the new time (Familiar::CheckIns owns
    # every enqueue), so one already exists.
    return if due_at > Time.current

    Familiar::CheckIns.fire!(lore)
  end
end

# Reconciles one person's "Chores" list against the chores that are actually
# due. Off the request thread because it walks every chore they can see, and
# because the thing that triggered it — a tap, a tick, the 4am rollover — has
# no reason to wait for a list to be redrawn.
class ChoreListSyncWorker
  include Sidekiq::Worker

  # A sync reads the current state, so any number of queued ones for the same
  # person collapse into one: the lock is keyed on the user id and drops a
  # duplicate while one is still waiting. `:until_executing` releases it the
  # moment the job starts, so a change made DURING a run still queues the next
  # one instead of being lost to a sync that already read the old state.
  sidekiq_options queue: :default,
    retry: 2,
    lock:  :until_executing

  def perform(user_id)
    user = User.find_by(id: user_id)
    return if user.nil?

    ChoreListSync.push(user)
  end
end

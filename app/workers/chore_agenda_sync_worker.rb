# Brings one household's chore entries on the calendar in line with when each
# chore is next due. Off the request thread because it works out every such
# chore's next day, and the tap or edit that set it off has no reason to wait.
class ChoreAgendaSyncWorker
  include Sidekiq::Worker

  # A sync reads the current state, so queued ones for the same household
  # collapse into one. `:until_executing` lets a change made during a run queue
  # the next one instead of being lost to a run that already read the old state.
  sidekiq_options queue: :default,
    retry: 2,
    lock:  :until_executing

  def perform(household_id)
    household = ChoreHousehold.find_by(id: household_id)
    return if household.nil?

    ChoreAgenda.sync!(household)
  end
end

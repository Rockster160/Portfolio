# A waiting form with something live on it - a duration still running - kept
# current: its refresh step once a minute, scheduled one tick at a time, so it
# stops the moment the form stops waiting or a day has passed. See
# Familiar::FormAction#ticking?.
class FamiliarFormTickWorker
  include Sidekiq::Worker

  sidekiq_options queue: :low, retry: false

  def perform(action_id)
    action = ConversationAction.find_by(id: action_id)
    return unless Familiar::FormAction.ticking?(action)

    Familiar::FormAction.tick!(action)
    Familiar::FormAction.schedule_tick!(action.reload)
  end
end

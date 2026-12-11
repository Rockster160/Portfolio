# Stops a hearth yell whose `minutes` have run out (see Familiar::HearthYell). It
# names the telling it was set for, so a yell said again since stands on.
class FamiliarHearthYellExpireWorker
  include Sidekiq::Worker

  sidekiq_options queue: :default, retry: 1

  def perform(hearth_id, key, raised_at)
    hearth = Conversation.find_by(id: hearth_id)
    return if hearth.nil?

    Familiar::HearthYell.clear!(hearth, key, raised_at: raised_at)
  end
end

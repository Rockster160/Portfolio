# Another look at a follow-up, because the chore or event it was watching for
# just happened (Familiar::LoreWatch). Off the invocation's own thread: the
# review is a model call, and a chore completion shouldn't wait on one.
class FamiliarLoreWatchWorker
  include Sidekiq::Worker

  sidekiq_options queue: :low, retry: 1

  def perform(lore_id, happened)
    lore = Lore.find_by(id: lore_id)
    return if lore.nil? || !(lore.status_active? || lore.status_deferred?)

    Familiar::CheckInReview.revisit!(lore, happened: happened)
  end
end

# Lets a drafted Arcana change's session go once it's due (Scribe.close!).
class SpellDraftCloseWorker
  include Sidekiq::Worker

  sidekiq_options queue: :default, retry: false

  def perform(draft_id)
    draft = SpellDraft.find_by(id: draft_id)
    Scribe.close!(draft) if draft
  end
end

# Lets a drafted Jil change's session go once it's due (JilDrafts.close!).
class JilDraftCloseWorker
  include Sidekiq::Worker

  sidekiq_options queue: :default, retry: false

  def perform(draft_id)
    draft = JilDraft.find_by(id: draft_id)
    JilDrafts.close!(draft) if draft
  end
end

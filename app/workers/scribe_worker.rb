# One stretch of drafting an Arcana change (Scribe::Drafter): the session works
# until it proposes something or asks a question, and either lands in the
# thread. Never retried by Sidekiq: running it again would replay a
# conversation that already happened, so a failure is said in the thread
# instead, and a reply there starts it again.
class ScribeWorker
  include Sidekiq::Worker

  sidekiq_options queue: :default, retry: false

  # A second message while the session is still working on the first waits
  # its turn: two stretches at once would each open the same session.
  BUSY_RETRY = 30.seconds

  def perform(draft_id, message)
    attempt = SpellDraft.with_advisory_lock_result("spell_draft:#{draft_id}", timeout_seconds: 0) {
      draft!(draft_id, message)
    }
    self.class.perform_in(BUSY_RETRY, draft_id, message) unless attempt.lock_was_acquired?
  end

  def draft!(draft_id, message)
    draft = SpellDraft.find_by(id: draft_id)
    return if draft.nil?

    draft.update!(status: :drafting) unless draft.status_drafting?
    started = Time.current
    said    = Scribe::Drafter.run!(draft, message)
    draft.reload
    # Proposing for any spell in the session counts: a follow-up can end on a
    # card for one of the other spells it drafted.
    return if draft.family.status_proposed.exists?(["proposed_at >= ?", started])

    Scribe.ask!(draft, said.presence || "I didn't get as far as a change. Tell me more about what you want?")
  rescue Scribe::Session::Failed => e
    Scribe.fail!(draft, e.message) if draft
  end
end

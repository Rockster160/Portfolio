# Deletes expired short-term Lore (those with a past `expires_at`).
# Durable facts (null `expires_at`) are never touched here - they only leave
# via an explicit [[forget]] or deliberate curation. Idempotent: re-running
# just finds nothing left to delete.
class LorePruneWorker
  include Sidekiq::Worker

  sidekiq_options queue: :default, retry: 1

  def perform
    # destroy, not delete: a lore entry's notes hold a foreign key to it, and one
    # noted lore would roll the whole statement back.
    expired = Lore.where("expires_at IS NOT NULL AND expires_at <= ?", Time.current)
    deleted = expired.destroy_all.size
    Rails.logger.info("[LorePrune] pruned #{deleted} expired lore") if deleted.positive?
  end
end

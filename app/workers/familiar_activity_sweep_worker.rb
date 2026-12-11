# Activity rows past FamiliarActivity::RETAIN_FOR.
class FamiliarActivitySweepWorker
  include Sidekiq::Worker

  sidekiq_options retry: false

  BATCH_SIZE = 5_000

  def perform
    FamiliarActivity.expired.in_batches(of: BATCH_SIZE).delete_all
  end
end

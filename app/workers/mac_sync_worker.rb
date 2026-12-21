# Brings the Mac Mini's copies of Byte, Portfolio and Claude's memory up to
# date. Enqueued whenever Sidekiq boots in production, which is every deploy.
#
# The laptop does most of it: it pushes Byte and the memory to the Mini, then
# asks the Mini to pull Portfolio. When the laptop is shut, the Mini is asked
# directly and does the one part that needs nothing from the laptop.
class MacSyncWorker
  include Sidekiq::Worker

  # A missed sync costs nothing but staleness until the next deploy, and a
  # retry would only land on a laptop that is still asleep.
  sidekiq_options queue: :default, retry: false

  # `laptop_only` when the sync is for the laptop's own sake, as for a handoff
  # its builder pushed, and the Mini has nothing to do in its place.
  # rubocop:disable Style/OptionalBooleanParameter -- Sidekiq passes arguments by position
  def perform(laptop_only=false)
    return if MacAgent.sync(:laptop) || laptop_only

    MacAgent.sync(:mini)
  end
  # rubocop:enable Style/OptionalBooleanParameter
end

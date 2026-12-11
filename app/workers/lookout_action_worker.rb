# The gap in "trigger whisper-quiet ten seconds after the doggy door".
#
# A delay can't be a sleep: the invocation that matched is on a request or a
# worker that other lookouts are still queued behind, and holding it hostage for
# a quiet-hours light would stall every one of them. So the wait is a scheduled
# job, and this is what lands on the other side of it.
#
# Re-checks the lookout on the way in. Ten seconds is short, but "cancel that"
# arriving inside the window is exactly when someone means it most, and a
# cancelled lookout that fires anyway is worse than one that fires late.
class LookoutActionWorker
  include Sidekiq::Worker

  sidekiq_options queue: :default, retry: 1

  def perform(lookout_id)
    lookout = Lookout.find_by(id: lookout_id)
    return if lookout.nil? || lookout.cancelled_at.present?

    Familiar::LookoutMatcher.run_action_now!(lookout)
  rescue StandardError => e
    Familiar::Errors.report(
      section:   "lookout_action",
      exception: e,
      user:      lookout&.user,
      extra:     { lookout_id: lookout_id },
    )
  end
end

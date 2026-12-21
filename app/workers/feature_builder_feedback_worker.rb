# Hands what was said on a `/feature` build's PR to its session, once the
# feedback has gone quiet (FeatureBuilder::GATHER_FOR). Each comment queues one
# of these; whichever runs after the last comment sends the lot, and the rest
# find nothing waiting. The comments' own ids go with it, so the Mini can set
# their reactions as the session takes them in and works on them.
class FeatureBuilderFeedbackWorker
  include Sidekiq::Worker

  # A retry would type the same feedback into the session twice. A Mini that
  # didn't answer is tried again on a schedule instead, with the feedback
  # still held on the build.
  sidekiq_options queue: :default, retry: false

  RETRY_IN = 5.minutes

  def perform(build_id)
    build = FeatureBuild.find_by(id: build_id)
    return if build.nil?
    return gave_up!(build) if build.status_finished?

    prompt = FeatureBuilder.gather(build)
    return if prompt.nil?

    held = build.feedback
    sent = held.length
    subjects = held.filter_map { |item| item["subject"] }
    told = MacAgent.builder(:message, build_id: build.id, text: prompt, subjects: subjects)
    return self.class.perform_in(RETRY_IN, build.id) unless told

    # Anything that arrived while this was sending stays for the next one.
    build.with_lock { build.update!(feedback: build.feedback.drop(sent)) }
  end

  # The build ended before what was said on its PR reached the session, so
  # each comment gets a 👎: it was never acted on.
  def gave_up!(build)
    held = build.feedback
    return if held.empty?

    FeatureBuilder.never_reached!(build, held.filter_map { |item| item["subject"] })
    build.with_lock { build.update!(feedback: build.feedback.drop(held.length)) }
  end
end

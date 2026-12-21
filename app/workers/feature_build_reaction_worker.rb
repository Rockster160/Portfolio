# Sets ByteSlime's reaction on the owner's PR comments, through the Mini, whose
# `gh` login is ByteSlime's (~/code/Byte/pr_reactions.rb). Rails only asks for
# the 👎 on comments that never reached a session (FeatureBuilder.never_reached!).
#
# Retried: the Mini keeps each comment's reaction moving only forward, so a
# late one can't replace one that came after it.
class FeatureBuildReactionWorker
  include Sidekiq::Worker

  sidekiq_options queue: :default, retry: 5

  def perform(build_id, subjects, reaction)
    told = MacAgent.builder(:react, build_id: build_id, subjects: subjects, reaction: reaction)
    raise "the Mini didn't set #{reaction} on #{subjects.length} PR comment(s)" unless told
  end
end

# Sets ByteSlime's reaction on the owner's PR comments, through the Mini, whose
# `gh` login is ByteSlime's (~/code/Byte/pr_reactions.rb). Queued the moment
# GitHub's webhook arrives, so the 👀 is there within a second or two.
#
# Retried: the Mini keeps each comment's reaction moving only forward, so a
# 👀 that lands late can't replace the 🚀 or the thumb that came after it.
class FeatureBuildReactionWorker
  include Sidekiq::Worker

  sidekiq_options queue: :default, retry: 5

  def perform(build_id, subjects, reaction)
    told = MacAgent.builder(:react, build_id: build_id, subjects: subjects, reaction: reaction)
    raise "the Mini didn't set #{reaction} on #{subjects.length} PR comment(s)" unless told
  end
end

# Carries the open Interaction across Sidekiq.
#
# A job enqueued to run now is part of the interaction that enqueued it: the
# client stamps its id and the server runs the job inside it. A job scheduled
# for later (perform_in / perform_at) is the clock's doing when it runs, so it
# gets the id as a PARENT and opens a background interaction of its own.
module SidekiqInteractionMiddleware
  JOIN_KEY = "interaction_id".freeze
  PARENT_KEY = "interaction_parent_id".freeze

  class Client
    def call(_worker_class, job, _queue, _redis_pool)
      interaction = ::Interaction.current
      unless interaction.nil? || job.key?(JOIN_KEY) || job.key?(PARENT_KEY)
        id = interaction.persist!&.id
        job[job["at"] ? PARENT_KEY : JOIN_KEY] = id if id
      end
      yield
    end
  end

  class Server
    def call(_worker, job, _queue, &)
      if job[JOIN_KEY]
        ::Interaction.resume(job[JOIN_KEY], &)
      elsif job[PARENT_KEY]
        parent = ::Interaction.find_by(id: job[PARENT_KEY])
        return yield if parent.nil?

        ::Interaction.start(parent.user, source: :timer, parent: parent, &)
      else
        ::Interaction.detached(&)
      end
    end
  end
end

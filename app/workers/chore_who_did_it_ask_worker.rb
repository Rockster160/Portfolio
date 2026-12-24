# Sends the "who did it?" copies ChoreWhoDidIt.ask! has already written, off the
# request that pressed the chore or logged the event.
class ChoreWhoDidItAskWorker
  include Sidekiq::Worker

  # No retry: a second run would post each form into the thread again.
  sidekiq_options queue: :default, retry: false

  # Held until the commit, so the job never starts before the copies it sends
  # can be read.
  def self.ask_after_commit(summons_ids)
    return if summons_ids.blank?

    ::AfterCommit.run { perform_async(summons_ids) }
  end

  # A copy answered or undone before the job ran is no longer a question.
  def perform(summons_ids)
    ::Summons.unanswered.where(id: summons_ids).order(:id).each { |summons|
      ::Arcana.invoke(summons.user, :summons, summons.with_arcana_attrs(state: :create), auth: :link)
      # Asked where they already are, too: the question is one dropdown over a
      # time that's already right, and the app's summons page is four steps away.
      ::Familiar::SummonsDelivery.post!(summons.user, summons)
    }
  end
end

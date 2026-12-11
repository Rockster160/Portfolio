# Picks the pet's face when the model didn't.
#
# Off the turn on purpose: the reply has already been delivered by the time this
# is enqueued, so nothing is waiting on the call, and an expression arriving a
# beat later is how an ambient thing should arrive. See Familiar::Sentiment for why
# it's a model call at all.
class FamiliarSentimentWorker
  include Sidekiq::Worker

  # No retries. A face is about a moment, and by the time a retry ran the
  # conversation has moved on - re-reading it later would put an expression up
  # about something already finished, which is the exact drift the mood being
  # sticky is meant to prevent. Familiar::Sentiment#settle! re-checks the gate
  # anyway, so a late run is a no-op rather than a wrong face.
  sidekiq_options queue: :default, retry: 0

  # Positional, because Sidekiq serialises the argument list to JSON.
  #
  # `unprompted` and `mood_session` have defaults and the others don't: jobs
  # enqueued before they existed are still in the queue without them, and
  # `false` and nil are what they mean.
  # rubocop:disable Style/OptionalBooleanParameter -- Sidekiq args are positional
  def perform(conversation_id, acted, landed, unprompted=false, mood_session=nil)
    conversation = Conversation.find_by(id: conversation_id)
    return if conversation.nil?

    Familiar::Sentiment.settle!(
      conversation,
      acted:        acted,
      landed:       landed,
      unprompted:   unprompted,
      mood_session: mood_session,
    )
  end
  # rubocop:enable Style/OptionalBooleanParameter
end

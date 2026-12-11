module Familiar
  # Summons that are asked one at a time.
  #
  # A summons whose data names a `queue` waits while an earlier summons in the
  # same queue is still unanswered, and goes out the moment that one is
  # answered, skipped or deleted. So a spell can create every follow-up a
  # check-in needs at once, in the order they should be asked, and the person
  # still only ever has the one in front of them.
  #
  # The order is the order they were created in. A summons with no queue is
  # never held.
  module SummonsQueue
    module_function

    KEY = "queue".freeze

    def name_of(summons)
      params = summons&.params
      params.is_a?(Hash) ? params[KEY].presence : nil
    end

    # Something earlier in its queue still needs answering first.
    def waiting?(summons)
      queue = name_of(summons)
      return false if queue.nil? || summons.user.nil?

      pending(summons.user, queue).exists?(id: ...summons.id)
    end

    def pending(user, queue)
      user.summonses.unanswered.where("summonses.params ->> ? = ?", KEY, queue.to_s)
    end

    # Posts whatever is now at the front of `queue`. One already in the thread
    # is left where it is, since asking it twice would push it twice.
    def advance!(user, queue)
      return if user.nil? || queue.blank?

      front = pending(user, queue).order(:id).first
      return if front.nil? || Familiar::SummonsDelivery.open_forms(user, front.id).exists?

      Familiar::SummonsDelivery.post!(user, front)
    rescue StandardError => e
      Familiar::Errors.report(section: "summons_queue.advance", exception: e, user: user, extra: { queue: queue })
      nil
    end
  end
end

module Familiar
  # A spoken message taken back before the familiar has done anything with it.
  #
  # In a voice session the person keeps talking after a pause, and what they
  # say next usually belongs to the message that just went: the pause was a
  # breath, not the end. The client withdraws that message and sends it again
  # with the new words on the end. That is only honest while the turn answering
  # it has done nothing anyone could see, so the two sides race on one row lock:
  #
  # - `withdraw!` wins when nothing is committed yet. The message is hidden and
  #   stays out of the history, and a turn still running stands down at its
  #   next gate without a reply.
  # - `commit!` wins once the turn is about to act or speak. From then on the
  #   message is history, and the client sends the new words as a message of
  #   their own.
  #
  # Only a message stamped `withdrawable` at intake can be withdrawn: one that
  # went to a turn. A fast-pathed timer or a filed idea has already happened by
  # the time the request returns.
  module Withdrawal
    module_function

    Withdrawn = Class.new(StandardError)

    WITHDRAWABLE = "withdrawable".freeze
    WITHDRAWN    = "withdrawn_at".freeze
    COMMITTED    = "committed_at".freeze

    # True when the message is now withdrawn, false when it was too late.
    def withdraw!(message)
      withdrew = false
      message.with_lock {
        meta = message.metadata.to_h
        if meta[WITHDRAWN].present?
          withdrew = true
        elsif meta[WITHDRAWABLE] && meta[COMMITTED].blank?
          message.update!(metadata: meta.merge(WITHDRAWN => Time.current.iso8601(3), "hidden" => true))
          withdrew = true
        end
      }
      broadcast(message.reload) if withdrew
      withdrew
    end

    # Claims the message for the turn answering it. Raises Withdrawn when the
    # person got there first. Cheap to call again: the stamp is written once.
    def commit!(message)
      return unless message.metadata.to_h.stringify_keys[WITHDRAWABLE]

      row = Message.find(message.id)
      row.with_lock {
        meta = row.metadata.to_h
        raise Withdrawn if meta[WITHDRAWN].present?
        next if meta[COMMITTED].present?

        row.update!(metadata: meta.merge(COMMITTED => Time.current.iso8601(3)))
      }
    end

    # Asked of the row, not the object: a turn holding the message mid-flight
    # mustn't have it reloaded out from under it.
    def withdrawn?(message)
      Message.where(id: message.id).pick(Arel.sql("metadata ->> '#{WITHDRAWN}'")).present?
    end

    def broadcast(message)
      MonitorChannel.broadcast_to(message.user, {
        id:      :familiar,
        channel: :familiar,
        data:    { kind: :message, message: message.as_wire },
      })
    end
  end
end

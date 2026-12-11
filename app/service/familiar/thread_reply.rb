module Familiar
  # Replying to ONE message in the thread, instead of to whatever was said last.
  #
  # Two different things wear the same gesture, and which one it is depends
  # entirely on what was long-pressed:
  #
  #   a relayed message - the reply goes to the PERSON it came from, verbatim,
  #                       through Familiar::CompanionRelay. The familiar is not asked and
  #                       does not answer; it was never the one talking.
  #   anything else     - an ordinary turn, with the quoted message named in
  #                       history so the familiar answers THAT rather than the last
  #                       thing on screen.
  #
  # Either way the reply is one row carrying a `reply_to` block - the id, an
  # excerpt, who said it. Stamped at send time rather than resolved on read,
  # because the excerpt has to outlive a compaction that drops the message it
  # points at, and because history is rebuilt from these rows every turn: a
  # lookup per quoted message would be a query per turn.
  module ThreadReply
    module_function

    EXCERPT_LIMIT = 140

    # The message being replied to, or nil. Scoped to the thread the reply was
    # typed in - the id comes from the client, and nothing may quote a message
    # out of a conversation the person isn't in. A shared photo counts: it is
    # one row shown in two threads, and it is genuinely on screen here.
    def target(conversation, id)
      return nil if conversation.nil? || id.blank?

      conversation.messages.find_by(id: id) || conversation.shared_messages.find_by(id: id)
    end

    # The durable quote block that rides on the reply.
    def quote(message)
      { "id" => message.id, "excerpt" => excerpt(message), "author" => author(message), "role" => role(message) }
    end

    # Where a reply to this message GOES, when replying to it means replying to a
    # person: `{ peer:, relay: }`, or nil for the ordinary-turn path.
    #
    # Two signals, and the OLDER one is the one that always answers.
    #
    # `relay_id` names the row outright, which is what lets an open question be
    # answered rather than merely replied to - but bridge! only started stamping
    # it alongside this feature. `relay_twin` has been on every bridged message
    # since tapbacks shipped, and was backfilled behind itself; the twin is the
    # other person's copy of the same message, so its OWNER is the peer, with
    # nothing guessed.
    #
    # Reading relay_id alone breaks it: a reply typed straight at a relayed
    # note gets the menu offering "Reply to <peer>" off the peer identity that
    # is right there, and then falls through to an ordinary turn because the row
    # it came from has no relay_id - so the companion answers a message meant
    # for a person. Of the bridged messages in one day, every one had a
    # twin and NOT ONE had a relay_id.
    def route_for(user, message)
      return nil unless metadata(message)["kind"].to_s == "familiar_relay"

      relay = relay_for(user, message)
      twin  = twin_for(user, message)
      peer  = (peer_for(relay, user) if relay) || twin&.user
      return nil if peer.nil? || peer.id == user.id

      # `thread` is the one they wrote FROM, which is the twin's own. Without it
      # the reply is handed to CompanionRelay with no destination, and that
      # falls back to whichever thread #conversation_for picks - the lowest id
      # when nothing is pinned. A message sent from one companion was answered
      # by a different one, in a thread she hadn't been talking in.
      { peer: peer, relay: relay, thread: twin&.conversation }
    end

    def relay_for(user, message)
      relay = FamiliarRelay.find_by(id: metadata(message)["relay_id"])
      return nil if relay.nil? || [relay.from_user_id, relay.to_user_id].exclude?(user.id)

      relay
    end

    # The peer's own copy of the same message, which names both the person on
    # the other end and the thread it is sitting in - neither inferred. A twin
    # owned by this same user is one of the pre-bridge singletons whose partner
    # was never written; it names nobody, so it routes nowhere.
    def twin_for(user, message)
      twin = Message.find_by(id: metadata(message)["relay_twin"])
      return nil if twin.nil? || twin.user_id == user.id

      twin
    end

    def peer_for(relay, user)
      relay.from_user_id == user.id ? relay.to_user : relay.from_user
    end

    # Send the typed reply back across. An open question they were asked gets
    # ANSWERED - that closes the relay, hands the answer to the asker, and lets
    # any sequence parked on it carry on - and anything else is a fresh note to
    # the same person.
    #
    # `from_message:` is the row they already typed, so their own words appear
    # once, on their own side of the thread, wearing the attribution that says
    # where they went.
    def send_back!(user:, message:, route:)
      text  = message.body.to_s
      relay = route[:relay]
      if relay && answerable?(relay, user)
        return Familiar::CompanionRelay.record_answer!(relay, text, from_message: message)
      end

      Familiar::CompanionRelay.pass_along!(
        from:            user,
        to:              route[:peer],
        text:            text,
        to_conversation: route[:thread],
        from_message:    message,
      )
    end

    def answerable?(relay, user)
      relay.delivered? && relay.question? && relay.to_user_id == user.id
    end

    def excerpt(message)
      # Icon references become their names. A quote is a reminder of what was
      # said, and "[hicon:24] again?" is the reminder arriving as source code.
      text = ::IconPool.refs_to_text(message.body.to_s, user: message.user).squish
      return text.truncate(EXCERPT_LIMIT) if text.present?

      message.files.attached? ? "a picture" : ""
    end

    # Whose words these were, as the quote chip says it.
    def author(message)
      case source(message)
      when "relay_copy" then "You"
      when "relay"      then metadata(message).dig("relay_peer", "name").presence || "them"
      else
        message.direction == "outbound" ? "You" : message.conversation.familiar_name
      end
    end

    # What History phrases the quote as. Kept apart from `author` because the
    # name and the relationship answer different questions - a relay you SENT is
    # authored by "You" and is still a relay.
    def role(message)
      case source(message)
      when "relay_copy" then :relay_out
      when "relay"      then :relay_in
      else
        message.direction == "outbound" ? :self : :familiar
      end.to_s
    end

    def source(message)
      return nil unless metadata(message)["kind"].to_s == "familiar_relay"

      metadata(message)["source"].to_s
    end

    def metadata(message)
      message.metadata.is_a?(Hash) ? message.metadata : {}
    end
  end
end

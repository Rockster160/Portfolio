module Familiar
  # Every question still waiting on this person's answer, across their threads:
  # the count in the Familiar header, and the screen it opens.
  #
  # Read from the records rather than tracked, so a card answered, skipped,
  # replaced or expired anywhere simply stops being listed. A thread that never
  # asks for attention (muted, or the wall's) has nothing waiting in it, and a
  # hearth isn't a thread the chat can open.
  module Waiting
    module_function

    # Cards that ask something. The rest hang off a message without waiting on
    # an answer: a running timer's offer, the reminders list, the gates a
    # sequence parks on.
    TALENTS = [
      "familiar_proposals",
      "familiar_relay_answer",
      ::Familiar::FormAction::TALENT_NAME,
      ::Familiar::MessageButtons::TALENT_NAME,
      ::Familiar::FeatureRequests::TALENT_NAME,
      ::Familiar::CallAsk::TALENT_NAME,
    ].freeze
    REQUEST = "action-request".freeze
    # Enough of a neighbour to remember what was being talked about.
    CONTEXT_LIMIT = 1_500

    def count(user)
      messages(user).size
    end

    # Oldest first, so one that arrives while the screen is open lands at the
    # end instead of moving the card under a thumb.
    def messages(user)
      threads = open_threads(user)
      found = questions(user, threads) + scripts(user, threads) + drafts(user, threads)
      found += builds(user, threads)
      found.uniq(&:id).sort_by { |message| [message.created_at, message.id] }
    end

    def wire(user)
      messages(user).map { |message| item(message) }
    end

    def item(message)
      conversation = message.conversation
      {
        message:         message.as_wire,
        conversation_id: conversation.id,
        thread:          conversation.display_name,
        skip_id:         skip_id(message),
        before:          context(neighbour(message, :before)),
        after:           context(neighbour(message, :after)),
      }
    end

    # ---- what counts ---------------------------------------------------------

    def open_threads(user)
      user.conversations.active.not_hearth.reject(&:silent?).map(&:id)
    end

    def questions(user, threads)
      scope = user.conversation_actions.active.where(conversation_id: threads)
      scope.includes(message: :conversation).select { |action| asking?(action) }.map(&:message)
    end

    def asking?(action)
      return false if action.message.nil?
      return true if action.message.metadata.to_h["kind"] == REQUEST
      return false unless TALENTS.include?(action.talent_name)
      return true unless action.talent_name == "familiar_proposals"
      # A list to tick off through the evening, not a question.
      return false if ::Familiar::ListChecklist.card?(action)

      # The action stays open after its rows have run, so they can be unticked.
      Array(action.buttons).any? { |button| button["status"].to_s == "pending" }
    end

    def scripts(user, threads)
      cards(user.production_scripts.status_pending, ::ProductionScripts::Card, threads)
    end

    def drafts(user, threads)
      cards(user.spell_drafts.status_proposed, ::Scribe::Card, threads)
    end

    # A build's question is a system message, with buttons only when it's one
    # of Claude Code's own prompts: it waits for as long as the build is asking.
    def builds(user, threads)
      ::FeatureBuilder.asking(user).filter_map { |build|
        ::FeatureBuilder::QuestionCard.open_card(build, threads: threads)
      }
    end

    # The newest card for each record; an earlier one only points down to it.
    def cards(records, card, threads)
      records.filter_map { |record|
        card.messages(record).where(conversation_id: threads).includes(:conversation).order(:id).last
      }
    end

    # ---- the screen ----------------------------------------------------------

    # The action to dismiss for a card with no way of its own to say no. A
    # request card draws its own × (or a Deny), a call has Not now, a build
    # stays stopped until its question is answered, and most forms carry a Skip
    # that does more than put the card away.
    def skip_id(message)
      meta = message.metadata.to_h
      return nil if meta["action_request_id"].blank? || meta["kind"] == REQUEST
      return nil if meta["talent_name"] == ::Familiar::CallAsk::TALENT_NAME
      return nil if meta["talent_name"] == ::FeatureBuilder::QuestionCard::TALENT_NAME
      return nil if Array(meta.dig("form", "actions")).any? { |action| action["key"].to_s == "skip" }

      meta["action_request_id"]
    end

    def neighbour(message, side)
      scope = message.conversation.visible_messages.not_silent
      position = [message.created_at, message.id]
      if side == :before
        scope = scope.where("(messages.created_at, messages.id) < (?, ?)", *position)
        scope.reorder(created_at: :desc, id: :desc).first
      else
        scope = scope.where("(messages.created_at, messages.id) > (?, ?)", *position)
        scope.reorder(created_at: :asc, id: :asc).first
      end
    end

    def context(message)
      return nil if message.nil?

      {
        id:         message.id,
        direction:  message.direction,
        text:       context_text(message),
        created_at: message.created_at.iso8601(3),
      }
    end

    def context_text(message)
      meta = message.metadata.to_h
      text = message.body.to_s
      # A shell's output is stored as the HTML it's drawn with.
      text = CGI.unescapeHTML(ActionController::Base.helpers.strip_tags(text)) if meta["kind"] == "shell"
      text = meta["title"].to_s if text.blank?
      text = "(attachment)" if text.blank?
      text.truncate(CONTEXT_LIMIT)
    end
  end
end

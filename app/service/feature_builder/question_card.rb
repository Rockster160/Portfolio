module FeatureBuilder
  # The card a build posts when it stops on a question. A prompt of Claude
  # Code's own comes with its numbered choices, drawn as buttons under the card
  # the way a spell's message buttons are, and a tap presses that choice's
  # number in the session on the Mini. Any question can still be answered by
  # replying to the card.
  #
  # The card waits on its owner (Familiar::Waiting) for as long as the build's
  # question is open, and its buttons go as soon as the question closes,
  # however it was answered.
  module QuestionCard
    module_function

    TALENT_NAME = "familiar_build_question".freeze

    # Marks a card as a build's question, so the one for the question open now
    # can be found again.
    MARK = "build_question".freeze

    # The Mini presses a choice's number, which only reaches this far.
    MAX_CHOICES = 9
    LABEL_LIMIT = 120

    def buttons(choices)
      Array(choices).first(MAX_CHOICES).each_with_index.filter_map { |label, index|
        label = label.to_s.squish
        { "id" => index + 1, "label" => label.truncate(LABEL_LIMIT) } if label.present?
      }
    end

    # Hangs `choices`, the prompt's choices in order, under the card as
    # buttons, then pushes it with them, so they can be pressed from the lock
    # screen too.
    def attach!(message, build, choices, push_title:)
      wire = buttons(choices)
      return if wire.empty?

      action = ::ConversationAction.create!(
        user:          message.user,
        conversation:  message.conversation,
        message:       message,
        kind:          :custom,
        talent_name:   TALENT_NAME,
        multi_select:  false,
        buttons:       wire,
        talent_input:  { "feature_build_id" => build.id, "question" => build.question },
        never_expires: true,
      )
      message.update!(metadata: message.metadata.to_h.merge(
        "talent_name"       => TALENT_NAME,
        "action_request_id" => action.request_id,
        "action_kind"       => "custom",
        "action_state"      => "pending",
        "multi_select"      => false,
        "buttons"           => wire,
      ))
      ::Familiar::MessageButtons.broadcast!(message)
      ::Familiar::CompanionDelivery.notify(message.user, message.reload, push_title: push_title)
      action
    end

    def button_for(action, value)
      Array(action.buttons).find { |button| button["id"].to_s == value.to_s }
    end

    # A press, already recorded on the action: the Mini presses that choice's
    # number, and the card says what was pressed in place of its buttons.
    def tapped!(action, button, _presser)
      build = ::FeatureBuild.find_by(id: action.talent_input.to_h["feature_build_id"])
      said = (
        if build.nil? || build.status_finished? || build.status_failed?
          "Finished, so there's no session left to answer"
        elsif ::FeatureBuilder.answer!(build, button["label"], choice: button["id"])
          "You pressed \"#{button["label"]}\""
        else
          "Couldn't reach the Mini, so that didn't get to it"
        end
      )
      ::Familiar::MessageButtons.outcome!(action.message, said)
    end

    # The build's question changed or closed: buttons still waiting under a
    # card for any other question go, quietly, and the card is repainted so a
    # screen counting what's waiting asks again.
    def settle!(build)
      waiting = ::ConversationAction.pending.where(user_id: build.user_id, talent_name: TALENT_NAME)
      waiting = waiting.where("talent_input->>'feature_build_id' = ?", build.id.to_s)
      waiting.includes(:message).find_each { |action|
        next if build.question.present? && action.talent_input.to_h["question"] == build.question
        next unless action.apply_decision!(value: "settled", source: :system)

        ::Familiar::MessageButtons.outcome!(action.message, nil)
      }
      return if build.question.present?

      card = latest(build)
      ::Familiar::MessageButtons.broadcast!(card) if card
    end

    # The newest question card for the build, in `threads` when given.
    def latest(build, threads: nil)
      scope = ::Message.where(user_id: build.user_id, created_at: build.created_at..)
      scope = scope.where("metadata->>'feature_build_id' = ?", build.id.to_s)
      scope = scope.where("metadata->>'#{MARK}' = 'true'")
      scope = scope.where(conversation_id: threads) if threads
      scope.order(:id).last
    end

    # The card for the question the build has open now, if it was posted.
    def open_card(build, threads: nil)
      return nil if build.question.blank? || build.asked_at.nil?

      card = latest(build, threads: threads)
      card if card && card.created_at >= build.asked_at
    end
  end
end

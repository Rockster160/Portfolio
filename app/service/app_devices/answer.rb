module AppDevices
  # A notification button pressed on the phone: the same answer the button in
  # the thread or the summons page gives, reached without opening anything.
  module Answer
    module_function

    # Messages whose buttons are pressed by id and settled by their own code.
    BUTTON_HANDLERS = {
      ::Familiar::MessageButtons::TALENT_NAME     => ::Familiar::MessageButtons,
      ::Familiar::CallAsk::TALENT_NAME            => ::Familiar::CallAsk,
      ::FeatureBuilder::QuestionCard::TALENT_NAME => ::FeatureBuilder::QuestionCard,
    }.freeze

    def call(user:, data:)
      data = data.to_h.deep_symbolize_keys
      return summons(user, data) if data[:summons_id].present?
      return action(user, data) if data[:request_id].present?
      return invitation(user, data) if data[:agenda_invitation_id].present?

      # A button with no summons or action behind it only fires the
      # ios_notification_action invocation, which the caller does.
      "Sent"
    end

    def summons(user, data)
      summons = user.summonses.find_by(id: data[:summons_id])
      raise ArgumentError, "that question is gone" if summons.nil?
      return "Already answered" if summons.response.present?

      answers = data[:answers].to_h.stringify_keys
      if answers.empty? && data[:question].present?
        answers = { data[:question].to_s => data[:value] }
        # The rest of the form goes in as it was showing, the way submitting it
        # after the same one tap would.
        if data[:prefilled]
          rest = NotificationActions.prefilled_answers(summons, except: data[:question])
          answers = rest.merge(answers)
        end
      end
      summons.update!(response: answers)
      completed = summons.with_arcana_attrs(status: :complete)
      ::Arcana.invoke(user, :summons, completed, auth: :invoke, auth_id: user.id)
      "Answered"
    end

    # Going, Maybe or Can't go on an invitation to an event.
    def invitation(user, data)
      invitation = AgendaInvitation.find_by(id: data[:agenda_invitation_id], user_id: user.id)
      raise ArgumentError, "that invitation is gone" if invitation.nil?

      invitation.respond!(data[:value].to_s)
      AgendaInvitation::ANSWER_LABELS.fetch(invitation.status.to_sym)
    end

    def action(user, data)
      action = user.conversation_actions.find_by(request_id: data[:request_id])
      raise ArgumentError, "that question is gone" if action.nil?
      return "Already answered" unless action.pending?

      value = data[:value].to_s
      handler = BUTTON_HANDLERS[action.talent_name]
      if handler
        button = handler.button_for(action, value)
        raise ArgumentError, "that button isn't there anymore" if button.nil?
        return "Already answered" unless action.apply_decision!(value: button["id"], source: :user)

        handler.tapped!(action, button, user)
        return "Pressed #{button["label"]}"
      end

      if action.talent_name == ::Familiar::Disambiguation::TALENT_NAME
        button = Array(action.buttons).find { |b| b["value"].to_s == value }
        raise ArgumentError, "that choice isn't there anymore" if button.nil?

        action.apply_decision!(value: value, source: :user)
        ::Familiar::Disambiguation.chose!(action, button)
        return "Chose #{button["label"]}"
      end

      action.apply_decision!(value: value, source: :user)
      if action.message
        ::MonitorChannel.broadcast_to(user, {
          id:      :familiar,
          channel: :familiar,
          data:    { kind: :message, message: action.message.reload.as_wire },
        })
      end
      case action.talent_name
      when ::Familiar::TimerCycle::TALENT_NAME then ::Familiar::TimerCycle.tapped!(action)
      when ::Familiar::RotationTimer::TALENT_NAME then ::Familiar::RotationTimer.tapped!(action)
      end
      "Answered"
    end
  end
end

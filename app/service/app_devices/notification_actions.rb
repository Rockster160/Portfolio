module AppDevices
  # The buttons a native notification carries, so a question can be answered
  # from the lock screen. Each comes back as an `answer` submission, which
  # AppDevices::Answer turns into the same thing the button in the thread does.
  #
  # Only shapes a single tap can settle get buttons. A checklist, a form with
  # several fields or a multi-select opens the app instead.
  module NotificationActions
    module_function

    # iOS shows at most this many actions under a notification.
    MAX = 4
    SINGLE_TAP_SUMMONS_TYPES = %w[choices select chips scale checkbox].freeze
    # Cards whose buttons are pressed by id (AppDevices::Answer::BUTTON_HANDLERS).
    BY_ID = [
      Familiar::MessageButtons::TALENT_NAME,
      Familiar::CallAsk::TALENT_NAME,
      FeatureBuilder::QuestionCard::TALENT_NAME,
    ].freeze

    def for_message(message)
      meta = message.metadata.is_a?(Hash) ? message.metadata : {}
      request_id = meta["action_request_id"]
      return {} if request_id.blank? || meta["multi_select"] || meta["action_state"] != "pending"

      buttons = Array(meta["buttons"]).first(MAX)
      return {} if buttons.empty?

      by_id = BY_ID.include?(meta["talent_name"])
      return {} unless by_id || meta["kind"] == "action-request"

      actions = buttons.map { |button|
        value = by_id ? button["id"] : (button["value"] || button["label"])
        {
          id:          "action-#{value}",
          title:       (button["label"] || value).to_s,
          value:       value.to_s,
          destructive: button["variant"].to_s == "danger",
        }
      }
      { actions: actions, answer: { kind: :action, request_id: request_id } }
    end

    # A summons with one question a tap can answer becomes buttons; one asking
    # for words gets a reply field.
    def for_summons(summons)
      options = Array.wrap(summons.options).map { |option| option.to_h.stringify_keys }
      questions = options.reject { |option| %w[hidden hint].include?(option["type"].to_s) }
      unless questions.one?
        return shortcuts_for(summons, options).presence || prefilled_for(summons, questions)
      end

      question = questions.first
      answer = { kind: :summons, summons_id: summons.id, question: question["question"].to_s }
      type = question["type"].to_s

      if %w[text textarea number].include?(type)
        # Not "reply": that's the phone's own button for answering the familiar.
        reply = {
          id:          "prompt-reply",
          title:       "Reply",
          input:       true,
          placeholder: question["question"].to_s,
        }
        return { actions: [reply], answer: answer }
      end
      return {} unless SINGLE_TAP_SUMMONS_TYPES.include?(type)

      choices = choices_for(question)
      return {} if choices.empty? || choices.length > MAX

      {
        actions: choices.map { |choice|
          # The phone reads a button's value as text; a number or true in the
          # list would leave the notification with no buttons at all.
          { id: "choice-#{choice}", title: title_for(question, choice), value: choice.to_s }
        },
        answer:  answer,
      }
    end

    # A form of several questions can still be settled from the lock screen by
    # a shortcut on one of them, shown or hidden, which answers it alone.
    def shortcuts_for(summons, options)
      question = options.find { |option| Array(option["shortcuts"]).any? }
      return {} if question.nil?

      actions = Array(question["shortcuts"]).first(MAX).filter_map { |shortcut|
        shortcut = shortcut.to_h.stringify_keys
        value = shortcut["value"].to_s
        next if value.empty?

        { id: "choice-#{value}", title: shortcut["label"].to_s.presence || value, value: value }
      }
      return {} if actions.empty?

      answer = { kind: :summons, summons_id: summons.id, question: question["question"].to_s }
      { actions: actions, answer: answer }
    end

    # A form whose other questions already hold their answers ("Who did it?"
    # beside a time that's already right) is one tap from done, so the one
    # question a tap settles gets buttons, and a tap sends the rest as they
    # stand (see prefilled_answers).
    def prefilled_for(summons, questions)
      tappable = questions.select { |question| tappable?(question) }
      return {} unless tappable.one?

      question = tappable.first
      {
        actions: choices_for(question).map { |choice|
          { id: "choice-#{choice}", title: title_for(question, choice), value: choice.to_s }
        },
        answer:  {
          kind:       :summons,
          summons_id: summons.id,
          question:   question["question"].to_s,
          prefilled:  true,
        },
      }
    end

    # What the form would send untouched for every question but `except`: each
    # default, the ticked boxes of a row of them, and nothing for one left
    # empty.
    def prefilled_answers(summons, except:)
      Array.wrap(summons.options).each_with_object({}) { |option, answers|
        option = option.to_h.stringify_keys
        question = option["question"].to_s
        next if question.empty? || question == except.to_s || option["type"].to_s == "hint"

        value = option["default"].presence || Array(option["selected"]).presence
        answers[question] = value unless value.nil?
      }
    end

    def tappable?(question)
      return false unless SINGLE_TAP_SUMMONS_TYPES.include?(question["type"].to_s)

      choices_for(question).length.between?(1, MAX)
    end

    # A checkbox's answers are true and false, which read as Yes and No. A
    # choice with a label (a "Who did it?" chip) reads as it does on the form.
    def title_for(question, choice)
      return "Yes" if choice == true
      return "No" if choice == false

      question["labels"].to_h.stringify_keys[choice.to_s].presence || choice.to_s
    end

    def choices_for(question)
      case question["type"].to_s
      when "checkbox"
        [true, false]
      when "scale"
        min = question["min"].to_i
        max = (question["max"].presence || 5).to_i
        (min..max).to_a
      else
        Array(question["choices"] || question["options"]).map { |choice|
          choice.is_a?(Hash) ? (choice["value"] || choice["label"] || choice["name"]) : choice
        }.compact
      end
    end
  end
end

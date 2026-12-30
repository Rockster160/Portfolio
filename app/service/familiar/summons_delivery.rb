module Familiar
  # Puts a pending Summons into the familiar's thread as the editable form it already
  # knows how to be.
  #
  # A "Who did: Puppy Down?" summons is one dropdown and a timestamp that's
  # already right, and answering it in the app costs a notification, a tap
  # through to /summons, a page, and a submit. `answer_summons` has carried a
  # `:form` spec this whole time - the familiar fills a summons in and posts it as
  # widgets the person can correct - and nothing but a model turn could reach
  # it. This is the other door: the same form, posted the moment the summons
  # exists, with nothing filled in that wasn't already.
  #
  # No model call. There is nothing to reason about — the fields come from the
  # summons, the answer comes from the person, and asking a model to sit in the
  # middle of that would cost a turn to add nothing.
  module SummonsDelivery
    module_function

    # What a summons can END as, and what the settled form in the thread says it
    # was. Every other status (`load` above all, which fires on every page view)
    # leaves the form alone.
    ENDINGS = {
      "complete" => "Answered in the app ✓",
      "skip"     => "Skipped in the app ✓",
    }.freeze

    # A summons that is GONE. Not an ENDING, because a destroy reaches no invocation
    # bus — and it wins the race against the `skip` that `SummonsController` and
    # `skip_summons` fire immediately afterwards, since `after_destroy_commit`
    # runs first. So this has to be true of every door that deletes one: the
    # person dismissing it, the familiar skipping it for them, and a script removing a
    # question that turned out to be about something that never happened.
    # "Skipped in the app" would be a guess in the third case.
    DISCARDED = "No longer needed ✓".freeze

    # A summons the familiar posted can also be answered on its own page, and until it
    # settles here the thread still shows an open form for a question that has
    # no answer left to give. Tapping it got a bare "no pending summons" — the
    # refusal was right and it arrived far too late to be the explanation.
    #
    # Rides the Arcana invocation bus rather than a Summons callback so it covers
    # every door at once: the controller, a spell answering one, the familiar's own
    # talents. Bails on the scope, so it costs one comparison for everything else.
    def dispatch(user, scope, payload)
      return unless scope.to_s == "summons"

      status  = arcana_attr(payload, :status).to_s
      receipt = ENDINGS[status]
      return if receipt.nil?

      id = arcana_attr(payload, :id) || payload.try(:id)
      return if id.blank?

      # A skipped summons has no answer to fold in, so its form keeps whatever it
      # was showing and only stops being answerable.
      values = status == "complete" ? response_of(payload) : nil
      open_forms(user, id).each { |action|
        Familiar::FormAction.settle!(action, receipt: receipt, values: values)
        take_back!(user, action)
      }
      Familiar::SummonsQueue.advance!(user, Familiar::SummonsQueue.name_of(payload))
    rescue StandardError => e
      Rails.logger.warn("[Familiar::SummonsDelivery] settle failed: #{e.class}: #{e.message}")
      nil
    end

    # The one door `dispatch` can't cover. Destroying a record invokes no Arcana
    # scope, so a deleted summons leaves its form open in the thread pointing
    # at a row that is gone, and tapping it runs `answer_summons` against nothing.
    # An action can sit like that for days after its event is deleted by hand
    # from the Arcana editor.
    #
    # Hangs off a Summons callback for the same reason `dispatch` refuses to:
    # this is the ending that has no invocation to ride.
    def discard!(user, summons_id)
      return if user.nil? || summons_id.blank?

      open_forms(user, summons_id).each { |action|
        Familiar::FormAction.settle!(action, receipt: DISCARDED)
        take_back!(user, action)
      }
    rescue StandardError => e
      Rails.logger.warn("[Familiar::SummonsDelivery] discard failed: #{e.class}: #{e.message}")
      nil
    end

    # The same question was asked of someone else too, and they answered it.
    # Their answer goes into this copy's form, so it reads as what was decided
    # rather than as a question nobody needed.
    def answered_elsewhere!(summons, by:, values:)
      receipt = "Answered by #{summons.user.name_for(by)} ✓"
      open_forms(summons.user, summons.id).each { |action|
        Familiar::FormAction.settle!(action, receipt: receipt, values: values)
        take_back!(summons.user, action)
      }
    rescue StandardError => e
      Rails.logger.warn("[Familiar::SummonsDelivery] answered elsewhere failed: #{e.class}: #{e.message}")
      nil
    end

    # A settled form's push has nothing left to answer, so it comes off the
    # phone the moment the form does, under the tag `notify!` sent it with. Only
    # ever to the person the form was for, and silent: the web half refuses a
    # push with nothing to show.
    def take_back!(user, action)
      WebPushNotifications.send_to(user, { tag: "familiar-#{action.message_id}", dismiss: true }, channel: :familiar)
    rescue StandardError => e
      Rails.logger.warn("[Familiar::SummonsDelivery] take back failed: #{e.class}: #{e.message}")
    end

    # Pending forms in ANY of their threads pointing at this summons. Keyed on
    # the payload the form was posted with rather than on `merge_key`, which
    # only gets stored when the talent supersedes.
    def open_forms(user, summons_id)
      user.conversation_actions.where(
        talent_name: Familiar::FormAction::TALENT_NAME,
        state:       :pending,
      ).where(
        "talent_input->>'talent_name' = ? AND talent_input->'payload'->>'id' = ?",
        "answer_summons", summons_id.to_s
      )
    end

    # Invocation payloads arrive as the Summons itself carrying Arcana attrs (see
    # Castable#[]), and occasionally as a plain hash.
    def arcana_attr(payload, key)
      return payload[key] || payload[key.to_s] if payload.is_a?(Hash)

      payload.try(:[], key)
    end

    def response_of(payload)
      response = payload.is_a?(Hash) ? payload[:response] || payload["response"] : payload.try(:response)
      response.is_a?(Hash) ? response : nil
    end

    # Post `summons` as a form in the person's Familiar thread. Returns the
    # ConversationAction, or nil when there's nowhere to put it. Never raises: a summons
    # that doesn't reach the thread is still sitting in the app.
    def post!(user, summons)
      return nil unless deliverable?(user, summons)
      # Its turn comes when the one ahead of it is dealt with (SummonsQueue).
      return nil if Familiar::SummonsQueue.waiting?(summons)

      conversation = conversation_for(user)
      return nil if conversation.nil?

      action = Familiar::FormAction.post!(
        user:         user,
        conversation: conversation,
        talent:       Familiar::Talents[:answer_summons],
        payload:      { id: summons.id, answers: {} },
        # One form per summons however it got here, so a re-ask replaces the
        # question in the thread rather than stacking a second copy of it.
        merge_key:    "answer_summons:#{summons.id}",
      )
      notify!(user, action)
      action
    rescue StandardError => e
      Familiar::Errors.report(
        section:   "summons_delivery.post",
        exception: e,
        user:      user,
        extra:     { summons_id: summons&.id },
      )
      nil
    end

    # Ask out loud. A form posted from a TURN needs no push - they're looking at
    # the thread, they just spoke to it - but this one fires off an event nobody
    # is watching for, and a question nobody is told about is a question that
    # gets answered whenever they next happen to open the app. That's the whole
    # trade being made by not pushing it from the summons side.
    #
    # Presence is deliberately ignored, same as a reminder or a lookout: the chore
    # happened when it happened.
    def notify!(user, action)
      message = action&.message
      return if message.nil?
      # A form on the wall is answered by tapping the wall. Same rule as
      # MessageNotifier: the kiosk never pushes.
      return if message.conversation&.silent?

      # The message body IS the question ("Who did: Puppy Down?"), and the OS
      # already shows the app's name and icon around it, so nothing is added here.
      push = { title: message.body.to_s.truncate(160), tag: "familiar-#{message.id}", users: [user] }
      # Answer buttons for the phone app, when a tap is enough to answer it.
      summons = Summons.find_by(id: action.talent_input.to_h.dig("payload", "id"))
      actions = summons ? ::AppDevices::NotificationActions.for_summons(summons) : {}
      push[:data] = actions if actions.present?
      WebPushNotifications.send_to_familiar(**push)
    rescue StandardError => e
      Rails.logger.warn("[Familiar::SummonsDelivery] notify failed: #{e.class}: #{e.message}")
    end

    # The step the summons's own page runs as it opens: `summons:load`, which a
    # spell is attuned to, to fill in what is only known now. Inline, so the summons
    # is current by the time this returns.
    def load!(user, summons)
      data = ::Tokenizing::InvokeData.parse(summons.params || {}, as: user)
      ::Arcana.invoke(user, :summons, summons.with_arcana_attrs(state: :load, data: data), auth: :invoke)
      summons.reload
    end

    def deliverable?(user, summons)
      return false if user.nil? || summons.nil? || summons.response.present?

      Familiar::Features.enabled?(user, :summons)
    end

    # Their newest live Familiar thread, which is the one they're actually reading.
    # A form posted into an archived thread is a form nobody sees, and there's
    # no point starting a thread for it either - somebody with no companion is
    # answering this in the app.
    def conversation_for(user)
      Conversation.for_self_initiated(user)
    end
  end
end

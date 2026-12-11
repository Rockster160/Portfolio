module Familiar
  # Getting a written-down gap in front of the one person who can close it.
  #
  # A companion filing one is the easy half. The hard half is that the person
  # who hit the wall is usually not the person who can do anything about it, so
  # the list it lands on is only useful if it reaches the owner. So it's
  # delivered, once, as a message from their own companion rather than parked
  # somewhere to be found later, and that message is where it's decided:
  # Approve plans it, Open feature goes to its row, and a reply to it starts a
  # Feature Builder on it with the reply as notes.
  module FeatureRequests
    module_function

    # How many to hand the model when it asks. Enough to answer "what have
    # people been asking for", short enough that it isn't a report.
    CONTEXT_LIMIT = 12

    # The card's buttons ride a ConversationAction under this name, drawn and pressed
    # the way a spell's message buttons are.
    TALENT_NAME = "familiar_feature_request".freeze

    APPROVE = 1
    OPEN    = 2

    # What the card says in place of its buttons once the request has moved.
    OUTCOMES = {
      open:     "Open",
      planned:  "Approved ✓",
      shipped:  "Shipped ✓",
      declined: "Declined",
    }.freeze

    def notify_owner!(request)
      return false unless request.notify_owner?

      owner = FeatureRequest.owner
      convo = Familiar::CompanionRelay.conversation_for(owner)
      return false if convo.nil?

      own = request.user_id == owner.id
      who = own ? "You" : request.user.first_name
      text = "📮 #{who} asked for something I couldn't do: **#{request.title}**\n\n#{request.body}"
      message = Familiar::CompanionDelivery.deliver_plain(
        user:         owner,
        conversation: convo,
        text:         text,
        metadata:     {
          "kind"               => "familiar",
          "source"             => "feature_request",
          "feature_request_id" => request.id,
        },
        push_title:   "#{own ? "Feature request" : request.user.first_name}: #{request.title}",
      )
      attach_card!(message, request)
      true
    rescue StandardError => e
      # The row is written either way. A delivery that fails must not take the
      # request down with it — the whole point is that the gap stops being lost.
      Familiar::Errors.report(section: "feature_requests.notify", exception: e, user: request.user)
      false
    end

    # Approve settles the card; Open feature is a link, so it stays under the
    # card once the request has moved. Never expires: the request waits on the
    # owner for as long as it takes them to get to it.
    def attach_card!(message, request)
      buttons = [
        { "id" => APPROVE, "label" => "Approve", "variant" => "primary" },
        { "id" => OPEN,    "label" => "Open feature", "url" => url(request) },
      ]
      action = ::ConversationAction.create!(
        user:          message.user,
        conversation:  message.conversation,
        message:       message,
        kind:          :custom,
        talent_name:   TALENT_NAME,
        multi_select:  false,
        buttons:       buttons,
        talent_input:  { "feature_request_id" => request.id },
        never_expires: true,
      )
      message.update!(metadata: message.metadata.to_h.merge(
        "talent_name"       => TALENT_NAME,
        "action_request_id" => action.request_id,
        "action_kind"       => "custom",
        "action_state"      => "pending",
        "multi_select"      => false,
        "buttons"           => buttons,
      ))
      Familiar::MessageButtons.broadcast!(message)
      action
    end

    def url(request)
      Rails.application.routes.url_helpers.system_feature_requests_path(anchor: "fr-#{request.id}")
    end

    # A button that is pressed rather than followed, so a link's id can't be
    # posted as a press.
    def button_for(action, value)
      Array(action.buttons).find { |button|
        button["url"].blank? && button["id"].to_s == value.to_s
      }
    end

    # Approve, already recorded on the action by the caller. Planning it
    # repaints the card on its own; a request that had already moved only needs
    # the card to say where it is.
    def tapped!(action, _button, _presser)
      request = FeatureRequest.find_by(id: action.talent_input.to_h["feature_request_id"])
      if request.nil?
        return Familiar::MessageButtons.outcome!(action.message, "No longer on the list")
      end
      return request.update!(status: :planned) if request.status_open?

      repaint!(request)
    end

    # Every card sent for the request, settled and showing its status. One still
    # waiting on an open request keeps its buttons.
    def repaint!(request)
      cards(request).find_each { |action|
        next if action.pending? && request.status_open?

        action.apply_decision!(value: "settled", source: :system) if action.pending?
        Familiar::MessageButtons.outcome!(action.message, OUTCOMES[request.status.to_sym])
      }
    rescue StandardError => e
      Familiar::Errors.report(section: "feature_requests.repaint", exception: e, user: request.user)
    end

    def cards(request)
      scope = ::ConversationAction.where(talent_name: TALENT_NAME).includes(:message)
      scope.where("talent_input->>'feature_request_id' = ?", request.id.to_s)
    end

    # The request a reply in the owner's thread is aimed at: the card it was
    # sent as. Nobody else can build, so nobody else's reply is one.
    def replied_to(user, message)
      return nil unless user.present? && user.id == FeatureRequest.owner&.id

      metadata = message.metadata.to_h
      return nil unless metadata["source"] == "feature_request"

      FeatureRequest.find_by(id: metadata["feature_request_id"])
    end

    # A reply to a request's card. With a build already going it is more for
    # that build; otherwise it starts one from the request with the reply as
    # its notes, and the builder works out what exists and what to change.
    # The reply carries the build either way, so a reply to it reaches the same
    # session.
    def reply!(request, message)
      build = request.latest_build
      if build && !build.status_finished? && !build.status_failed?
        carry!(message, build)
        return ::FeatureBuilder.answer_from_thread!(build, message)
      end

      unless request.buildable?
        ::FeatureBuilder.say(
          message.conversation,
          "**#{request.title}** is already #{request.status}, so there's nothing to build.",
        )
        return nil
      end

      build = ::FeatureBuilder.start_from_request!(
        request,
        user:                  message.user,
        notes:                 message.body,
        attachment_signed_ids: message.files.blobs.map(&:signed_id),
      )
      carry!(message, build) if build
      build
    rescue StandardError => e
      Familiar::Errors.report(section: "feature_requests.reply", exception: e, user: message.user)
      ::FeatureBuilder.say(
        message.conversation,
        "Couldn't start a build for **#{request.title}**.",
      )
      nil
    end

    def carry!(message, build)
      message.update!(metadata: message.metadata.to_h.merge("feature_build_id" => build.id))
    end

    # What's on the list, for `get_context`. Everyone sees their OWN; the owner
    # sees the house's, because they're the one who'd act on any of it.
    def context_for(user)
      scope = FeatureRequest.live.recent
      scope = (user&.id == FeatureRequest.owner&.id ? scope : scope.where(user_id: user&.id))

      scope.limit(CONTEXT_LIMIT).includes(:user).map { |row|
        {
          id:     row.id,
          title:  row.title,
          who:    row.user&.first_name,
          status: row.status,
          asked:  row.created_at.to_date.to_s,
        }
      }
    rescue StandardError => e
      Familiar::Errors.report(section: "feature_requests.context", exception: e, user: user)
      []
    end
  end
end

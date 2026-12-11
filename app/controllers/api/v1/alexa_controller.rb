class Api::V1::AlexaController < Api::V1::BaseController
  skip_before_action :verify_authenticity_token
  skip_before_action :authorize_user
  # Spoken words are the person's own, so Incantation opens them as words rather
  # than this request opening them as an API call.
  skip_around_action :open_interaction
  before_action :authorize_alexa_user!

  def alexa
    return render json: alexa_response("No command found") if alexa_command.blank?

    Notify.say("Alexa via #{@current_user&.username}: #{alexa_command}") unless alexa_command.starts_with?("log")
    response = Incantation.speak(@current_user, alexa_command)

    render json: alexa_response(response.presence || true)
  end

  private

  def alexa_command
    slots = params.dig(:request, :intent, :slots)
    return if slots.blank?

    [slots.dig(:control, :value), slots.dig(:device, :value)].compact.join(" ")
  end

  def alexa_response(words)
    speech = (
      if words == true
        {
          type: "SSML",
          ssml: "<speak><audio src=\"soundbank://soundlibrary/ui/gameshow/amzn_ui_sfx_gameshow_neutral_response_01\"/></speak>",
        }
      else
        words = words.to_s.presence || "No response from Incantation"
        {
          type: "PlainText",
          text: words.split("\n").first(2).join(": "), # Only return the first item
        }
      end
    )
    {
      version:  "1.0",
      # sessionAttributes: {
      #   key: "value"
      # },
      response: {
        outputSpeech:     speech,
        # card: {
        #   type: "Standard",
        #   title: "Title of the card",
        #   text: "Text content for a standard card",
        #   image: {
        #     smallImageUrl: "https://url-to-small-card-image...",
        #     largeImageUrl: "https://url-to-large-card-image..."
        #   }
        # },
        # reprompt: {
        #   outputSpeech: {
        #     type: "PlainText",
        #     text: "Plain text string to speak",
        #     playBehavior: "REPLACE_ENQUEUED"
        #   }
        # },
        # directives: [
        #   {
        #     type: "InterfaceName.Directive"
        #     (...properties depend on the directive type)
        #   }
        # ],
        shouldEndSession: true,
      },
    }
  end

  def authorize_alexa_user!
    token = params.dig(:session, :user, :accessToken)
    return render_unauthorized unless token

    access_token = ::Doorkeeper::AccessToken.find_by(token: token)

    if access_token&.accessible? && !access_token.expired? && !access_token.revoked?
      @current_user = ::User.find_by(id: access_token.resource_owner_id)
      render_unauthorized unless @current_user
    else
      render_unauthorized
    end
  end

  def render_unauthorized
    render json: { error: "Unauthorized" }, status: :unauthorized
  end
end

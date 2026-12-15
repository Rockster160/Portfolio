class SpeakController < ApplicationController
  skip_before_action :verify_authenticity_token
  before_action :authorize_admin

  def create
    if parsed_message.is_a?(Hash)
      handle_message(parsed_message)
    elsif parsed_message.is_a?(Array)
      parsed_message.each { |msg| handle_message(msg) if msg.squish.present? }
    else
      handle_message(parsed_message)
    end

    if @responding_alexa
      render json: alexa_response(@words)
    else
      render plain: @response
    end
  rescue StandardError => e
    SlackNotifier.err(e, user: current_user)
    render plain: "Unable to complete your request. Something went wrong."
  end

  private

  # A /speak body is always words a person sent, even from a button panel holding an API key,
  # so it is something a dispel can pick.
  def interaction_source = :words

  def handle_message(msg)
    msg = case msg
    when Hash
      slots = msg&.dig(:request, :intent, :slots)
      if slots.present?
        @responding_alexa = true
        [slots&.dig(:control, :value), slots&.dig(:device, :value)].compact.join(" ")
      else
        handle_data(msg)
        return @words = "Handling it. #{msg}"
      end
    else
      msg
    end

    msg = msg.gsub(/^\s*log log\b/i, "Log")
    @response = Incantation.speak(current_user, msg)
    list, item = @response&.split("\n")&.first(2)
    if item.blank?
      @words = list
    elsif msg.downcase.starts_with?("remove")
      @words = "Removed #{item} from #{list}"
    else
      @words = "Added #{item} to #{list}"
    end
  end

  def parsed_message
    @parsed_message ||= (
      begin
        cmd = params[:message].presence || params[:command].presence || request.raw_post.presence || ""
        if cmd.blank?
          ""
        elsif cmd.exclude?("{")
          cmd.split("|")
        else
          JSON.parse(cmd, symbolize_names: true)
        end
      rescue JSON::ParserError
        cmd
      end
    )
  end

  def handle_data(data)
    coord = data[:location]&.map(&:to_f)
    coord&.tap { |loc| LocationCache.set(loc) }
    data[:bluetooth_connected]&.tap { |bool| LocationCache.set_driving(bool, coord: coord) }
  end

  def alexa_response(words)
    words = words.to_s.presence || "No response from Incantation"
    {
      version:  "1.0",
      # sessionAttributes: {
      #   key: "value"
      # },
      response: {
        outputSpeech:     {
          type: "PlainText",
          text: words.split("\n").first(2).join("\n"), # Only return the first item
          # playBehavior: "REPLACE_ENQUEUED"
        },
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
end

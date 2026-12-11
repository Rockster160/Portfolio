module ApplicationCable
  class Channel < ActionCable::Channel::Base
    # Actions that only look - redraw a view, keep presence - and so are never
    # something a person did, even when the redraw casts a spell.
    class_attribute :passive_actions, instance_writer: false, default: []

    def subscribed
      super
      ::PrettyLogger.info("\e[35m[WS:SUB] #{self.class.name} | user=#{current_user&.username || "guest"} | params=#{params.except(:channel).to_json}\e[0m")
    end

    # A message over a socket (a list tick, a dashboard press) is a person in
    # the app, the same as a request.
    def perform_action(data)
      user = connection.try(:current_user)
      return super if !user.is_a?(::User) || user.guest?
      return super if passive_actions.include?(data["action"].to_s)

      ::Interaction.open(user, source: interaction_source(data)) { super }
    end

    def pretty_log_data(data)
      identifier = (
        if current_user
          "\e[36m[#{current_user.try(:username).presence || "User #{current_user.try(:id)}"}]"
        else
          "\e[31m[?]"
        end
      )
      ::PrettyLogger.info("\e[35m[WS]#{identifier}\n\e[0m#{PrettyLogger.pretty_message(data.deep_symbolize_keys)}")
    end

    private

    # Private, because every public method on a channel is an action a client
    # can call. A channel devices talk on answers per message.
    def interaction_source(_data)
      :app
    end
  end
end

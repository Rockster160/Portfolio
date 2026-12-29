module ApplicationCable
  class Connection < ActionCable::Connection::Base
    identified_by :current_user, :current_avatar

    def connect
      self.current_user = find_verified_user
      self.current_avatar = find_avatar # Only if in LittleWorld
      logger.add_tags "ActionCable", current_user.try(:username) || "Guest"
    end

    protected

    def find_verified_user # this checks whether a user is authenticated
      user = user_from_mac_agent_secret || user_from_headers
      return user if user
      return reject_unauthorized_connection if cookies.nil? # Cookies are undefined in broadcasts

      # The session first, as a page reads it, so the socket is never someone
      # other than the person the page was drawn for. Only a SIGNED cookie
      # after it: a bare id in a cookie is whatever the client wants it to be.
      current_user_id = user_id_from_session.presence || cookies.signed[:current_user_id].presence
      current_user_id ||= AppDevice.user_id_for(cookies.signed[:app_device_id])
      user = User.find_by(id: current_user_id) if current_user_id.present?
      return user if user

      reject_unauthorized_connection
    end

    # The session cookie is domain-scoped (session_store.rb sets
    # `domain: :all`), so a page on whisper.ardesian.com connecting to
    # wss://ardesian.com/cable still brings it.
    def user_id_from_session
      session_key = Rails.application.config.session_options[:key]
      session = cookies.encrypted[session_key]
      session.is_a?(::Hash) ? (session["current_user_id"] || session[:current_user_id]) : nil
    rescue StandardError
      nil
    end

    # ws://url/cable?Authorization="Bearer <raw_api_key>"
    # ws://url/cable headers: { Authorization: "Bearer <b64(username:password)>" }
    # Had issues where some clients were mixing up bearer vs basic, so the
    # prefix is ignored and both are tried.
    #
    # API KEY FIRST, and that order is the whole point. This used to decide by
    # base64-decoding the token and asking whether the result contained a colon
    # — but an API key is hex, and hex decodes to arbitrary bytes, so roughly
    # one key in eight decodes to something with a colon in it and was handed to
    # basic auth instead. Not a flake in the usual sense: whether a given key
    # can ever open a socket is fixed at the moment it's generated, and one that
    # can't never will. AuthHelper#user_from_auth_string was fixed for exactly
    # this and carries the same note; this copy was missed.
    def user_from_headers
      raw_auth = request.headers["HTTP_AUTHORIZATION"] || request.parameters["Authorization"]
      return if raw_auth.blank?

      type, auth_string = raw_auth.split(" ", 2)
      token = auth_string.presence || type

      return AppDevice.authenticate(token)&.user if AppDevice.token?(token)

      ApiKey.authenticate(token)&.user || user_from_basic(token)
    rescue StandardError
      # NoMethodError might get thrown if the raw_auth is not b64
      nil
    end

    # The Mac Mini dashboard (MiniDashboardChannel) comes with the Mac agent's secret, as it does to
    # GET /webhooks/familiar/needs_you, and is the owner.
    def user_from_mac_agent_secret
      secret = request.headers["HTTP_X_MAC_AGENT_SECRET"]
      User.me if secret.present? && MacAgent.valid_secret?(secret)
    end

    def user_from_basic(token)
      decoded = Base64.decode64(token.to_s)
      return nil unless decoded.include?(":")

      User.auth_from_basic(decoded)
    end

    def find_avatar
      Avatar.find_by(uuid: cookies.signed[:avatar_uuid])
    end
  end
end

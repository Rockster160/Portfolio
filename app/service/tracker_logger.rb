module TrackerLogger
  module_function

  def log_request(request, user=nil)
    return unless trackable?(request)

    filtered_params = filter_hash(request.env["action_dispatch.request.parameters"])
    ip_address = request.try(:remote_ip)

    LogTracker.create(
      user_agent:  request.user_agent,
      ip_address:  ip_address,
      # Stamped from the IpVisit upsert rather than derived here, so the row
      # keeps the count as it stood at request time without reading the log.
      ip_count:    ::IpVisit.record!(ip_address),
      http_method: request.env["REQUEST_METHOD"],
      url:         request.env["REQUEST_PATH"],
      params:      filtered_params,
      headers:     request&.headers&.env&.reject { |key| key.to_s.include?(".") },
      body:        request.try(:raw_post).inspect.presence || request.try(:body).inspect.presence,
      user_id:     user.try(:id),
    )
  end

  def trackable?(request)
    return false unless Rails.env.production?
    return false if request.env["REQUEST_PATH"]&.include?("log_tracker")
    # TODO: Should check Dashboard UserAgent -- OR! Include some kind of param/token/header
    #   that disables the log tracker
    return false if request.env["REQUEST_PATH"] == "/webhooks/local_ping"
    return false if request.env["REQUEST_PATH"] == "/webhooks/proxy_heartbeat"
    return false if request.env["REQUEST_PATH"] == "/webhooks/report"
    # GitHub sends every event on the repo, a burst of large payloads per push,
    # and the Mini reports its Claude sessions every two minutes while any run.
    return false if request.env["REQUEST_PATH"] == "/webhooks/github"
    return false if request.env["REQUEST_PATH"] == "/webhooks/familiar/claude_sessions"
    return false if request.env["REQUEST_PATH"] == "/printer_control"

    true
  end

  def filter_hash(hash)
    new_hash = hash.deep_dup
    dangerous_keys = new_hash.keys.grep(/password/)
    dangerous_keys.each { |k|
      new_hash[k].is_a?(String) ? new_hash[k] = "[[FILTERED PASSWORD]]" : nil
    }
    new_hash.each do |hash_key, hash_val|
      new_hash[hash_key] = filter_hash(new_hash[hash_key]) if hash_val.is_a?(Hash)
    end
    new_hash
  end
end

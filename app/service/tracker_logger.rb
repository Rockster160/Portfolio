module TrackerLogger
  module_function

  def log_request(request, user=nil)
    return unless trackable?(request)

    ip_address = request.try(:remote_ip)
    clean = ::RequestRedactor.row(
      headers: request.env.reject { |key| key.to_s.include?(".") },
      params:  request.env["action_dispatch.request.parameters"],
      body:    request.raw_post,
      url:     request.env["REQUEST_PATH"],
    )

    LogTracker.create(
      user_agent:  request.user_agent,
      ip_address:  ip_address,
      # Stamped from the IpVisit upsert rather than derived here, so the row
      # keeps the count as it stood at request time without reading the log.
      ip_count:    ::IpVisit.record!(ip_address),
      http_method: request.env["REQUEST_METHOD"],
      url:         clean[:url],
      params:      clean[:params],
      headers:     clean[:headers],
      body:        clean[:body].inspect,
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
end

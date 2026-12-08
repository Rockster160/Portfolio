# Puts hass-config's master live on the Pi, the way the repo's own
# deploy-trigger and restart-trigger do: Home Assistant pulls it, then reloads
# its YAML, or restarts for the config it only reads at startup. The Pi's
# address and token are the ones the HASS Jil functions use.
module HassDeploy
  module_function

  class Failed < StandardError; end

  # The YAML a reload picks up again.
  RELOADS = %i[automation script scene].freeze
  # The pull carries on on the Pi after its service call answers.
  PULL_SETTLE = 3
  # Home Assistant still answers for a moment after it's told to restart, so
  # asking straight away would read it as back.
  SHUTDOWN_GRACE = 3
  BACK_WITHIN = 120
  BACK_POLL = 2
  # A restart drops the connection as Home Assistant shuts down, so a gateway
  # error is it saying yes.
  RESTARTING = [502, 504].freeze
  TIMEOUT = 10
  PING_TIMEOUT = 3

  def call(user, restart: false)
    base, headers = Undo::Devices::Hass.connection(user)
    raise Failed, "Home Assistant isn't set up on this account" if base.nil?

    service!(base, headers, :shell_command, :git_pull)
    sleep(PULL_SETTLE)
    return restart!(base, headers) if restart

    RELOADS.each { |domain| service!(base, headers, domain, :reload) }
  end

  def service!(base, headers, domain, service)
    post(base, headers, domain, service)
  rescue RestClient::ExceptionWithResponse => e
    raise Failed, "#{domain}.#{service} answered #{e.http_code}" if e.http_code

    raise Failed, "#{domain}.#{service} got no answer"
  rescue RestClient::Exception, SystemCallError, SocketError
    raise Failed, "couldn't reach Home Assistant for #{domain}.#{service}"
  end

  def restart!(base, headers)
    begin
      post(base, headers, :homeassistant, :restart)
    rescue RestClient::ExceptionWithResponse => e
      code = e.http_code
      raise Failed, "the restart answered #{code}" if code && RESTARTING.exclude?(code)
    rescue RestClient::Exception, SystemCallError
      nil
    end

    sleep(SHUTDOWN_GRACE)
    deadline = BACK_WITHIN.seconds.from_now
    until up?(base, headers)
      if Time.current > deadline
        raise Failed, "it didn't come back within #{BACK_WITHIN / 60} minutes of restarting"
      end

      sleep(BACK_POLL)
    end
  end

  def up?(base, headers)
    RestClient::Request.execute(
      method:  :get,
      url:     "#{base}/api/",
      headers: headers,
      timeout: PING_TIMEOUT,
    )
    true
  rescue RestClient::Exception, SystemCallError, SocketError
    false
  end

  def post(base, headers, domain, service)
    RestClient::Request.execute(
      method:  :post,
      url:     "#{base}/api/services/#{domain}/#{service}",
      payload: "{}",
      headers: headers,
      timeout: TIMEOUT,
    )
  end
end

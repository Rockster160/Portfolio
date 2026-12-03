class MonitorChannel < ApplicationCable::Channel
  self.passive_actions = %w[refresh resync watch watch_heartbeat unwatch presence]

  # How often a window on Byte is pinged, and how long it counts as looking
  # once it stops answering. The browser answers a socket ping by itself while
  # the page runs, and stops once the OS suspends it or the network drops.
  PRESENCE_PING = 5.seconds
  PRESENCE_TTL = 20.seconds

  periodically every: PRESENCE_PING do
    keep_presence
  end

  # def self.send_error(user, task_id)
  #   broadcast_to(
  #     user,
  #     id: task_id,
  #     result: "[ico fa-exclamation font-size: 72px; color: red;]\nMonitor not found",
  #     error: true
  #   )
  # end

  def subscribed
    stream_for current_user

    kick_whisper_refresh if params[:page].to_s.start_with?("/whisper")

    return unless current_user.me?

    last_sha = ::DataStorage[:last_sha]
    if last_sha != COMMIT_SHA
      ::DataStorage[:last_sha] = COMMIT_SHA
      ::Jil.trigger(User.me, :startup, { sha: COMMIT_SHA })
      ::Jarvis.say("Subscribed: Updated SHA")
    end
  end

  def broadcast(data)
    # This sends messages from Monitor JS to Socket listeners
    data.delete("action") # Action is `broadcast`
    channel = data.delete("channel")
    return unless current_user.present? && channel.present?

    SocketChannel.send_to(current_user, channel, data)
  end

  def execute(data) # Runs task with executing:true
    ::Jil.trigger(
      current_user, :monitor, with_channel(data).merge({ execute: true }),
      auth: :userpass, auth_id: current_user.id
    )
  end

  def refresh(data) # Runs task with executing:false
    ::Jil.trigger(
      current_user, :monitor, with_channel(data).merge({ refresh: true }),
      auth: :userpass, auth_id: current_user.id
    )
  end

  def resync(data) # Pulls most recent result without Running
    ::Jil.trigger(
      current_user, :monitor, with_channel(data).merge({ resync: true }),
      auth: :userpass, auth_id: current_user.id
    )
  end

  # `bin/watch_trigger` registers an ephemeral listener watch and gets an ack
  # transmitted back to just this subscription; the eventual hit rides a
  # regular MonitorChannel broadcast (see TerminalWatch#broadcast!).
  def watch(data)
    data = data.symbolize_keys
    listener = data[:listener].to_s
    watch_id = data[:watch_id].to_s
    return if listener.blank? || watch_id.blank?

    (@watch_ids ||= []) << watch_id unless @watch_ids&.include?(watch_id)
    scope = ::TerminalWatch.register(current_user, watch_id, listener)
    transmit({ id: :"terminal-watch", type: :ack, watch_id: watch_id, listener: listener, scope: scope })
  end

  def watch_heartbeat(data)
    ::TerminalWatch.heartbeat(current_user, data.symbolize_keys[:watch_id].to_s)
  end

  def unwatch(data)
    watch_id = data.symbolize_keys[:watch_id].to_s
    @watch_ids&.delete(watch_id)
    ::TerminalWatch.unregister(current_user, watch_id)
  end

  # Byte saying whether this window is on screen, so a push to the same device
  # is held while it is. Keyed by the push subscription the window holds: a
  # window with none can't be pushed to, so it says nothing.
  def presence(data)
    forget_presence
    data = data.symbolize_keys
    return unless data[:state].to_s == "visible" && current_user&.me?

    endpoint = data[:endpoint].to_s.strip
    return if endpoint.blank?

    sub = current_user.push_subs.for_channel(:byte).find_by(endpoint: endpoint)
    return if sub.nil?

    @presence_key = ::ByteNotifier.presence_key(current_user, sub)
    @answered_at = Time.current
    keep_presence
  end

  def unsubscribed
    Array(@watch_ids).each { |wid| ::TerminalWatch.unregister(current_user, wid) }
    forget_presence
  end

  private

  # Refreshes the key while the socket keeps answering pings, and lets it lapse
  # once it stops. Without a driver to ping, an open socket is taken at its word.
  def keep_presence
    return if @presence_key.nil?

    driver = socket_driver
    @answered_at = Time.current if driver.nil?
    return if Time.current - @answered_at > PRESENCE_PING * 2

    Rails.cache.write(@presence_key, Time.current.to_i, expires_in: PRESENCE_TTL)
    driver&.ping(Time.current.to_f.to_s) { @answered_at = Time.current }
  end

  def forget_presence
    Rails.cache.delete(@presence_key) if @presence_key
    @presence_key = nil
  end

  def socket_driver
    socket = connection.instance_variable_get(:@websocket)&.possible?
    socket&.instance_variable_get(:@driver)
  end

  def kick_whisper_refresh
    ::Jil.trigger(
      User.me, :monitor,
      { channel: "whisper-durations", refresh: true },
      auth: :userpass, auth_id: current_user.id
    )
  end

  # Quick-actions widgets only know their `id`; the Task listener fast-path
  # for `monitor::<name>` matches on `trigger_data[:channel]`. Default it
  # from `id` so resync/refresh/execute from any client routes to the
  # right task instead of silently missing.
  def with_channel(data)
    sym_data = data.symbolize_keys
    sym_data[:channel] ||= sym_data[:id]
    sym_data
  end
end

# What a press queued on a wall tablet means once it reaches the server.
#
# A press is written down on the device before it's sent and may land minutes
# or days later, so it carries the moment it was pressed. A tablet whose battery
# ran flat boots with its clock in the past and may have no internet to correct
# it, so a stamp is only as good as that clock: see hearth_app.js#deviceClock.
module HearthSync
  module_function

  # A pressed-at further ahead than this is a clock running fast, not a press
  # from the future.
  FUTURE_SLACK = 5.minutes

  # When the press happened, from the request's params:
  #   client_pressed_at  { at, elapsed_ms, boot_id, trusted } stamped at the press
  #   client_sent_clock  the same, stamped as the request went out
  #   legacy             a bare ISO time, from a client that predates the stamps
  # Nil when the request says nothing, so the caller decides (usually now).
  #
  # An untrusted clock is corrected from the server's: when the press and the
  # send happened in the same boot, the time between them is the difference in
  # how long the device had been on, which no clock change moves. Across a
  # reboot there is nothing to measure from, so the press counts as now.
  def pressed_at(params, legacy: nil, now: Time.current)
    pressed = stamp(params[:client_pressed_at])
    return parse(legacy, now: now) if pressed.nil?
    return parse(pressed[:at], now: now) || now if trusted?(pressed)

    sent = stamp(params[:client_sent_clock])
    gap_ms = elapsed_gap(pressed, sent)
    return now if gap_ms.nil?

    now - (gap_ms / 1000.0).seconds
  end

  def stamp(raw)
    hash = raw.respond_to?(:to_unsafe_h) ? raw.to_unsafe_h : raw
    return nil unless hash.is_a?(Hash)

    hash.to_h.symbolize_keys
  end

  def trusted?(stamp)
    stamp[:trusted].to_s != "false"
  end

  def elapsed_gap(pressed, sent)
    return nil if sent.nil? || pressed[:boot_id].blank? || pressed[:boot_id].to_s != sent[:boot_id].to_s
    return nil if pressed[:elapsed_ms].blank? || sent[:elapsed_ms].blank?

    gap = sent[:elapsed_ms].to_i - pressed[:elapsed_ms].to_i
    gap.negative? ? nil : gap
  end

  def parse(raw, now:)
    return nil if raw.blank?

    at = Time.iso8601(raw.to_s)
    at > now + FUTURE_SLACK ? now : at
  rescue ArgumentError
    nil
  end

  # A press that only RUNS something (a spell, a ritual) has nothing of its own
  # to dedupe on, so a replay after a lost answer would run it twice. The press
  # claims its mutation id first; nil means there's no id to claim and it runs.
  def first_press?(mutation_id, kind:)
    return true if mutation_id.blank?

    OnceKey.claim("press:#{kind}:#{mutation_id}")
  end
end

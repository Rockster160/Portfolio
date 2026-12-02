class Jil::Methods::Reading < Jil::Methods::Base
  # A reading comes back as a Hash: key, value, recorded_at, last_seen_at,
  # count. There is no Reading object to call methods on.
  def cast(value)
    value.respond_to?(:to_h) ? value.to_h : value
  end

  # Writes through the key's rule; the task that ran it is remembered on the
  # key, so the settings page can name where it comes from. A missing value
  # records nothing and returns nil, so a field the source left out this time
  # needs no guard in the task.
  def record(key, value, at=nil)
    at = (@jil.cast(at, :Date) if at.present?)
    result = ::Readings::Record.call(@jil.user, key, value, at: at, writer: @jil.execution&.task)
    result&.reading&.to_h
  rescue ::Readings::Invalid => e
    raise ::Jil::ExecutionError, e.message
  end

  # The open row's value: the latest thing recorded at this exact key.
  def latest(key)
    keys.find_by(key: key.to_s.strip)&.open_reading&.value
  end

  # Every row touching the window, oldest first, across a prefix's keys too.
  def between(key, from, to)
    from = @jil.cast(from, :Date)
    to = @jil.cast(to, :Date)
    scoped = ::Reading.where(reading_key: keys.under(key)).overlapping(from..to)
    scoped.includes(:reading_key).chronological.map(&:to_h)
  end

  private

  def keys
    ::ReadingKey.where(user: @jil.user)
  end
end

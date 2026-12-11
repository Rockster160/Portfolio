class Arcana::Runes::Monitor < Arcana::Runes::Base
  def self.widget_key(user, channel)
    "monitor:last:#{user.id}:#{channel}"
  end

  def transmute(value)
    @casting.transmute(value, :Hash)
  end

  # [Monitor]
  #   #loading(String:UUID)
  #   #broadcast(String:UUID content(MonitorData))
  # *[MonitorData]
  #   #content(Text)
  #   #timestamp(Date|Boolean)
  #   #blip(Numeric?)
  #   #data(Hash)

  def loading(name, bool)
    broadcast_to_all_users(addressed(name, { id: name, channel: name, loading: bool }))
    { id: name, channel: name }
  end

  def broadcast(name, param_blocks, loading)
    data = param_blocks.inject({}) { |acc, hash| acc.merge(hash) }.deep_symbolize_keys
    data[:id] = name
    data[:channel] = name
    data[:timestamp] = (
      case data[:timestamp]
      when TrueClass then ::Time.current.to_i
      when FalseClass then false
      else data[:timestamp].to_i.then { |n| n.zero? ? ::Time.current.to_i : n }
      end
    )
    data[:loading] = loading

    broadcast_to_all_users(addressed(name, data))
    { id: name, channel: name }
  end

  def refresh(name, data)
    ::Arcana.invoke(
      @casting.user, :monitor,
      { id: name, channel: name, refresh: true }.reverse_merge(data.presence || {}),
      auth: :invoke, auth_id: @casting.spell&.id
    )
    { id: name, channel: name }
  end

  # [MonitorData]

  def content(text)
    { result: text }
  end

  def timestamp(val) # time | bool
    { timestamp: val }
  end

  def timestampFormat(val)
    { timestamp_format: val }
  end

  def blip(count)
    { blip: count&.zero? ? nil : count.to_s.first(3).presence }
  end

  def data(data={})
    { data: data }
  end

  private

  # A card that asked for its own view of a channel (a week back, a page in)
  # sends a `view` id with the ask; the answer on that same channel carries it
  # back, so only that card takes it and every other screen keeps what it was
  # showing. A broadcast on any other channel isn't the answer, and goes out
  # unaddressed.
  def addressed(name, data)
    input = @casting.input_data
    return data unless input.is_a?(::Hash)

    view = input[:view].presence
    return data if view.nil? || input[:channel].to_s != name.to_s

    data.merge(view: view.to_s)
  end

  # A socket only reaches screens that are open. A phone widget asks later, so
  # the last frame of each feed is kept for it to read, and the widget is told.
  def remember_for_widgets(users, data)
    # One card's own view isn't what the channel shows everywhere else.
    return if data[:loading] || data[:view]

    users.each { |user|
      ::Rails.cache.write(self.class.widget_key(user, data[:channel]), data, expires_in: 30.days)
    }
    ::AppPush.reload_widgets_later(users)
  end

  def broadcast_to_all_users(data)
    spell = @casting.broadcast_spell
    users = spell.present? ? spell.broadcast_users.to_a : [@casting.user]
    # Who the broadcast BELONGS to — the spell's owner, or the running user behind
    # a bare broadcast. A hearth decides a feed belongs on it by matching this
    # against its OWN owner, not its viewer: a shared hearth keeps showing the
    # owner's feeds to whoever opens it, while a different person's hearth that
    # merely watches the same group never picks them up. See familiar/hearth_scope.js.
    owner_id = spell&.user_id || @casting.user&.id
    stamped = data.merge(owner_id: owner_id)
    users.each { |user| ::MonitorChannel.broadcast_to(user, stamped) }
    remember_for_widgets(users, stamped)
    # A group a feed is aimed at becomes one a hearth can be pointed at.
    owner = spell&.user || @casting.user
    ::Familiar::HearthFeedGroups.remember!(owner, data[:data][:groups]) if data[:data].is_a?(Hash)
  end
end

class Arcana::Runes::ActionEvent < Arcana::Runes::Base
  PERMIT_ATTRS = [:name, :notes, :data, :timestamp].freeze

  def transmute(value)
    case value
    when ::Numeric then find(value)
    when ::ActionEvent then value
    when ::ActiveRecord::Relation then transmute(value.one? ? value.first : value.to_a)
    else ::SoftAssign.call(::ActionEvent.new, @casting.transmute(value, :Hash))
    end
  end

  def find(id)
    events.find_by(id: id)
  end

  def search(q, limit, order)
    limit = (limit.presence || 50).to_i.clamp(1..100)
    scoped = events.query(q).page(1).per(limit)
    scoped = scoped.where(user: @casting.user)

    order = [:asc, :desc].include?(order.to_s.downcase.to_sym) ? order.to_s.downcase.to_sym : :desc
    scoped.order(timestamp: order)
  end

  def add(name)
    events.create(name: name).tap { |event|
      event_callbacks(event, :added)
    }
  end

  def create(details)
    events.create(params(details)).tap { |event|
      event_callbacks(event, :added)
    }
  end

  def execute(line)
    method_sym = line.methodname.to_s.underscore.gsub(/[^\w]/, "").to_sym
    case method_sym
    when :id, :action, *PERMIT_ATTRS
      case token_class(line.objname)
      when :ActionEvent
        token_val(line.objname)[method_sym]
      when :ActionEventData
        send(method_sym, *evalargs(line.args))
      end
    when :matches
      matches_query?(token_val(line.objname), evalarg(line.args.first))
    else fallback(line)
    end
  end

  # Evaluate a Tokenizing search query (e.g. "name::Whisper notes::Up")
  # against the given event using the same parser the .query() scope
  # uses for AR searches. Blank query returns true.
  def matches_query?(event, query)
    return false if event.nil?
    return true if query.to_s.blank?

    @casting.user.action_events.query(query.to_s).exists?(id: event.id)
  end

  def update!(event_data, details)
    event = load_event(event_data)
    evt_data = params(details)
    event_callbacks(event, :changed, evt_data[:timestamp].present?) if event.update(evt_data)
    event
  end

  def bulk_destroy(query, limit=10_000)
    cap = (limit.presence || 10_000).to_i.clamp(1..100_000)
    batch_size = 500
    total = 0
    loop do
      remaining = cap - total
      break if remaining <= 0

      batch = [batch_size, remaining].min
      ids = events.query(query).where(user: @casting.user).limit(batch).pluck(:id)
      break if ids.empty?

      deleted = ::Dispellable.capture_delete_all(::ActionEvent.where(user_id: @casting.user.id, id: ids))
      total += deleted
      break if deleted < batch
    end
    total
  end

  def bulk_update(query, limit, details)
    cap = (limit.presence || 10_000).to_i.clamp(1..100_000)
    attrs = params(details)
    return 0 if attrs.blank?

    ids = events.query(query).where(user: @casting.user).limit(cap).pluck(:id)
    return 0 if ids.empty?

    ::Dispellable.capture_update_all(::ActionEvent.where(user_id: @casting.user.id, id: ids), attrs)
  end

  def destroy(event_data)
    event = load_event(event_data)
    event.destroy.tap { |bool| event_callbacks(event, :removed) if bool }
  end

  def name(text)
    { name: text }
  end

  def notes(text)
    { notes: text }
  end

  def timestamp(timestamp)
    return if timestamp.nil? || timestamp.year.negative? # Invalid date should just leave blank

    { timestamp: timestamp }
  end

  def data(details={})
    { data: details }
  end

  private

  # Invoke `:event` + live broadcast (and, on removal, re-anchor the
  # following event's streak). Lives in ActionEventNotifier so the familiar's event
  # talents do the exact same thing — see that class.
  # An event that never saved (a create with no name) has nothing to announce,
  # and every spell attuned to `event` would fail serializing it without an id.
  def event_callbacks(event, action, update_streak=true)
    return if event.id.nil?

    ActionEventNotifier.notify(
      @casting.user, event, action,
      update_streak: update_streak, auth: :invoke, auth_id: @casting.spell&.id
    )
  end

  def params(details)
    Array.wrap(details).tap { |d|
      next unless d.length == 1 && d.first.is_a?(ActionEvent)

      return details.first.serialize.except(:id)
    }

    @casting.transmute(details, :Hash).slice(*PERMIT_ATTRS).tap { |obj|
      obj[:data] = @casting.transmute(obj[:data], :Hash) if obj.key?(:data)
    }
  end

  def load_event(arcana_event)
    return arcana_event if arcana_event.is_a?(::ActionEvent)

    arcana_params = transmute(arcana_event)
    id = arcana_params[:id]
    return @casting.user.action_events.new(arcana_params) if id.blank?

    @casting.user.action_events.find(id)
  end

  def events
    @events ||= @casting.user.action_events.order(timestamp: :desc)
  end
end

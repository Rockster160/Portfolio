class Arcana::Runes::Trip < Arcana::Runes::Base
  # Arcana-facing wrapper around `TripState` — drives multi-stop trip
  # advancement from a spell attuned to Tesla telemetry invocations.
  #
  # Typical pattern (a user spell attuned to `tesla_trip_ended`):
  #
  #   *evt = Universal.input_data()::Hash
  #   arrived = Trip.arrived?()::Boolean
  #   branch = Universal.if({
  #     ifArrived = Universal.ref(arrived)::Boolean
  #   }, {
  #     advanced = Trip.advance()::Boolean
  #     nextStop = Trip.current_stop()::String
  #     hasNext = String.length(nextStop)::Numeric
  #     gotNext = Boolean.compare(hasNext, ">", 0)::Boolean
  #     navBranch = Universal.if({
  #       ifNext = Universal.ref(gotNext)::Boolean
  #     }, {
  #       navigated = Tesla.navigate(nextStop)::Boolean
  #     }, {
  #       ended = Trip.finish()::Boolean
  #     })::Any
  #   }, {
  #     noop = Boolean.new(false)::Boolean
  #   })::Any
  #
  # Schema entries live in `app/service/arcana/schema.txt` under [Trip].

  def transmute(value)
    @casting.transmute(value, :Boolean)
  end

  # Start a trip targeting an AgendaItem. Accepts an AgendaItem hash, an
  # AgendaItem record, or a numeric/string id. Returns false when the id
  # doesn't resolve or no caller user is set.
  def start(item_value)
    return false unless @casting.user

    item = resolve_agenda_item(item_value)
    return false if item.blank?

    !!::TripState.start!(item, @casting.user)
  end

  def advance
    return false unless @casting.user

    !!::TripState.advance!(@casting.user)
  end

  def finish
    return false unless @casting.user

    !!::TripState.finish!(@casting.user)
  end

  def active? = !!@casting.user && ::TripState.active?(@casting.user)
  def current_stop = ::TripState.current_stop(@casting.user).to_s
  def next_stop    = ::TripState.next_stop(@casting.user).to_s

  # Geofence cross-check — attuned spells pair this with
  # `tesla_trip_ended` to confirm the car's reported destination matches
  # the trip's current expected stop before advancing.
  def arrived?
    return false unless @casting.user

    ::TripState.arrived_at_current_stop?(@casting.user)
  end

  private

  def resolve_agenda_item(value)
    case value
    when ::AgendaItem then value
    when ::Hash       then ::AgendaItem.locate_for_user(value[:id] || value["id"], @casting.user)
    when ::Numeric, ::String then ::AgendaItem.locate_for_user(value, @casting.user)
    end
  end
end

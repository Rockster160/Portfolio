# A "trip" is the sequence of stops a user is driving through on the way
# to an AgendaItem's event location. The leg breakdown lives on the item:
# `metadata.travel.before_legs`, populated by AgendaTravelChain::Service
# when the user adds waypoints to the item's `before:` notes.
#
# TripState tracks "we're on the trip for item X, currently driving to
# leg N." The state is persisted on the user's caches (single jsonb row
# keyed `:trip`), mirroring how LocationCache stores driving state. The
# state is single-trip: a new start replaces any prior in-flight trip.
#
# Lifecycle:
#   * start!(item)     → leg_index=0, fires `:"trip-started"`
#   * advance!         → leg_index+=1, fires `:"trip-advanced"` carrying
#                        the new next-stop string (nil when there's no
#                        further stop — caller can decide whether that
#                        means "trip done" or "navigate to event itself")
#   * finish!          → clear state, fires `:"trip-ended"`
#
# Read helpers:
#   * current_stop      → the leg the user is currently driving TO
#   * next_stop         → one ahead of current — the broadcast target
#                        when current-leg nav completes
#   * arrived_at_current_stop?(reported_loc=nil)
#                       → geofence cross-check: is the user's reported
#                         location within ~500m of the current leg's
#                         destination? Falls back to LocationCache's
#                         most-recent recorded coord when no coord is
#                         passed explicitly.
class TripState
  extend ::DistanceHelper

  KEY = :trip
  # Euclidean threshold in degrees ≈ 500m at mid-latitudes. Loose enough
  # to cover parking lot / curbside arrivals (Tesla's reported coord +
  # the geocoded destination rarely agree to within a city block).
  ARRIVAL_THRESHOLD = 0.005

  class << self
    def current(user=::User.me)
      raw = user&.crystals&.dig(KEY)
      raw.is_a?(::Hash) ? raw.symbolize_keys : {}
    end

    def active?(user=::User.me)
      current(user).present?
    end

    def start!(agenda_item, user=::User.me)
      return nil if agenda_item.blank?

      payload = {
        agenda_item_id: agenda_item.id,
        leg_index:      0,
        started_at:     ::Time.current.to_i,
      }
      user.crystals.set(KEY, payload)
      invoke_spells(user, :"trip-started", payload.merge(next_stop: current_stop(user)))
      payload
    end

    # Auto-start hook: called when something tells the car to navigate to
    # `destination`. If the user has an upcoming event in the next
    # `lookahead` whose first incoming leg's `to:` matches this
    # destination (case-insensitive trimmed equality), start a trip for
    # it. Returns the started payload, or nil if no trip was started
    # (already active, no match, no waypoints, etc.).
    #
    # Match is intentionally narrow: only the first-leg destination, not
    # mid-trip stops or the event location itself — that's the moment a
    # trip BEGINS. Tesla.navigate to a later stop (after `:trip-started`)
    # is just the natural mid-trip advance and shouldn't restart.
    def start_for_destination!(destination, user=::User.me, lookahead: 4.hours)
      return nil if destination.blank?
      return nil if active?(user)

      target = destination.to_s.strip.downcase
      candidate = user.accessible_agenda_items
        .where(kind: ::AgendaItem.kinds[:event])
        .where(start_at: ::Time.current..(::Time.current + lookahead))
        .where("metadata -> 'travel' ? 'before_legs'")
        .order(:start_at)
        .find { |item|
          first_leg = (item.metadata.dig("travel", "before_legs") || []).first
          first_leg && first_leg["to"].to_s.strip.casecmp(target).zero?
        }
      return nil unless candidate

      start!(candidate, user)
    end

    def advance!(user=::User.me)
      state = current(user)
      return nil if state.blank?

      state[:leg_index] = state[:leg_index].to_i + 1
      user.crystals.set(KEY, state)
      next_dest = current_stop(user)
      invoke_spells(user, :"trip-advanced", state.merge(next_stop: next_dest))
      state
    end

    def finish!(user=::User.me)
      state = current(user)
      user.crystals.set(KEY, {}) if state.present?
      invoke_spells(user, :"trip-ended", state) if state.present?
      state
    end

    # The leg the user is currently driving TO. Returns the destination
    # address string, or nil if there's no active trip or the index has
    # walked off the end of the leg list.
    def current_stop(user=::User.me)
      leg_destination(user, current(user)[:leg_index].to_i)
    end

    # One leg beyond current — the destination to broadcast after the
    # current leg's nav completes.
    def next_stop(user=::User.me)
      leg_destination(user, current(user)[:leg_index].to_i + 1)
    end

    # Does the car have a route loaded right now, wherever it's pointed?
    #
    # A weaker question than `car_navigating_to?`, and a different one: that
    # asks whether the car is going somewhere SPECIFIC, this asks only whether
    # it's going anywhere. Scheduled navigation uses it to leave a live route
    # alone — a calendar event coming due is no reason to retarget a drive the
    # person is already on.
    #
    # `car_data[:trip]` exists only while Tesla reports miles/minutes to
    # arrival: TeslaCacheStore#compose_trip drops the whole section when nav
    # ends, precisely because the lat/lng left behind is stale. So the
    # section's presence IS the route, and nothing here has to re-derive it.
    def car_routing?(user: ::User.me)
      user.crystals.dig(:car_data, :trip).present?
    end

    # Is Tesla's active navigation destination effectively the same place
    # as `destination`? Uses the geofence threshold so a curbside-vs-parking-
    # lot geocode mismatch doesn't defeat the check. Used by Tesla.navigate /
    # Tesla.start to skip issuing a redundant nav command when the car is
    # already routing there.
    def car_navigating_to?(destination, user: ::User.me)
      return false if destination.blank?

      car_dest = user.crystals.dig(:car_data, :trip, :destination)
      return false unless car_dest.is_a?(::Hash)

      car_lat = car_dest[:lat] || car_dest["lat"]
      car_lng = car_dest[:lng] || car_dest["lng"]
      return false if car_lat.blank? || car_lng.blank?

      dest = geocode_destination(destination, user)
      return false if dest.blank?

      distance([car_lat.to_f, car_lng.to_f], dest) <= ARRIVAL_THRESHOLD
    end

    # Geofence check for any address — is the user's car currently within
    # ARRIVAL_THRESHOLD of `destination`? Used by Tesla.start / Tesla.navigate
    # to skip a redundant car-start when the driver's already there. Same
    # threshold + coord source as `arrived_at_current_stop?`, but takes any
    # destination string rather than being tied to the active trip's leg.
    #
    # Tests EVERY address the destination could mean, not just the primary
    # one: a chain has branches, and the one you're standing in is often not
    # the one saved first. Checking only the primary made the Car Wash
    # auto-complete miss every visit to the second Quick Quack.
    def car_at?(destination, user: ::User.me)
      return false if destination.blank?

      dests = destination_coords(destination, user)
      return false if dests.blank?

      coord = car_coord(user)
      return false unless coord?(coord)

      here = coord.map(&:to_f)
      dests.any? { |dest| distance(here, dest) <= ARRIVAL_THRESHOLD }
    end

    # Geofence cross-check. Returns true when the car's reported coord
    # is within ARRIVAL_THRESHOLD of the geocoded current-stop address.
    #
    # `reported_loc` is `[lat, lng]`; when nil, falls back to the Tesla
    # telemetry coord at `user.crystals[:car_data][:location]`. That's the
    # canonical car-position source — `LocationCache` is location-API only
    # and isn't populated by Tesla pushes.
    #
    # `AddressBook#geocode` returns a 2-element `[lat, lng]` array (not a
    # hash) — confirmed at `app/service/address_book.rb:273-275`.
    def arrived_at_current_stop?(user=::User.me, reported_loc: nil)
      expected = current_stop(user)
      return false if expected.blank?

      geocoded = user.address_book.geocode(expected)
      return false unless geocoded.is_a?(::Array) && geocoded.length == 2 && geocoded.none?(&:blank?)

      coord = reported_loc || car_coord(user)
      return false unless coord.is_a?(::Array) && coord.length == 2 && coord.none?(&:blank?)

      distance(coord.map(&:to_f), geocoded.map(&:to_f)) <= ARRIVAL_THRESHOLD
    end

    private

    # Every `[lat, lng]` a destination string could mean, primary first.
    # Mirrors how Tesla navigation resolves it: a saved contact name
    # ("Home", "Mom", "Sarah's House") wins over a raw geocode. Without
    # this, `car_at?("Home")` would geocode the literal word "Home" — which
    # never lands on the user's actual house — so the "already there" guard
    # failed and the car started navigating home while already parked there.
    #
    # A contact can hold more than one address, which is why this returns a
    # list: "Quick Quack" is a chain, and asking whether the car is at one
    # of them means asking about all of them.
    def destination_coords(destination, user)
      ab = user.address_book
      saved = contact_coords(ab.match_contact(destination.to_s))
      return saved if saved.present?

      named = ab.address_in_phrase(destination.to_s)&.loc
      return [named.map(&:to_f)] if coord?(named)

      geo = ab.geocode(destination.to_s)
      coord?(geo) ? [geo.map(&:to_f)] : []
    end

    def contact_coords(contact)
      return [] if contact.nil?

      locs = contact.addresses.ordered.map(&:loc)
      locs.select { |loc| coord?(loc) }.map { |loc| loc.map(&:to_f) }
    end

    # A single point for callers that can only act on one — navigation has
    # to pick a destination, so it takes the primary.
    def geocode_destination(destination, user)
      destination_coords(destination, user).first
    end

    def coord?(value)
      value.is_a?(::Array) && value.length == 2 && value.none?(&:blank?)
    end

    # Forward to ::Arcana.invoke with an explicit kwarg so Ruby 3 binds the
    # data hash to the `data=` positional arg (without explicit kwargs,
    # rspec-mocks' partial-double signature verifier misreads the trailing
    # hash as `**kwargs`).
    def invoke_spells(user, scope, data)
      ::Arcana.invoke(user, scope, data, auth: :invoke)
    end

    def leg_destination(user, index)
      return nil if index.negative?

      state = current(user)
      return nil if state.blank?

      item = ::AgendaItem.find_by(id: state[:agenda_item_id])
      return nil if item.blank?

      legs = item.metadata.dig("travel", "before_legs") || []
      legs[index] && legs[index]["to"].to_s.presence
    end

    # Tesla-derived car position. car_data is composed by
    # TeslaCacheStore#compose_location and stored as `{lat:, lng:, ...}`
    # — verified against the live prod cache. Returns nil if no location
    # has been recorded yet (e.g. brand-new user, telemetry not flowing).
    def car_coord(user)
      loc = user.crystals.dig(:car_data, :location)
      return nil unless loc.is_a?(::Hash)

      lat = loc[:lat] || loc["lat"]
      lng = loc[:lng] || loc["lng"]
      return nil if lat.blank? || lng.blank?

      [lat, lng]
    end
  end
end

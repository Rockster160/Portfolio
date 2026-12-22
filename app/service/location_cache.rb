class LocationCache
  extend DistanceHelper

  # How long a leg has to last before its end is believed. The car's Bluetooth
  # connects, drops and reconnects inside half a minute often enough that it has
  # produced a departure and an arrival at Home, from identical coordinates, on
  # five days in the last six (action_events 51331/51332, 51440/51441,
  # 51501/51502, 51558/51559, 51576/51577 — 8 to 31 seconds apart).
  #
  # Distance alone can't tell those from a real trip, which is worth saying
  # because it looks like it should: EVERY genuine departure leaves from the
  # exact coordinates of the arrival before it (51366 arrived Home at
  # 40.48049,-111.99816 and 51370 departed Home at 40.48049,-111.99816), so a
  # "has it actually moved" gate would refuse every real journey. What separates
  # them is that a real leg ENDS somewhere else, or takes minutes. A pair that
  # is both same-place and seconds apart had no middle.
  FLAP_WINDOW = 90.seconds

  def self.driving?
    !!User.me.crystals.dig(:driving, :is_driving)
  end

  def self.driving=(bool)
    set_driving(bool)
  end

  # `coord` is the position the phone reported WITH this transition. It has to
  # be passed in rather than read back out of the cache, because `set` drops a
  # coordinate near the last one it kept — so the freshest thing in
  # `recent_locations` can be days old while the phone is telling us exactly
  # where it is right now. That is how a departure came to be stamped with the
  # previous evening's arrival coordinate (action_event 52194).
  #
  # A pairing is reported even when the flag already says so. The flag only
  # knows the last edge that arrived, and an edge the phone never sent leaves it
  # wrong: miss the drop at the gym and the flag still reads "driving" when the
  # car pairs again to leave, so refusing a repeat would lose that departure
  # too. Two reports of one edge land in the same TravelResolver row.
  def self.set_driving(bool, coord: nil)
    departed = bool
    here_loc = coord.presence&.map(&:to_f) || recent_locations[-1]&.dig(:loc)

    # The flag still flips, because the radio really is off — it's the TRIP
    # that didn't happen. Anything listening on travel is spared a round trip
    # to nowhere, and Spell 50 keeps the arrival commands it would have drained.
    #
    # A pairing that happens AT HOME is dropped too, but not here: the same
    # automation queues a copy of this for replay when the phone is out of
    # signal, and that copy arrives through spell 185 having never touched this
    # method. TravelResolver is where both of them meet.
    unless flap?(departed, here_loc)
      ::Arcana.invoke(User.me, :trytravel, transition_payload(departed, here_loc))
    end

    remember_transition(departed, here_loc)
    User.me.crystals.dig_set(:driving, :is_driving, departed)
  end

  # Whether a coordinate is at the house. Shared: TravelResolver asks it about
  # a phone pairing, TeslaTelemetry about where the car is.
  def self.at_home?(coord)
    home = User.me.address_book.home&.loc
    return false if home.blank? || coord.blank?

    near?(coord.map(&:to_f), home.map(&:to_f))
  end

  # Built as a local first. `Arcana.invoke` carries keyword args of its own, and
  # a hash literal sitting in that last position is one edit away from being
  # read as those keywords instead of as the payload.
  def self.transition_payload(departed, here_loc)
    name = current_location_name(here_loc, establishments: true)
    {
      coord: departed ? nil : recent_locations[-1], # If arrived, show current
      from: recent_locations[departed ? -1 : -2], # If arrived, show previous, otherwise current
      location: name, # Most recent stopped
      lat: here_loc&.first,
      lng: here_loc&.last,
      source: :phone,
      via: :bluetooth,
      action: departed ? :departed : :arrived,
      (departed ? :departed : :arrived) => name, # Add this for convenient matchers `travel:arrive:home`
      timestamp: Time.current,
    }
  end

  # Does this transition undo the one before it, in the same spot, within the
  # window? Both halves are required — a leg that ends somewhere else is real
  # however short, and one that takes minutes is real however short the hop.
  def self.flap?(departed, here_loc)
    last = User.me.crystals.dig(:driving, :last_transition)
    return false if last.blank? || here_loc.blank?

    return false unless last[:departed] == !departed

    at = last[:at].presence&.then { |t| Time.zone.parse(t.to_s) }
    return false if at.nil? || at < FLAP_WINDOW.ago

    there = last[:loc]
    there.present? && near?(there.map(&:to_f), here_loc.map(&:to_f))
  rescue StandardError => e
    # A cache that can't be read is not a reason to swallow a real trip.
    Rails.logger.warn("[LocationCache] flap check: #{e.class}: #{e.message}")
    false
  end

  # Recorded whether or not it fired, so a flap's second half is measured
  # against the flap's first half rather than against the last real journey.
  def self.remember_transition(departed, here_loc)
    User.me.crystals.dig_set(:driving, :last_transition, {
      departed: departed,
      loc:      here_loc,
      at:       Time.current.iso8601,
    })
  end

  def self.nearby_contact(loc=nil)
    User.me.address_book.contact_by_loc(loc || last_location[:loc])
  end

  # `establishments:` is for where they've STOPPED - an arrival or a
  # departure. A position on the move is named without one; see
  # AddressBook#place_name.
  def self.current_location_name(loc=nil, establishments: false)
    User.me.address_book.place_name(loc || last_location&.dig(:loc), establishments: establishments)
  end

  def self.last_location
    recent_locations.last
  end

  def self.last_coord
    recent_locations.last&.dig(:loc)
  end

  def self.recent_locations
    User.me.crystals.dig(:driving, :recent_locations) || []
  end

  def self.set(loc, at=nil)
    at ||= (Time.current.to_f * 1000).round # Tesla sends ms since epoch instead of seconds
    locations = recent_locations
    loc = loc.map(&:to_f)

    # A phone hands over the last fix it had whenever its app starts, however
    # old. One older than the newest kept is where they were, not where they are.
    return if locations.any? && at.to_i < locations.last[:at].to_i
    return if locations.length >= 3 && near?(locations.last[:loc], loc)

    locations = locations.push({ loc: loc, at: at, name: current_location_name(loc) }).last(3)
    User.me.crystals.dig_set(:driving, :recent_locations, locations)
  end
end

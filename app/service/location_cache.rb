class LocationCache
  extend DistanceHelper

  # Whether a coordinate is at the house. Shared: TravelResolver asks it about
  # a phone pairing, TeslaTelemetry about where the car is.
  def self.at_home?(coord)
    home = User.me.address_book.home&.loc
    return false if home.blank? || coord.blank?

    near?(coord.map(&:to_f), home.map(&:to_f))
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

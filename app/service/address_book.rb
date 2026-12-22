class AddressBook
  include DistanceHelper, CoordCalculator

  # Cross-state happens. Cross-ocean does not. A bare venue name with no city
  # geocodes confidently to the other side of the world — "The Neurodiversity
  # Clinic" landing ~980mi away and producing a 16h drive — so anything this far
  # from where the person is is a wrong geocode, not a destination. Measured from
  # `current_loc` (the live coord, falling back to home) so a trip doesn't make
  # every venue around them implausible. Shared with AgendaTravelChain::Resolver,
  # which delegates here.
  MAX_DRIVE_MILES = 1_000
  FEET_PER_MILE   = 5_280.0

  def self.me
    new(User.me)
  end

  def initialize(user)
    @user = user
  end

  def contacts
    @contacts ||= @user.contacts
  end

  # A fresh query every time. `User.me` and its address book live as long as
  # the process does, so a loaded association never sees an address saved after
  # the first read.
  def addresses
    ::Address.where(user_id: @user.id)
  end

  def home
    contact_by_name("Home")&.primary_address
  end

  def current_coord
    LocationCache.last_coord
  end

  def current_loc
    current_coord || home&.loc || []
  end

  def current_contact
    contact_by_loc(current_coord) || home&.contact
  end

  def current_address
    address_by_loc(current_coord) || home
  end

  def contact_by_loc(loc)
    find_contact_near(loc)
  end

  def address_by_loc(loc)
    find_address_near(loc)
  end

  def contact_by_name(name)
    contacts.name_find(name)
  end

  # Smart contact lookup that tries natural-language variants in priority
  # order: the original string first, then with possessive / location-suffix
  # / plural normalizations stripped. "Sarah", "Sarah's", "Sarah's house",
  # "Sarah's place", "Sarahs" all resolve to the same Sarah contact.
  # Returns the first matching Contact, or nil.
  def match_contact(name)
    self.class.name_variants(name)
      .lazy
      .map { |variant| contact_by_name(variant) }
      .find(&:present?)
  end

  # The saved address a place phrase means: a contact by name ("Sarah's
  # house", "Plunge"), or a contact named inside a longer phrase ("the plunge",
  # "Horsetail Falls, Alpine, UT"). Nil when the phrase isn't one of theirs.
  def contact_place(text)
    address = match_contact(text)&.primary_address
    return address if address.present? && (address.street.present? || valid_loc?(address.loc))

    address_in_phrase(text)
  end

  PHRASE_FILLER = %w[the a an in at on by near to].freeze

  # A contact named inside a longer phrase, where everything else in it is
  # filler or one of that contact's address labels: "Herriman DMV" and "the DMV
  # in Riverton" each pick a DMV address, "Momentum Sandy" the Sandy gym. Any
  # other word left over means the phrase is about something else ("Trader
  # Joe's near home"), so it returns nil and the caller goes on to Places.
  # Words from the address itself count too, so "Horsetail Falls, Alpine, UT"
  # is the Horsetail Falls address whose street is in Alpine, UT.
  # The longest matching name wins, so "Home Depot" beats "Home".
  def address_in_phrase(text)
    words = self.class.phrase_words(text)
    return if words.length < 2

    found = contacts.includes(:addresses).flat_map { |contact|
      contact_names(contact).filter_map { |name|
        address = address_for_rest(contact, words, self.class.phrase_words(name))
        [name.length, address] if address.present?
      }
    }
    found.max_by(&:first)&.last
  end

  def self.phrase_words(text)
    text.to_s.downcase.gsub(/['\u2019]s\b/, "").scan(/[a-z0-9]+/)
  end

  # Strings the Distance Matrix API can't (and shouldn't) be billed for:
  # video-conf URLs, raw phone numbers, "tbd"/"online"/"virtual" placeholders.
  # Caller responsibility to early-out when this returns true — keeps the
  # API call (and the surrounding cache key) from being created with junk.
  NON_TRAVELABLE_PREFIX = %r{\A(https?://|www\.|tel:|phone:|mailto:)}i
  NON_TRAVELABLE_HOST = %r{\A(meet\.google\.com|zoom\.us|.*\.zoom\.us|teams\.microsoft\.com|webex\.com|.*\.webex\.com)}i
  NON_TRAVELABLE_PLACEHOLDER = /\A(tbd|tba|online|virtual|zoom|remote|n\/?a)\z/i
  NON_TRAVELABLE_PHONE = /\A[\d\s\-+().]+\z/

  # The same video-call hosts, found anywhere in a block of text - the join
  # link an invite or a person pastes into the notes.
  MEETING_LINK = %r{
    \b(?:meet\.google\.com|(?:[\w-]+\.)?zoom\.us|teams\.(?:microsoft|live)\.com|(?:[\w-]+\.)?webex\.com)/
  }xi

  def self.meeting_link?(text)
    text.to_s.match?(MEETING_LINK)
  end

  def self.non_travelable?(str)
    s = str.to_s.strip
    return true if s.empty?
    return true if s.match?(NON_TRAVELABLE_PREFIX)
    return true if s.match?(NON_TRAVELABLE_HOST)
    return true if s.match?(NON_TRAVELABLE_PLACEHOLDER)
    return true if s.match?(NON_TRAVELABLE_PHONE) && s.length < 20

    false
  end

  # The Distance Matrix mode for a travel choice or a mode name: walking for
  # `walk` / `walking`, driving for everything else, including a bike (a
  # motorcycle, timed on the road) and anything blank.
  def self.distance_mode(value)
    value.to_s.strip.downcase.in?(%w[walk walking]) ? :walking : :driving
  end

  # Normalize natural-language variants down to candidate contact names.
  # Public/class-level so callers without an AddressBook instance can ask
  # for the candidate list directly (e.g. for debugging).
  def self.name_variants(text)
    text = text.to_s.strip
    return [] if text.empty?

    variants = [text]
    # Strip possessive `'s`, optionally followed by "house"/"home"/"place":
    # "Sarah's", "Sarah's house", "Sarah's place(s)" all collapse to "Sarah".
    variants << text.sub(/['\u2019]s(\s+(house|home|place)s?)?\b/i, "").strip
    # Apostrophe-less plural ("Sarahs" → "Sarah"). Gated by no-apostrophe so
    # we don't touch the already-handled possessive case. May generate a
    # noise variant for genuine names ending in `s` ("Charles" → "Charle"),
    # which simply misses the contact lookup harmlessly.
    variants << text.sub(/(\b[A-Z][a-z]+)s\b/, '\1') if text.exclude?("'") && text.exclude?("\u2019")
    variants.uniq.compact_blank
  end

  def loc_from_address(address)
    geocode(address)
  end

  def to_address(data)
    data = BetterJsonSerializer.load(data)
    return data[:street] if data.is_a?(BetterJson)
    return data.street if data.is_a?(Address)
    return data.primary_address&.street if data.is_a?(Contact)

    address = data.first if data.is_a?(Array) && data.length == 1
    address = reverse_geocode(data, get: :address) if data.is_a?(Array) && data.length == 2
    data.tap { |str|
      next unless str.is_a?(String)
      next unless str.match?(/-?\d+(?:\.\d+)?, ?-?\d+(?:\.\d+)?/)

      coords = str.split(/, ?/).map(&:to_f)
      address = reverse_geocode(coords, get: :address)
    }
    return address if address.present?

    address = data[::Parsing::Regex.address]&.squish.presence if data.is_a?(String) && data.match?(::Parsing::Regex.address)
    address ||= contact_by_name(data)&.primary_address&.street
    address ||= nearest_from_name(data)
    address.gsub("\n", ", ").squish if address.is_a?(String)
    SlackNotifier.notify("to_address is a #{data.class}\n```#{data.inspect}```") unless data.is_a?(String)
    address
  end

  def traveltime_seconds(to, from=nil, at: nil, mode: :driving)
    return 2700 unless Rails.env.production?

    mode = self.class.distance_mode(mode)
    from ||= current_loc
    to, from = [to, from].map { |input| to_traveltime_param(input) }
    return if to.blank? || from.blank?
    return 0 if to == from # same place — no API call needed

    # Google's Distance Matrix only returns traffic-aware estimates when called
    # with departure_time (driving mode ignores arrival_time). Use the event's
    # arrival timestamp as the predicted departure when it's in the future;
    # otherwise fall back to "now" for the 15-min pre-check. Walking has no
    # traffic, so it sends neither and caches under its own key.
    driving = mode == :driving
    departure = at.present? && at.to_i > Time.current.to_i ? at.to_i : "now"
    bucket = Time.current.to_i / 10.minutes.to_i
    cache_key = "traveltime_seconds(#{to},#{from},#{departure},#{bucket})"
    cache_key = "traveltime_seconds(#{mode},#{to},#{from},#{bucket})" unless driving
    nonnil_cache(cache_key) {
      ::PrettyLogger.info("\b[AddressCache] Traveltime #{mode} #{to},#{from},#{departure}")
      params = {
        destinations:   to,
        origins:        from,
        key:            ENV.fetch("PORTFOLIO_GMAPS_PAID_KEY", nil),
        mode:           (mode unless driving),
        departure_time: (departure if driving),
        traffic_model:  ("best_guess" if driving),
      }.compact_blank.to_query
      url = "https://maps.googleapis.com/maps/api/distancematrix/json?#{params}"
      res = RestClient.get(url)
      json = JSON.parse(res.body, symbolize_names: true)

      element = json.dig(:rows, 0, :elements, 0)
      element&.dig(:duration_in_traffic, :value) || element&.dig(:duration, :value)
    }
  rescue StandardError => e
    SlackNotifier.err(e, "Traveltime failed: (to:\"#{to}\", from:\"#{from}\")", user: @user)
    nil
  end

  # Normalize input shapes for the Google Distance Matrix API while skipping
  # unnecessary lookups. Unlike #to_address, this:
  #   • converts [lat, lng] arrays straight to "lat,lng" strings (no
  #     reverse_geocode round-trip — Google accepts coords directly)
  #   • for string input, tries the contact-name lookup so callers can pass
  #     "Home", "Sarah", "Sarah's house" and get the right street address,
  #     but skips the address-pattern regex / nearest-from-name fallbacks
  #     that #to_address adds
  # Falls back to the full #to_address pipeline for non-string/non-coord
  # objects (Contact, Address, BetterJson, etc.).
  def to_traveltime_param(input)
    if input.is_a?(Array) && input.length == 2 && input.all? { |v| v.is_a?(Numeric) }
      return input.join(",")
    end

    if input.is_a?(String)
      str = input.strip
      return nil if str.empty?
      return nil if self.class.non_travelable?(str)

      contact_address = match_contact(str)&.primary_address&.street
      return contact_address if contact_address.present?

      # Anchor the name near the user before handing it to Distance Matrix, which
      # otherwise geocodes a bare venue name globally and lands on the wrong
      # continent. Coords are unambiguous to the API; :reject means we found only
      # an implausibly-distant point (a wrong geocode) and would rather report no
      # drive than a 16h one; nil means nothing resolved, so keep the old
      # behaviour and let the raw string through.
      point = plausible_travel_point(str)
      return point.join(",") if point.is_a?(Array)
      return nil if point == :reject

      return str
    end

    to_address(input)
  end

  # A point near the person to drive to, or a signal when there isn't one.
  # Tries the cheap cascade first (contact / own address / geocode), then a
  # Places lookup biased to where they are — the right tool for a bare venue
  # name. Mirrors AgendaTravelChain::Resolver#resolve_location.
  def plausible_travel_point(name)
    direct = coords_for_location(name)
    return direct if valid_loc?(direct) && plausible_drive?(direct)

    biased = nearest_from_name(name, extract: :loc)
    return biased if valid_loc?(biased) && plausible_drive?(biased)

    # We resolved a point, it was just too far to be a drive — a confident wrong
    # geocode. Drop it rather than let the raw name re-geocode globally.
    return :reject if valid_loc?(direct) || valid_loc?(biased)

    nil
  end

  # Within MAX_DRIVE_MILES of where the person is. No origin to measure against
  # means no opinion — an install with no location cache and no home gets the old
  # behaviour, not a blanket refusal.
  def plausible_drive?(latlng, from: current_loc)
    origin = Array(from).compact
    return true if origin.length < 2 || Array(latlng).compact.length < 2

    distance_between(origin, latlng) / FEET_PER_MILE <= MAX_DRIVE_MILES
  end

  def nearest_from_name(name, loc: nil, extract: :address)
    return unless Rails.env.production?
    raise "Unacceptable extraction: #{extract}" unless extract.in?([:address, :loc, :place])

    loc ||= current_loc
    return if name.blank? || loc.compact.blank?

    Rails.cache.fetch("nearest_from_name(#{name},#{loc.join(",")})") {
      ::PrettyLogger.info("\b[AddressCache] Nearest name #{name},#{loc.join(",")}")
      params = {
        input:        name,
        inputtype:    :textquery,
        fields:       [:name, :formatted_address, :geometry].join(","),
        locationbias: "point:#{loc.join(",")}",
        key:          ENV.fetch("PORTFOLIO_GMAPS_PAID_KEY", nil),
      }.to_query

      url = "https://maps.googleapis.com/maps/api/place/findplacefromtext/json?#{params}"
      res = RestClient.get(url)
      json = JSON.parse(res.body, symbolize_names: true)

      json[:candidates]
    }.then { |candidates|
      if candidates&.one?
        candidates.first
      else
        candidates.sort_by { |candidate|
          next if candidate&.dig(:geometry, :location).blank?

          distance(loc, candidate.dig(:geometry, :location).values)
        }.compact.first
      end
    }.then { |candidate|
      case extract
      when :address then candidate&.dig(:formatted_address)
      when :loc then candidate&.dig(:geometry, :location)&.slice(:lat, :lng)&.values
      when :place then places_hit(candidate)
      end
    }
  # Degrade to nil on a Places failure, exactly as #geocode and
  # #traveltime_seconds do for their calls. Without this, a thrown
  # findplacefromtext request (quota/billing/429/5xx/timeout) propagates out
  # of the AgendaTravelChain worker's `ensure_resolved_all` and aborts the
  # whole day's run before `persist_event` — so every event needing a Places
  # lookup silently loses its return-home leg and chaining. A nil here is the
  # Resolver's "couldn't resolve" path, which falls back to the typed location.
  rescue StandardError => e
    ::SlackNotifier.err(e, "nearest_from_name failed: (#{name}): [#{e.class}]:#{e.message}", user: @user)
    nil
  end

  # What to call the spot at [lat,lng], most specific answer first:
  #
  #   1. the named place of an appointment around now that it's at
  #   2. the nearest saved contact
  #   3. the nearest business (`establishments: true` only)
  #   4. the saved place whose street `called` is
  #   5. `called`: what the source itself named the spot
  #   6. the city
  #
  # A business is only worth naming where they've stopped. While moving, the
  # nearest one is whatever the road happens to pass, and the lookup is paid
  # for on every position report.
  #
  # `called` is for a point someone else picked, like the car's own destination
  # pin, which can sit a block from the saved address and match nothing here.
  # The car names it by its street, so that street is looked up among theirs
  # before the street itself, which is still better than the town it's in.
  def place_name(loc, establishments: false, called: nil)
    return unless valid_loc?(loc)

    loc = loc.map(&:to_f)
    name = agenda_place_near(loc)
    name ||= establishments ? stop_name(loc) : find_contact_near(loc)&.name.presence
    name || saved_street_name(called, loc) || called.presence || reverse_geocode(loc, get: :city)
  end

  # How far a pin for a street can sit from where that street was geocoded and
  # still be the same place. One geocoder puts an address on the roof and
  # another on the road out front; a town over is a different "100 Main St".
  STREET_MATCH_RADIUS = 0.01

  # The saved place at the street `called` names. Two contacts can share an
  # address ("Home" and their own card), so the one geocoded nearest the pin
  # wins, and one never geocoded is only a last resort.
  def saved_street_name(called, loc)
    street = street_part(called)
    return if street.blank?

    prefix = "#{::ActiveRecord::Base.sanitize_sql_like(street)}%"
    candidates = addresses.includes(:contact).where("street ILIKE ?", prefix)
    candidates = candidates.select { |address|
      next false unless street_part(address.street).casecmp?(street)

      !valid_loc?(address.loc) || near?(address.loc, loc, STREET_MATCH_RADIUS)
    }
    candidates.min_by { |address|
      valid_loc?(address.loc) ? distance(address.loc, loc) : Float::INFINITY
    }&.contact&.name.presence
  end

  # "4512 W Bartlett Dr, Herriman UT 84096" -> "4512 W Bartlett Dr"
  def street_part(text)
    text.to_s.split(",").first.to_s.squish
  end

  # Within this of a saved place a stop is there, with no business lookup.
  CONTACT_CERTAIN_RADIUS = 0.0002

  # Where they've stopped, a saved place wins over a business unless the
  # business is less than half as far: the gas station beside the storage unit
  # is the gas station when they're parked at its pump. Home is never in
  # question, and asking would pay for a lookup on every arrival there.
  def stop_name(loc)
    address = find_address_near(loc, within: STOP_CONTACT_RADIUS)
    saved = address&.contact&.name.presence
    saved_distance = saved && distance(address.loc.map(&:to_f), loc)
    return saved if saved && (saved == "Home" || saved_distance <= CONTACT_CERTAIN_RADIUS)

    place = nearest_establishment(loc)
    return saved if saved && (place.nil? || distance(place[:loc], loc) * 2 >= saved_distance)

    place&.dig(:name) || saved
  end

  # An appointment's venue is geocoded to one point and parked at another, so
  # this is wider than `near?`'s ~110m. Three times it is still the same lot.
  AGENDA_PLACE_RADIUS = 0.003
  # Arriving early and leaving late are both normal; the coordinate check is
  # what keeps the window honest.
  AGENDA_PLACE_BEHIND = 4.hours
  AGENDA_PLACE_AHEAD = 2.hours
  # Each candidate can cost a geocode the first time its location is seen.
  AGENDA_PLACE_MAX = 8

  # The short form of an appointment's location, when that location is a NAME
  # ("Horsetail Falls", "Costco - Riverton") and they're standing at it. A bare
  # street address has no name to give, so it's left for the business lookup,
  # which can find what's at that address.
  def agenda_place_near(loc)
    agenda_places.select { |place| near?(place[:loc], loc, AGENDA_PLACE_RADIUS) }.min_by { |place|
      distance(place[:loc], loc)
    }&.dig(:name)
  end

  # Cached for a few minutes because the car's position is named on every
  # push, and the calendar does not move that fast.
  #
  # Calendars shared in count as much as their own: driving to someone else's
  # event still ends at that event's venue.
  def agenda_places
    bucket = Time.current.to_i / 5.minutes.to_i
    Rails.cache.fetch("agenda_places(#{@user.id},#{bucket})", expires_in: 10.minutes) {
      window = (Time.current - AGENDA_PLACE_BEHIND)..(Time.current + AGENDA_PLACE_AHEAD)
      scope = @user.accessible_agenda_items
      scope = scope.where(start_at: window, cancelled_at: nil, all_day: false)
      scope = scope.where.not(location: [nil, ""])
      scope.order(:start_at).limit(AGENDA_PLACE_MAX).filter_map { |item|
        next if self.class.non_travelable?(item.location)
        next if ::Familiar::Place.street?(item.location.strip)

        there = coords_for_location(item.travel_nav_address.presence || item.location)
        { name: ::Familiar::Place.short(item.location), loc: there.map(&:to_f) } if valid_loc?(there)
      }
    }
  rescue StandardError => e
    # A calendar that won't read is one fallback lost, never the name.
    Rails.logger.warn("[AddressBook] agenda_places: #{e.class}: #{e.message}")
    []
  end

  # How far a business can be from where they stopped and still be where they
  # are. A big-box store's point is the middle of the building, and the car is
  # out in the lot.
  ESTABLISHMENT_RADIUS_METERS = 150
  # Answers about an area rather than a business.
  NOT_ESTABLISHMENT_TYPES = %w[locality political route neighborhood premise street_address].freeze
  # A listing with no category beyond these is usually a business registered at
  # someone's house, which is what a stop in a neighborhood finds.
  GENERIC_PLACE_TYPES = %w[point_of_interest establishment].freeze
  # Trades that go to the customer. Their listed address is an office or a
  # house, never somewhere a person stops.
  SERVICE_AREA_TYPES = %w[
    roofing_contractor
    general_contractor
    plumber
    electrician
    painter
    locksmith
    moving_company
    real_estate_agency
    insurance_agency
    lawyer
    accounting
  ].freeze

  # A small place sharing a building with a far busier one is usually inside
  # it: the vaccination clinic in the pet store, the post office counter in the
  # grocery store. Their pins sit metres apart, so the busier one is taken when
  # it is nearly as close.
  HOST_SLACK = 0.0001
  HOST_REVIEWS_RATIO = 5

  # { name:, loc: } of the business they've stopped at.
  def nearest_establishment(loc)
    return unless Rails.env.production?

    nonnil_cache("nearest_establishment_v2(#{loc.map { |l| l.round(4) }.join(",")})") {
      ::PrettyLogger.info("\b[AddressCache] Nearest establishment #{loc.join(",")}")
      params = {
        location: loc.join(","),
        radius:   ESTABLISHMENT_RADIUS_METERS,
        key:      ENV.fetch("PORTFOLIO_GMAPS_PAID_KEY", nil),
      }.to_query

      url = "https://maps.googleapis.com/maps/api/place/nearbysearch/json?#{params}"
      res = RestClient.get(url)
      json = JSON.parse(res.body, symbolize_names: true)

      pick_establishment(loc, json[:results].to_a.select { |place| stoppable_place?(place) })
    }
  rescue StandardError => e
    ::SlackNotifier.err(e, "nearest_establishment failed: (#{loc}): [#{e.class}]:#{e.message}", user: @user)
    nil
  end

  def pick_establishment(loc, places)
    placed = places.map { |place|
      there = place.dig(:geometry, :location).values_at(:lat, :lng).map(&:to_f)
      { name: place[:name], loc: there, reviews: place[:user_ratings_total].to_i, away: distance(loc, there) }
    }
    nearest = placed.min_by { |place| place[:away] }
    return if nearest.nil?

    host = placed.select { |place|
      place[:away] <= nearest[:away] + HOST_SLACK && place[:reviews] >= [nearest[:reviews], 1].max * HOST_REVIEWS_RATIO
    }.max_by { |place| place[:reviews] }

    (host || nearest).slice(:name, :loc)
  end

  def stoppable_place?(place)
    return false if place[:geometry].blank?

    types = place[:types].to_a
    return false if types.intersect?(NOT_ESTABLISHMENT_TYPES) || types.intersect?(SERVICE_AREA_TYPES)

    (types - GENERIC_PLACE_TYPES).any?
  end

  # How close a saved address has to be to count as being there.
  NEAR_RADIUS = 0.001
  # The same, for where they've stopped: as wide as the business lookup, so a
  # saved place the car parked down the street from still beats any business
  # that isn't much closer. See #stop_name.
  STOP_CONTACT_RADIUS = 0.0015

  # The nearest of their addresses within `within` of [lat,lng]. Two saved
  # places can sit inside one radius - a neighbour two doors down - and the
  # first row the table returns is not the one they're at.
  def find_address_near(coord, within: NEAR_RADIUS)
    return unless coord.compact.length == 2

    addresses.select { |details|
      next unless details.loc&.compact&.length == 2

      near?(details.loc, coord, within)
    }.min_by { |details| distance(details.loc, coord) }
  end

  # Find contact at [lat,lng]
  def find_contact_near(coord, within: NEAR_RADIUS)
    find_address_near(coord, within: within)&.contact
  end

  def nonnil_cache(key, &block)
    Rails.cache.fetch(key) {
      block.call
    }.tap { |val|
      Rails.cache.delete(key) if val.blank?
    }
  end

  # [lat, lng] for whatever a person wrote in a location field, which is
  # routinely a saved place's NAME rather than an address - "the gym", "TMS",
  # "Serenity". Three passes, cheapest first, and only the last one costs
  # anything: a saved contact, one of their own addresses by street, then a
  # geocode (which `nonnil_cache`s, so the same location asked twice is one
  # call).
  #
  # Lives here rather than in Familiar::TalentContext because none of it was ever
  # about the familiar - SuiteOnArrival has to turn an appointment's location into a
  # point to compare a phone against. TalentContext delegates.
  def coords_for_location(location)
    return if location.blank?

    loc = contact_place(location)&.loc
    return loc if valid_loc?(loc)

    loc = @user.addresses.where("street ILIKE ?", location.to_s.strip).first&.loc
    return loc if valid_loc?(loc)

    geo = geocode(location)
    geo if valid_loc?(geo)
  end

  # A pair of real numbers. A row with a null lat, or a 0.0 left over from a
  # failed geocode, is not a place.
  def valid_loc?(loc)
    loc.is_a?(Array) && loc.compact.length == 2 && loc.all? { |v| v.to_f.nonzero? }
  end

  # Get [lat,lng] from address
  def geocode(address)
    return if address.blank?

    nonnil_cache("geocode(#{address})") {
      ::PrettyLogger.info("\b[AddressCache] Geocoding #{address}")
      encoded = CGI.escape(address)
      url = "https://maps.googleapis.com/maps/api/geocode/json?address=#{encoded}&key=#{ENV.fetch(
        "PORTFOLIO_GMAPS_PAID_KEY", nil
      )}"
      res = RestClient.get(url)
      json = JSON.parse(res.body, symbolize_names: true)

      json.dig(:results, 0, :geometry, :location)&.then { |loc_data|
        [loc_data[:lat], loc_data[:lng]]
      }
    }
  end

  # Get address from [lat,lng]
  def reverse_geocode(loc, get: :city)
    return "Herriman" unless Rails.env.production?
    return if loc.compact.blank?

    nonnil_cache("reverse_geocode(#{loc.map { |l| l.round(2) }.join(",")},#{get})") {
      ::PrettyLogger.info("\b[AddressCache] Reverse Geocoding #{loc.join(",")},#{get}")
      url = "https://maps.googleapis.com/maps/api/geocode/json?latlng=#{loc.join(",")}&key=#{ENV.fetch(
        "PORTFOLIO_GMAPS_PAID_KEY", nil
      )}"
      res = RestClient.get(url)
      json = JSON.parse(res.body, symbolize_names: true)

      case get
      when :city
        json.dig(:results, 0, :address_components)&.find { |comp|
          comp[:types] == ["locality", "political"]
        }&.dig(:short_name)
      when :address
        json.dig(:results, 0, :formatted_address)
      end
    }
  rescue StandardError => e
    ::SlackNotifier.err(e, "reverse_geocode failed: (#{loc}): [#{e.class}]:#{e.message}", user: @user)
    nil
  end

  private

  # { name:, address:, loc: } of a Places candidate, or nil without a point.
  def places_hit(candidate)
    loc = candidate&.dig(:geometry, :location)&.values_at(:lat, :lng)
    return unless valid_loc?(loc)

    { name: candidate[:name].presence, address: candidate[:formatted_address].presence, loc: loc }
  end

  def contact_names(contact)
    [contact.name, *contact.nickname.to_s.split(",")].filter_map { |name| name.to_s.strip.presence }
  end

  # The address a phrase means once the contact's name is taken out of it: the
  # one whose label covers what's left, or the primary when only filler is.
  def address_for_rest(contact, words, name_words)
    return if name_words.empty? || name_words.length > words.length

    start = (0..(words.length - name_words.length)).find { |i| words[i, name_words.length] == name_words }
    return if start.nil?

    rest = words.dup.tap { |w| w.slice!(start, name_words.length) } - PHRASE_FILLER
    addresses = contact.addresses.to_a
    return addresses.find(&:primary) || addresses.first if rest.empty?

    labelled = addresses.find { |address|
      label_words = self.class.phrase_words(address.label)
      label_words.any? && (rest - label_words).empty?
    }
    labelled || addresses.find { |address|
      (rest - self.class.phrase_words(address.label) - self.class.phrase_words(address.street)).empty?
    }
  end
end

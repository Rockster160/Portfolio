# Every travel leg lands here, whichever reporter saw it. One `departed` /
# `arrived` ActionEvent per leg, with each reporter's coordinate filed under
# its own key, so a leg the phone and the car both saw is ONE event carrying
# both — and a leg only the car saw is visibly car-only.
#
# Which reporter answers which question is the whole point:
#
#   :phone — where the PERSON is. The phone reports it as it moves, and the
#            car copies its arrival for them when their phone left with it
#            (TeslaTelemetry#carried?). Only
#            this source announces, because every attunement on `travel:` (the
#            garage verify, the TODO ping, the queued arrival commands) is
#            about the PERSON being gone, not the car being gone.
#   :tesla — where the CAR is. Recorded and queryable, never announced. A
#            `departed` row carrying only this key is the car leaving
#            without him, which is the thing that had no signal at all
#            before: `ActionEvent.search("departed data_source:tesla")`
#            minus the ones that also carry `phone`.
#
# The caller decides what to do with `announce` — see spell 54, which is the
# single Arcana funnel every source arrives through.
class TravelResolver
  extend DistanceHelper

  # Long enough for a phone geofence and the car to disagree about when the
  # leg started — the geofence trips at its radius, the car when it rolls —
  # and short enough that two real legs never collapse into one.
  MERGE_WINDOW = 5.minutes

  # The words each reporter uses for the same two things. The geofence
  # automation says `arrived`, the Bluetooth one says `arrive`. None of that
  # should reach the ActionEvent name, which is what every `travel:` attunement
  # matches on.
  ACTIONS = {
    depart:   :departed,
    departed: :departed,
    leave:    :departed,
    left:     :departed,
    exit:     :departed,
    arrive:   :arrived,
    arrived:  :arrived,
    enter:    :arrived,
  }.freeze

  ANNOUNCING_SOURCES = %i[phone].freeze

  # How late a report can arrive and still be news. A phone out of signal
  # queues its edges and replays them, each with the time it really happened,
  # when it reconnects - sometimes hours on, after the car has already said
  # where everyone is now.
  LATE_AFTER = 2.minutes

  # How far apart two of the PERSON's reports can be and still be one leg. The
  # car's copy at the home boundary and the geofence inside it land within
  # about 0.0011 of each other. A report further off than this, inside the merge
  # window, is a leg from somewhere else, and folding it into the earlier row
  # would leave it unannounced - nothing listening on `travel:` would hear it.
  LEG_RADIUS = 0.003

  # How far from where they last arrived a departure can be reported and still
  # be leaving it. A geofence's departure has been seen 1.4 km out.
  LEFT_RADIUS = 0.02

  # Recording a leg takes milliseconds, so a report still waiting after this
  # is stuck behind something that isn't coming back.
  LEG_LOCK_WAIT_SECONDS = 5

  # How the report reached us, which is a different question from who it is
  # about. The geofence and the Bluetooth radio both speak for the person, and
  # only one of them is right in the garage.
  #
  # Derived and used, never stored: it decides whether to believe a report, it
  # is not a fact about the leg. The event keeps the shape it always had.
  BLUETOOTH = :bluetooth
  GEOFENCE = :geofence
  # The car's copy of a leg, made for the phone it carried. It is the phone and
  # the car arriving together, so it never waits.
  CAR = :car

  # How long a phone arrival waits to be believed when nothing backs it up.
  # Driving past a saved place trips its geofence on the way in and out a
  # minute apart, and an arrival nobody stayed for is not one. A second report
  # from the same spot, or the car parking there, believes it straight away;
  # leaving, or a report from somewhere else, drops it.
  ARRIVAL_GRACE = 4.minutes

  # Faster than anyone walks (metres a second, as iOS reports it), so a phone
  # going this fast is in a car or on a bike: travelling, wherever it is.
  MOVING_SPEED = 4

  # How rough a phone's fix can be and still say they've gone somewhere. A
  # fix off a cell tower can land a kilometre out while the phone sits on the
  # kitchen table.
  PING_ACCURACY = 100

  # The Bluetooth automation's own vocabulary, and the only marker its queued
  # copy carries. The live post says `bluetooth_connected` outright and is
  # labelled in Ruby; the copy the Shortcut replays says nothing but this.
  # Measured over the full 35-day log window: 80 of 81 `depart` lines and 74
  # of 75 `arrive` lines arrived within 20 seconds of a Bluetooth post, while
  # only 10 of 59 `arrived` lines did.
  BLUETOOTH_WORDS = %w[depart arrive].freeze

  class << self
    # Returns the shape spell 54 reads: what was recorded, and whether it is
    # this reporter's place to say so. Nil when there is nothing to record at
    # all — an action word we don't know, or a report we're deaf to. Spell 54
    # walks through a nil without raising; it runs on every Bluetooth edge in
    # the house, so that path is the common one, not the exception.
    def record(payload, user: ::User.me)
      data = payload.to_h.symbolize_keys
      action = normalize_action(data[:action])
      return nil if action.blank?

      source = (data[:source].presence || :phone).to_sym
      coord = coord_from(data)
      via = normalize_via(data)
      return nil if deaf_to?(user, via, coord)

      # A late report is history, not news. One older than the last leg
      # anybody recorded has been overtaken - recording it would put them back
      # somewhere they already left. One that hasn't is filed at the time it
      # happened, and nothing announces it. An arrival that waited out its
      # grace is late by design, and is news all the same.
      at = reported_at(data)
      confirmed = data[:confirmed].present?
      late = at < LATE_AFTER.ago && !confirmed
      return nil if late && overtaken?(user, at)

      region = region_name(user, data[:place_id])
      name = region || place_name(coord) || data[:location].presence
      name = left_from(user, coord, name) if action == :departed && region.nil?

      # Asked BEFORE the merge, and about the leg rather than the row. The
      # test can't be "did this create the row" — the car crosses the home
      # boundary before a geofence at its radius does, so on any drive the car
      # opens the row and the phone arrives second. Announcing on creation
      # would hand the leg to the one source that must never announce, and
      # silence the one that must.
      #
      # Asked and written as one step under a lock. The phone, the geofence
      # and the car's copy of a leg land within a second of each other, and
      # two that both looked before either wrote would both find it
      # unannounced. One that can't get the lock in time is dropped: the
      # report holding it is recording this leg.
      attempt = ::User.with_advisory_lock_result(
        "travel_leg:#{user.id}",
        timeout_seconds: LEG_LOCK_WAIT_SECONDS,
      ) {
        step = standing_step(user, action, source, via, coord, at, data, late: late)
        next step if step

        [
          announced_already?(user, action, source, coord, at: at),
          merge_or_create(user, action, source, coord, name, at: at, certain: region.present?),
          (pending_near(user, coord)&.dig(:token) if source == :tesla && action == :arrived),
        ]
      }
      return nil unless attempt.lock_was_acquired?
      return nil if attempt.result == :drop
      return held(action, source, name, coord) if attempt.result == :hold

      spoken_for, event, joined = attempt.result
      ::TravelArrivalWorker.perform_async(user.id, joined) if joined

      {
        event_id: event.id,
        action:   action,
        location: name,
        source:   source,
        lat:      coord&.first,
        lng:      coord&.last,
        created:  event.previously_new_record?,
        announce: ANNOUNCING_SOURCES.include?(source) && !spoken_for && !late,
      }
    end

    # The phone reported where it is without saying it arrived or left.
    #
    # Near an arrival that is waiting, and standing still, it is the second
    # report from that spot and the arrival is believed now. Moving, or
    # anywhere else, they've moved on and the arrival is dropped.
    #
    # With no arrival waiting, a phone that is moving, or has turned up well
    # away from where they last arrived, has left it: the departure is
    # recorded then and there, placed where they were, rather than waiting on a
    # geofence that only knows the saved places.
    #
    # `at` is when the phone took the reading, which can be long before it
    # arrives: a phone hands over the last fix it had whenever the app starts.
    # A reading from before the last leg recorded says nothing about where they
    # are now, and neither does one from before the arrival that is waiting.
    def ping(user, coord, speed: nil, accuracy: nil, at: nil)
      return if coord.blank?

      at = at.presence&.to_time || ::Time.current
      return if at < LATE_AFTER.ago && overtaken?(user, at)

      here = coord.map(&:to_f)
      moving = speed.to_f >= MOVING_SPEED
      attempt = ::User.with_advisory_lock_result(
        "travel_leg:#{user.id}",
        timeout_seconds: LEG_LOCK_WAIT_SECONDS,
      ) {
        pending = pending_arrival(user)
        next motion_departure(user, here, moving, accuracy, at) if pending.nil?

        waiting_since = pending.dig(:payload, :timestamp)
        next nil if waiting_since && at < reported_at(timestamp: waiting_since)
        next [:confirm, pending[:token]] if !moving && near?(pending[:loc], here, LEG_RADIUS)

        forget_pending!(user)
        nil
      }
      return unless attempt.lock_was_acquired?

      step, detail = attempt.result
      ::TravelArrivalWorker.perform_async(user.id, detail) if step == :confirm
      ::Arcana.invoke(user, :trytravel, detail, auth: :invoke, auth_id: user.id) if step == :depart
    end

    def motion_departure(user, here, moving, accuracy, at)
      arrived = standing_leg(user)
      return nil unless arrived&.name == "arrived"

      there = points_for(arrived, :phone)
      return nil if there.nil?

      settled = accuracy.present? && accuracy.to_f.between?(0, PING_ACCURACY)
      away = settled && !near?(there, here, LEG_RADIUS)
      return nil unless moving || away

      payload = {
        action:    :departed,
        source:    :phone,
        via:       :motion,
        lat:       there.first,
        lng:       there.last,
        location:  arrived.notes,
        departed:  arrived.notes,
        timestamp: at.iso8601(3),
      }
      [:depart, payload]
    end

    # Whether the person left with the car that drove off at `left_at`: their
    # own report of leaving joined the car's departure row. The row can open
    # with either report, up to the merge window before the car moved.
    def left_with_car?(user, left_at)
      return false if left_at.blank?

      since = ::Time.zone.at(left_at.to_i) - MERGE_WINDOW
      departures = user.action_events.where(name: :departed, timestamp: since..)
      departure = departures.where("data ? 'tesla'").order(timestamp: :desc).first
      departure.present? && departure.data.to_h.key?("phone")
    end

    # Records a waiting arrival through the same funnel it first came in by,
    # marked as believed, so whatever listens on `travel:` hears it as it
    # would any other.
    def confirm_arrival(user, token)
      pending = pending_arrival(user)
      return unless pending && pending[:token] == token

      # A local, so the payload can't be read as `Arcana.invoke`'s own keywords.
      payload = pending[:payload].merge(confirmed: true)
      ::Arcana.invoke(user, :trytravel, payload, auth: :invoke, auth_id: user.id)
    end

    # Where they are as far as anything listening knows, kept apart from where
    # the phone says it is this minute: a phone arrival waits (ARRIVAL_GRACE),
    # and a departure counts at once but only from somewhere they were
    # standing. A new one while the last leg on the phone is already a
    # departure is from a place they were never taken to have reached - a
    # drive-by, or a second word on leaving - and is dropped. The car's copy is
    # exempt both ways: it is the phone moving with the car.
    #
    # :drop or :hold to stop there, nil to record the report as it stands.
    def standing_step(user, action, source, via, coord, at, data, late:)
      return nil unless ANNOUNCING_SOURCES.include?(source)

      pending = pending_arrival(user)
      forget_pending!(user) if pending
      return (stray_departure?(user, source, via, coord, at) ? :drop : nil) if action == :departed
      return nil if late || believed_now?(user, pending, via, coord, at, data)

      hold!(user, data, coord, at)
      :hold
    end

    # Believed at once: a second report from where one is waiting, a second
    # word on an arrival the phone is already on, or the car parked right there.
    # A phone still moving at driving speed sends its region reports in pairs
    # a second or two apart, so the second of those confirms nothing.
    def believed_now?(user, pending, via, coord, at, data)
      return true if data[:confirmed].present? || via == CAR || coord.blank?

      here = coord.map(&:to_f)
      moving = data[:speed].to_f >= MOVING_SPEED
      return true if pending && !moving && near?(pending[:loc], here, LEG_RADIUS)

      recent = recent_event(user, :arrived, :phone, coord, at: at)
      return false if recent.nil?

      [points_for(recent, :phone), points_for(recent, :tesla)].compact.any? { |there|
        near?(there, here, LEG_RADIUS)
      }
    end

    # A second word on a leg already recorded still joins its row.
    def stray_departure?(user, source, via, coord, at)
      return false if via == CAR || recent_event(user, :departed, source, coord, at: at)

      standing_departed?(user)
    end

    def standing_departed?(user)
      standing_leg(user)&.name == "departed"
    end

    # The last leg the phone is on: where they are as far as anything
    # listening knows.
    def standing_leg(user)
      legs = user.action_events.where(name: %w[arrived departed]).where("data ? 'phone'")
      legs.order(timestamp: :desc).first
    end

    def hold!(user, data, coord, at)
      token = ::SecureRandom.hex(8)
      payload = data.except(:confirmed).merge(timestamp: at.iso8601(3)).as_json
      pending = { token: token, loc: coord.map(&:to_f), payload: payload }
      user.crystals.dig_set(:travel, :pending_arrival, pending)
      ::TravelArrivalWorker.perform_in(ARRIVAL_GRACE, user.id, token)
    end

    def pending_arrival(user)
      pending = user.crystals.dig(:travel, :pending_arrival)
      pending.presence&.to_h&.deep_symbolize_keys
    end

    def pending_near(user, coord)
      pending = pending_arrival(user)
      return nil if pending.nil? || coord.blank?

      pending if near?(pending[:loc], coord.map(&:to_f), LEG_RADIUS)
    end

    def forget_pending!(user)
      user.crystals.dig_set(:travel, :pending_arrival, nil)
    end

    # The shape spell 54 reads, for an arrival that is waiting: nothing was
    # written, so there is nothing to announce yet.
    def held(action, source, name, coord)
      {
        action:   action,
        location: name,
        source:   source,
        lat:      coord&.first,
        lng:      coord&.last,
        held:     true,
        announce: false,
      }
    end

    # The time the reporter says it happened, which only a replayed line ever
    # sets to anything but now. Unreadable or in the future reads as now.
    def reported_at(data)
      at = (
        case data[:timestamp]
        when ::Time, ::ActiveSupport::TimeWithZone, ::DateTime then data[:timestamp].to_time
        when ::String then ::Time.zone.parse(data[:timestamp])
        end
      )
      at.nil? || at.future? ? ::Time.current : at
    rescue ::ArgumentError
      ::Time.current
    end

    def overtaken?(user, at)
      user.action_events.where(name: %w[arrived departed]).exists?(["timestamp > ?", at])
    end

    def announced_already?(user, action, source=nil, coord=nil, at: ::Time.current)
      event = recent_event(user, action, source, coord, at: at)
      return false if event.blank?

      event.data.keys.any? { |key| ANNOUNCING_SOURCES.include?(key.to_sym) }
    end

    def normalize_action(raw)
      ACTIONS[raw.to_s.strip.downcase.to_sym]
    end

    # Trusted unless it identifies itself as the radio. A reporter that says
    # nothing is believed, so a `departed` line from a geofence automation is
    # honoured the first time one ever arrives — none has, in the whole log
    # window — without anything being added to it.
    def normalize_via(data)
      explicit = data[:via].to_s.strip.downcase
      return explicit.to_sym if explicit.present?

      BLUETOOTH_WORDS.include?(data[:action].to_s.strip.downcase) ? BLUETOOTH : GEOFENCE
    end

    # Bluetooth reaches into the garage, so a car pulling out of it pairs with
    # a phone that is not going anywhere and never was: the radio can connect
    # and drop five times in three minutes from the same spot while its owner is
    # inside the house, and the first of those records a departure that then
    # stands unmatched for the rest of the day.
    #
    # At home the geofence answers this question, and answers it about the
    # PERSON rather than about the car they happen to be standing near.
    # Everywhere else Bluetooth is the only thing that knows, and it is right —
    # a pairing at Home that drops at Horsetail Falls is exactly one journey.
    #
    # It lives here because the automation's queued line, replayed through
    # spell 185 whenever the phone was out of signal, reaches nothing else.
    #
    # The same storm happens anywhere the car is parked, so a pairing on the
    # spot they last arrived at, with no departure since, is refused as well.
    # Nothing is lost by it: a car that really drives off reports the leg
    # itself (TeslaTelemetry#drive_off), and a pairing that
    # drops somewhere else is an arrival at a new place, which this never
    # matches.
    def deaf_to?(user, via, coord)
      return false unless via == BLUETOOTH

      ::LocationCache.at_home?(coord) || still_at?(user, coord)
    end

    def still_at?(user, coord)
      return false if coord.blank?

      last = user.action_events.where(name: %w[arrived departed]).order(timestamp: :desc).first
      return false unless last&.name == "arrived"

      points(last).any? { |at| near?(at, coord.map(&:to_f), LEG_RADIUS) }
    end

    # One reporter's coordinate on a leg.
    def points_for(event, source)
      at = event.data.to_h[source.to_s]
      [at["lat"], at["lng"]].map(&:to_f) if at.is_a?(::Hash) && at["lat"] && at["lng"]
    end

    # Every coordinate a leg's reporters filed on it.
    def points(event)
      event.data.to_h.values.filter_map { |at|
        [at["lat"], at["lng"]].map(&:to_f) if at.is_a?(::Hash) && at["lat"] && at["lng"]
      }
    end

    # A reporter may hand over a coordinate three ways: separate `lat`/`lng`
    # (the phone and the car), a `[lat, lng]` pair, or the
    # `"lat,lng"` string the offline queue tokenizes out of a Shortcut line.
    def coord_from(data)
      pair = (
        if data[:lat].present? && data[:lng].present?
          [data[:lat], data[:lng]]
        else
          Array.wrap(data[:coord].presence || data[:location]).flatten
        end
      )
      pair = pair.first.to_s.split(",") if pair.length == 1
      return nil unless pair.length == 2

      coord = pair.map { |part| Float(part.to_s.strip, exception: false) }
      coord.compact.length == 2 ? coord : nil
    end

    # A departure is reported once they're already outside the place - a
    # geofence trips past its radius, the car's first position away is down
    # the road - so its own coordinate names the town. What they LEFT is where
    # they last arrived, as long as that is near enough to be the place this
    # leg started from. A leg another reporter already opened keeps its name.
    # A saved place it tripped beside is where they were headed, not where
    # they left, unless they never arrived anywhere near it.
    def left_from(user, coord, fallback)
      return fallback if coord.blank?

      last = user.action_events.where(name: %w[arrived departed]).order(timestamp: :desc).first
      return fallback if last.nil? || last.notes.blank?
      return last.notes if last.name == "arrived" && left_arrival?(last, coord)
      return fallback if last.name == "arrived" || ::LocationCache.nearby_contact(coord)

      last.timestamp >= MERGE_WINDOW.ago ? last.notes : fallback
    end

    def left_arrival?(arrival, coord)
      points(arrival).any? { |at| near?(at, coord.map(&:to_f), LEFT_RADIUS) }
    end

    def place_name(coord)
      return nil if coord.blank?

      ::LocationCache.current_location_name(coord, establishments: true)
    end

    # A geofence crossing says which saved place it belongs to, so the place is
    # known rather than guessed from where it tripped. The fence is wide, and a
    # neighbor's house inside it can sit nearer the crossing than the house
    # does. Named the way every other leg is, by the contact, since the app's
    # own label for a place ("Herriman") is often not that name ("Storage").
    def region_name(user, place_id)
      return nil if place_id.blank?

      address = ::Address.joins(:contact).where(contacts: { user_id: user.id }).find_by(id: place_id)
      address&.contact&.name.presence
    end

    # The reporters that saw the same leg write into one row rather than one
    # each. `notes` stays the phone's — it is the name a person reads on the
    # event, and the car's reverse-geocode is the coarser of the two. The first
    # phone report names it: a copy landing after they've arrived next door
    # would otherwise rename "left B's" for where they are now. A `certain`
    # name, from a geofence that says which place it is, renames it anyway.
    def merge_or_create(user, action, source, coord, name, at: ::Time.current, certain: false)
      details = { lat: coord&.first, lng: coord&.last, name: name }.compact
      existing = recent_event(user, action, source, coord, at: at)

      if existing
        named = existing.data.to_h.keys.any? { |key| ANNOUNCING_SOURCES.include?(key.to_sym) }
        phone = ANNOUNCING_SOURCES.include?(source)
        existing.update!(
          data:  existing.data.merge(source.to_s => details),
          notes: phone && (certain || !named) ? name : existing.notes,
        )
        existing
      else
        user.action_events.create!(
          name: action, notes: name, data: { source.to_s => details }, timestamp: at,
        )
      end
    end

    def recent_event(user, action, source=nil, coord=nil, at: ::Time.current)
      scope = user.action_events.where(name: action)
      scope = scope.where(timestamp: (at - MERGE_WINDOW)..)
      event = scope.order(timestamp: :desc).first
      return nil if event.nil? || elsewhere?(event, source, coord)
      return nil if reversed_since?(user, action, event) || car_done_with?(event, source)

      event
    end

    # The car reports each leg once, so a row it is already on is a leg it has
    # finished with, and a second report from it is the next leg: arriving next
    # door and then home two minutes later is two arrivals, not one row renamed
    # for the second place. Its copy for the phone lands right behind it, after
    # this row exists, so the copy joins the new leg rather than the old one.
    def car_done_with?(event, source)
      source&.to_sym == :tesla && event.data.to_h.key?("tesla")
    end

    # A leg the other way since then means this report is a new leg, not a
    # second word on that one - home, out past the fence, home again. Compared
    # by id: a phone that was offline replays its queued edges in one second.
    #
    # Only a leg back at the SAME place counts. Leaving B's and arriving home
    # next door, with the car's copy of both a few seconds behind, read the
    # arrival home as having come back, and the car's "left B's" was
    # announced as a second trip.
    def reversed_since?(user, action, event)
      opposite = action.to_sym == :arrived ? :departed : :arrived
      since = user.action_events.where(name: opposite).where("id > ?", event.id)
      since.any? { |other| same_place?(other, event) }
    end

    # Unnamed on either side is taken as the same place, which is how every leg
    # was compared before names were.
    def same_place?(one, other)
      return true if one.notes.blank? || other.notes.blank?

      one.notes.strip.casecmp?(other.notes.strip)
    end

    # Only a report about the person is compared. The car and the phone are
    # routinely apart on one leg — it is the car's crossing that the phone's
    # report is joining.
    #
    # It's one leg when it lands near any point the row already holds, not only
    # the phone's. A geofence departure trips wherever it trips, sometimes
    # hundreds of metres out, while the car's copy made for the phone aboard
    # carries the car's own point exactly.
    #
    # A row the car is already on is a drive the person is in, so the person's
    # report of it can be as far off as a geofence trips. The car's copy at the
    # boundary landing first and the geofence's 400 m out landing second were
    # otherwise two legs, both announced.
    def elsewhere?(event, source, coord)
      return false unless ANNOUNCING_SOURCES.include?(source&.to_sym) && coord.present?

      there = event.data.to_h[source.to_s].to_h
      return false if [there["lat"], there["lng"]].compact.length < 2

      radius = event.data.to_h.key?("tesla") ? LEFT_RADIUS : LEG_RADIUS
      points(event).none? { |at| near?(at, coord.map(&:to_f), radius) }
    end
  end
end

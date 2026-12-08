# Every travel leg lands here, whichever reporter saw it. One `departed` /
# `arrived` ActionEvent per leg, with each reporter's coordinate filed under
# its own key, so a leg the phone and the car both saw is ONE event carrying
# both — and a leg only the car saw is visibly car-only.
#
# Which reporter answers which question is the whole point:
#
#   :phone — where the PERSON is. Three things report it: the geofence, the
#            car's Bluetooth away from home, and a pairing the car has
#            corroborated by driving off (TeslaTelemetry#carrying_him?). Only
#            this source announces, because every listener on `travel:` (the
#            garage verify, the TODO ping, the queued arrival commands) is
#            about the PERSON being gone, not the car being gone.
#   :tesla — where the CAR is. Recorded and queryable, never announced. A
#            `departed` row carrying only this key is the car leaving
#            without him, which is the thing that had no signal at all
#            before: `ActionEvent.search("departed data_source:tesla")`
#            minus the ones that also carry `phone`.
#
# The caller decides what to do with `announce` — see task 54, which is the
# single Jil funnel every source arrives through.
class TravelResolver
  extend DistanceHelper

  # Long enough for a phone geofence and the car to disagree about when the
  # leg started — the geofence trips at its radius, the car when it rolls —
  # and short enough that two real legs never collapse into one.
  MERGE_WINDOW = 5.minutes

  # The words each reporter uses for the same two things. The geofence
  # automation says `arrived`, the Bluetooth one says `arrive`. None of that
  # should reach the ActionEvent name, which is what every `travel:` listener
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

  # The Bluetooth automation's own vocabulary, and the only marker its queued
  # copy carries. The live post says `bluetooth_connected` outright and is
  # labelled in Ruby; the copy the Shortcut replays says nothing but this.
  # Measured over the full 35-day log window: 80 of 81 `depart` lines and 74
  # of 75 `arrive` lines arrived within 20 seconds of a Bluetooth post, while
  # only 10 of 59 `arrived` lines did.
  BLUETOOTH_WORDS = %w[depart arrive].freeze

  class << self
    # Returns the shape task 54 reads: what was recorded, and whether it is
    # this reporter's place to say so. Nil when there is nothing to record at
    # all — an action word we don't know, or a report we're deaf to. Task 54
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
      # happened, and nothing announces it.
      at = reported_at(data)
      late = at < LATE_AFTER.ago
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
        [
          announced_already?(user, action, source, coord, at: at),
          merge_or_create(user, action, source, coord, name, at: at, certain: region.present?),
        ]
      }
      return nil unless attempt.lock_was_acquired?

      spoken_for, event = attempt.result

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
    # It lives here rather than at the two places that report Bluetooth,
    # because both of them reach this one — the live post through
    # LocationCache, and the same automation's queued line replayed through
    # task 185 whenever the phone was out of signal.
    #
    # The same storm happens anywhere the car is parked, so a pairing on the
    # spot they last arrived at, with no departure since, is refused as well.
    # Nothing is lost by it: a car that really drives off with the phone aboard
    # reports the leg itself (TeslaTelemetry#drive_off), and a pairing that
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

    # Every coordinate a leg's reporters filed on it.
    def points(event)
      event.data.to_h.values.filter_map { |at|
        [at["lat"], at["lng"]].map(&:to_f) if at.is_a?(::Hash) && at["lat"] && at["lng"]
      }
    end

    # A reporter may hand over a coordinate three ways: separate `lat`/`lng`
    # (the Bluetooth path through LocationCache), a `[lat, lng]` pair, or the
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
      return nil if reversed_since?(user, action, event)

      event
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

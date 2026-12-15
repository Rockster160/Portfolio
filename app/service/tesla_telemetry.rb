## After changing app/service/tesla_service.rb, run `request_telemetry` to update.
# ::Oauth::TeslaApi.me.request_telemetry
# ::Oauth::TeslaApi.me.check_telemetry

class TeslaTelemetry
  include DistanceHelper

  # Receives fleet-telemetry records (via bin/tesla_telemetry_bridge.rb →
  # /webhooks/tesla_telemetry → here) and runs side-effect detections.
  #
  # All the raw recording, deep-merging, unit conversion, and shape
  # projection happens in TeslaCacheStore. TeslaTelemetry only owns the
  # "did something interesting just change?" → invocation logic.

  # Tire pressure threshold in PSI. Tesla reports BAR; TeslaCacheStore
  # converts to PSI during compose, so by the time we read car_data the
  # value is already in the unit a US driver reads.
  TIRE_PRESSURE_LOW = 39.0

  # Gear pushes within seconds and Location once a minute, so this is how long
  # past a shift into Park a position from before it can still be the latest.
  POSITION_LAG_MS = 90 * 1000

  # Reading and writing the leg takes milliseconds, so a push still waiting
  # after this is stuck behind something that isn't coming back.
  LEG_LOCK_WAIT_SECONDS = 5

  def self.process(data)
    new(data).process
  end

  # The leg check alone, against car_data as it stands, for a position that
  # arrived some other way than a push.
  def self.settle_travel
    new({}).settle_travel
  end

  def initialize(data)
    @raw = data.to_h.symbolize_keys
    @user = User.me
    @prev = @user.crystals.get(:car_data) || {}
  end

  def process
    @car_data = ::TeslaCacheStore.record_telemetry(@raw)

    detect_drive_changes
    detect_shift_changes
    detect_park_changes
    detect_charge_changes
    detect_hvac_changes
    detect_travel_changes
    detect_trip_changes
    check_tire_pressure
    invoke_tesla_spells

    TeslaCommand.broadcast
  end

  def settle_travel
    @car_data = @prev
    detect_travel_changes
  end

  private

  # "Drive" here = vehicle moving. Fires at every red-light → green-light
  # transition, which is noisy as a "car is on" signal — use
  # :tesla_hvac_on/:tesla_hvac_off for that. Speed-zero is also reported as
  # "<invalid>" by Tesla when the sensor is offline (key out, etc.); skip
  # those pushes so a mid-drive sensor glitch doesn't fire a phantom stop.
  # (TeslaCacheStore separately normalizes the sentinel to 0 in the cache
  # projection so the dashboard doesn't show stale motion.)
  def detect_drive_changes
    return unless field_present_in_record?(:VehicleSpeed)
    return if speed_in_record == "<invalid>"

    new_speed = @car_data.dig(:drive, :speed_mph).to_i
    prev_speed = @prev.dig(:drive, :speed_mph).to_i

    if prev_speed.zero? && new_speed.positive?
      payload = { speed: new_speed }
      ::Arcana.invoke(@user, :tesla_drive_start, payload)
    elsif prev_speed.positive? && new_speed.zero?
      empty = {}
      ::Arcana.invoke(@user, :tesla_drive_stop, empty)
    end
  end

  # Fires `:tesla_shift` on ANY gear transition (P→D, D→N, R→D, etc.)
  # so spells can pattern-match specific shifts via the attunement
  # (e.g. `tesla_shift:shift:N`). `:tesla_parked` remains a dedicated
  # sugar for the P transition — see `detect_park_changes`.
  def detect_shift_changes
    return unless field_present_in_record?(:Gear)
    return if gear_in_record == "<invalid>"

    new_shift  = @car_data.dig(:drive, :shift)
    prev_shift = @prev.dig(:drive, :shift)
    return if new_shift == prev_shift
    return if new_shift.blank?

    payload = { shift: new_shift, previous: prev_shift }
    ::Arcana.invoke(@user, :tesla_shift, payload)
  end

  # Fires `:tesla_parked` when the user shifts INTO Park. This is the
  # arrival signal — distinct from `:tesla_drive_stop` (every red light)
  # and from `:tesla_hvac_off` (powered down, may lag the actual park
  # by a moment while the user collects belongings). Only fires on the
  # transition INTO P, not on every record where shift is already P.
  def detect_park_changes
    return unless field_present_in_record?(:Gear)
    return if gear_in_record == "<invalid>"

    new_shift  = @car_data.dig(:drive, :shift)
    prev_shift = @prev.dig(:drive, :shift)
    return if new_shift == prev_shift

    if new_shift.to_s == "P"
      payload = { shift: new_shift, previous: prev_shift }
      ::Arcana.invoke(@user, :tesla_parked, payload)
      locate_parked_car
    end
  end

  # The push that shows Park carries the last Location sent while driving, up
  # to a minute back down the road, and the car may send no other. See
  # TeslaParkedLocationWorker.
  def locate_parked_car
    return unless @user.crystals.get(:car_leg).to_h[:driving]

    ::TeslaParkedLocationWorker.perform_async
    ::TeslaParkedLocationWorker.perform_in((POSITION_LAG_MS / 1000) + 5, false)
  end

  def gear_in_record
    field_in_record(:Gear)
  end

  def detect_charge_changes
    return unless %i[ChargeState DetailedChargeState].any? { |field| field_present_in_record?(field) }

    new_state = @car_data.dig(:charging, :state)
    prev_state = @prev.dig(:charging, :state)
    return if new_state == prev_state
    return if new_state.nil?

    payload = { state: new_state, previous: prev_state }
    ::Arcana.invoke(@user, :tesla_charge, payload)
  end

  # HvacPower is the real "car has actually started / actually stopped"
  # signal — Tesla powers the HVAC system on when the driver gets in (or
  # when remote-start fires) and off when the car truly powers down.
  # Distinct from drive speed (red light != stopped).
  def detect_hvac_changes
    return unless field_present_in_record?(:HvacPower)

    new_on  = @car_data.dig(:climate, :hvac_on)
    prev_on = @prev.dig(:climate, :hvac_on)
    return if new_on == prev_on
    return if new_on.nil?

    scope = new_on ? :tesla_hvac_on : :tesla_hvac_off
    empty = {}
    ::Arcana.invoke(@user, scope, empty)
  end

  # The car's own account of its legs, wherever it goes: it has left when it
  # is no longer where it was parked, and it has arrived when it is sitting in
  # Park again. It is the only thing that knows the car went somewhere without
  # its owner.
  #
  # Fires `trytravel` rather than recording anything itself, so every source
  # arrives through the one Arcana funnel the person can edit. `source: :tesla` is
  # what keeps it quiet — TravelResolver only lets the phone announce. A second
  # report goes out under `:phone` when the phone was aboard; see
  # `carrying_him?`.
  #
  # Read off the state the car is in, never off a single gear change, because
  # Tesla drops a push now and then and a lost shift must not lose the leg with
  # it. Out of Park and away from the spot is a departure, so a car whose shift
  # out of Park never arrived still leaves once it is down the road. In Park and
  # standing still with a leg open is an arrival, so a lost shift into Park is
  # caught by the next push that shows it parked. Where it stands between the
  # two is held in the `:car_leg` cache:
  #
  #   parked:  the spot it is sitting in
  #   leaving: the spot it shifted out of Park in, and hasn't left yet
  #   driving: away from any spot, `carried` saying whether he went too
  #
  # Backing out to let the other car by, or pulling forward onto the charger,
  # leaves Park and comes back without leaving the spot, and is no leg at all.
  #
  # Two pushes processed at once would both read a leg still open and both
  # report its arrival, so the leg is read, moved on and written back under a
  # lock, and the second push reads the leg the first one closed. The reports
  # are decided inside it and sent after, so the Arcana they run never holds the
  # next push up. A push that can't get the lock in time reports nothing: the
  # push holding it is already reporting this leg.
  def detect_travel_changes
    return unless positioned?(@car_data) && @car_data.dig(:drive, :shift).present?

    @reports = []
    attempt = ::User.with_advisory_lock_result(
      "car_leg:#{@user.id}",
      timeout_seconds: LEG_LOCK_WAIT_SECONDS,
    ) { move_leg }
    return unless attempt.lock_was_acquired?

    @reports.each { |payload| ::Arcana.invoke(@user, :trytravel, payload) }
  end

  def move_leg
    leg = @user.crystals.get(:car_leg)
    spot = leg[:parked] || leg[:leaving]
    now = left?(leg, spot) ? drive_off(spot) : leg
    now = parked_now? ? pull_in(now) : underway(now)

    @user.crystals.set(:car_leg, now) unless now == leg
  end

  # Sitting in Park, its position alone isn't believed: GPS wanders in a
  # parking structure. Something has to say it is underway — the gear, or the
  # wheels turning when that gear never arrived.
  def left?(leg, spot)
    return false if spot.blank? || near?(coord_of(@car_data), coord_of(location: spot))

    leg[:leaving].present? || !parked_now?
  end

  # The key coming out sends the gear as `<invalid>`, which reads as Park, and
  # getting back in and driving off doesn't always send it again. So Park only
  # counts once the gear was reported after the car last moved: a Park from
  # before it set off would make every red light on the way an arrival.
  def parked_now?
    drive = @car_data[:drive].to_h
    return false unless drive[:shift].to_s == "P" && !drive[:moving]

    drive[:rolled_at].blank? || drive[:geared_at].to_i >= drive[:rolled_at].to_i
  end

  def here
    @car_data[:location].slice(:lat, :lng, :name)
  end

  # Placed where it was parked. The push that shows the car gone lands down the
  # road, where the coordinate names the town rather than the place it left.
  def drive_off(spot)
    carried = carrying_him?
    from = { location: spot }
    @reports << travel_payload(:departed, :tesla, from: from)
    @reports << travel_payload(:departed, :phone, from: from) if carried
    { driving: true, carried: carried }
  end

  # Only a leg that went somewhere ends in an arrival. Back in Park on the spot
  # it shifted out in is nothing, and so is the first push after a deploy.
  #
  # The phone's copy goes only with a leg that carried him. Asking the radio
  # here would be asking it in the garage, where it reaches into the house:
  # somebody else parking pairs with a phone that never left.
  def pull_in(leg)
    return leg if leg[:parked].present?
    return leg unless settled?

    if leg[:driving]
      @reports << travel_payload(:arrived, :tesla)
      @reports << travel_payload(:arrived, :phone) if leg[:carried]
    end
    { parked: here }
  end

  # The push that shows it in Park usually still carries the last position
  # from while it was driving, up to a minute back down the street, and an
  # arrival placed there misses Home by a hundred metres. So it waits for a
  # position reported since the shift, or for long enough that none is coming.
  def settled?
    shifted_at = @car_data.dig(:drive, :shifted_at)
    located_at = @car_data.dig(:location, :ts)
    return true if shifted_at.blank? || located_at.blank? || located_at >= shifted_at

    (::Time.current.to_f * 1000) - shifted_at > POSITION_LAG_MS
  end

  # Out of Park. A car first heard already on the road has a leg open whose
  # start nobody saw, so it still arrives wherever it next parks.
  def underway(leg)
    return { leaving: leg[:parked] } if leg[:parked].present?

    leg.presence || { driving: true, carried: false }
  end

  # Whether the phone went with the car, asked once the car has left the spot
  # it was parked in — which is what makes it answerable without a timer. The
  # car's own departure is the clock.
  #
  # Sound on geometry rather than luck: Bluetooth reaches about ten metres, and
  # the car has gone about a hundred by the time it counts as gone. Riding in
  # it, the pairing holds. Left behind, it dropped at the end of the driveway,
  # necessarily before, and this says so.
  #
  # This is what keeps `travel:depart:home` firing at all. A pairing in the
  # garage no longer announces on its own (TravelResolver refuses it), and the
  # geofence has never once sent a departure, so without this nothing would
  # ever report him leaving his own house.
  def carrying_him?
    ::LocationCache.driving?
  end

  # The phone's copy goes `via: :car`: a pairing the car has corroborated by
  # actually driving off is not the raw radio edge that gets refused at home,
  # and it is the phone and the car arriving together, which TravelResolver
  # believes without the wait a lone phone arrival has.
  #
  # `from` is the spot a departure LEFT, so the car's own leg is placed where it
  # was parked - which is what makes `tesla_travel:depart:home` match.
  def travel_payload(action, source, from: nil)
    where = from || @car_data
    {
      action:    action,
      source:    source,
      via:       (TravelResolver::CAR if source == :phone),
      location:  where.dig(:location, :name),
      lat:       where.dig(:location, :lat),
      lng:       where.dig(:location, :lng),
      action    => where.dig(:location, :name),
      timestamp: ::Time.current,
    }.compact
  end

  def positioned?(data)
    coord_of(data).compact.length == 2
  end

  def coord_of(data)
    [data.dig(:location, :lat), data.dig(:location, :lng)]
  end

  # Fires when a nav trip is started, updated, or ended. "Started" =
  # destination appeared. "Ended" = destination went away. "Updated" =
  # destination changed (rerouted to a new place).
  def detect_trip_changes
    new_trip  = @car_data[:trip]
    prev_trip = @prev[:trip]

    new_dest  = new_trip&.dig(:destination)
    prev_dest = prev_trip&.dig(:destination)

    if prev_dest.nil? && new_dest.present?
      payload = trip_payload(new_trip)
      ::Arcana.invoke(@user, :tesla_trip_started, payload)
    elsif prev_dest.present? && new_dest.nil?
      empty = {}
      ::Arcana.invoke(@user, :tesla_trip_ended, empty)
    elsif prev_dest.present? && new_dest.present? && dest_changed?(prev_dest, new_dest)
      payload = trip_payload(new_trip)
      ::Arcana.invoke(@user, :tesla_trip_updated, payload)
    end
  end

  def trip_payload(trip)
    {
      destination_address: trip&.dig(:destination, :address),
      destination_lat:     trip&.dig(:destination, :lat),
      destination_lng:     trip&.dig(:destination, :lng),
      miles_to_arrival:    trip&.dig(:miles_to_arrival),
      minutes_to_arrival:  trip&.dig(:minutes_to_arrival),
    }
  end

  def dest_changed?(a, b)
    return false if a[:lat] == b[:lat] && a[:lng] == b[:lng]

    # A small lat/lng wiggle (GPS jitter, route refinement) shouldn't count
    # as a re-route. ~0.001 degrees ≈ 100 meters.
    (a[:lat].to_f - b[:lat].to_f).abs > 0.001 ||
      (a[:lng].to_f - b[:lng].to_f).abs > 0.001
  end

  # Maintain the Chores entries for soft-warned tires whose PSI is also
  # actually below threshold (both conditions must agree — Tesla's soft-
  # warning flag can stick on a stale cached value while the real pressure
  # is fine). Operates entirely on the composed car_data.tires section.
  def check_tire_pressure
    tires = @car_data[:tires]
    return unless tires.is_a?(Hash)

    chores = @user.list_by_name(:Chores)
    [:fl, :fr, :rl, :rr].each do |tire|
      psi  = tires[:"#{tire}_psi"]
      next if psi.nil?

      soft  = tires[:"#{tire}_soft"] == true
      label = "#{tire_label(tire)} tire pressure low"
      if soft && psi < TIRE_PRESSURE_LOW
        chores.ensure_item(label)
      else
        chores.remove(label)
      end
    end
  end

  def tire_label(tire)
    dir, side = tire.to_s.chars
    "#{dir == "f" ? "Front" : "Back"} #{side == "l" ? "Left" : "Right"}"
  end

  def invoke_tesla_spells
    ::Arcana.invoke(@user, :tesla, @raw)
  end

  def speed_in_record
    field_in_record(:VehicleSpeed)
  end

  # Field lookup that tolerates both Fleet-Telemetry envelope shapes:
  #   * flat:           { VehicleSpeed: 10 }
  #   * record_payload: { data: { VehicleSpeed: 10 }, msg: "...", … }
  #   * alert/error:    { data: [ ... ], msg: "alerts" }  ← Array, NOT Hash
  #
  # The Array shape used to crash every detect_* via
  # `@raw.dig(:data, :Field)` → TypeError "no implicit conversion of
  # Symbol into Integer" (Array#dig refused the symbol). Anything that
  # isn't a Hash data section now returns nil instead.
  def field_in_record(name)
    return @raw[name] if @raw.key?(name)
    return @raw[:data][name] if @raw[:data].is_a?(::Hash) && @raw[:data].key?(name)

    nil
  end

  def field_present_in_record?(name)
    @raw.key?(name) || (@raw[:data].is_a?(::Hash) && @raw[:data].key?(name))
  end
end

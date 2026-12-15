require "rails_helper"

# Locks in the cache architecture and the projection from raw caches → the
# clean :car_data schema:
#   :tesla_telemetry → raw deep-merged telemetry (current + section_ts + field_ts + history)
#   :tesla_endpoint  → last vehicle_data poll response
#   :car_data        → projected/normalized view: location, battery, charging,
#                      drive, trip, climate, doors, windows, tires, odometer.
# Every transformation (BAR→PSI, C→F, window enum → bool, HvacPower → bool,
# ChargeState ClearFaults filter, <invalid> sentinel stripping) happens during
# compose. Raw caches preserve what Tesla sent.
RSpec.describe TeslaCacheStore do
  let(:user) { User.me }

  before do
    [:tesla_telemetry, :tesla_endpoint, :car_data].each do |key|
      user.crystals.find_or_create_by!(key: key).update!(data: {})
    end
    allow_any_instance_of(AddressBook).to receive(:find_contact_near).and_return(nil)
    allow_any_instance_of(AddressBook).to receive(:reverse_geocode).and_return(nil)
  end

  # Tesla stamps its snapshots in epoch milliseconds, and compose_trip now reads
  # those stamps rather than trusting presence — so a trip spec has to say when.
  def ms_ago(ago) = ((Time.current - ago).to_f * 1000).round

  def telemetry_cache = user.crystals.get(:tesla_telemetry)
  def endpoint_cache  = user.crystals.get(:tesla_endpoint)
  def car_data        = user.crystals.get(:car_data) || {}

  describe "raw telemetry history + current" do
    it "stores history exactly as Tesla sent it — no formatting" do
      payload = { VehicleSpeed: "<invalid>", TpmsPressureFl: 3.0, FdWindow: "WindowStateClosed" }
      described_class.record_telemetry(payload)

      entry = telemetry_cache[:history].first
      expect(entry[:data]).to eq(payload)
    end

    it "strips '<invalid>' leaves before merging into current (so prior good values survive)" do
      described_class.record_telemetry(TpmsPressureFl: 3.0)
      described_class.record_telemetry(TpmsPressureFl: "<invalid>")

      expect(telemetry_cache[:current][:TpmsPressureFl]).to eq(3.0)
    end

    it "rewrites '<invalid>' VehicleSpeed to 0 pre-merge — sensor-offline = parked, not 'no update'" do
      described_class.record_telemetry(VehicleSpeed: 35)
      described_class.record_telemetry(VehicleSpeed: "<invalid>")

      expect(telemetry_cache[:current][:VehicleSpeed]).to eq(0)
    end

    it "strips '<invalid>' nested leaves without losing the rest of a sibling field" do
      described_class.record_telemetry(DoorState: { DriverFront: true, TrunkRear: false })
      described_class.record_telemetry(DoorState: { DriverFront: "<invalid>" })

      expect(telemetry_cache[:current][:DoorState]).to eq({ DriverFront: true, TrunkRear: false })
    end

    it "accumulates partial pushes via deep_merge" do
      described_class.record_telemetry(InsideTemp: 22.5)
      described_class.record_telemetry(OutsideTemp: 18.0)
      described_class.record_telemetry(InsideTemp: 23.0)

      expect(telemetry_cache[:current]).to include(InsideTemp: 23.0, OutsideTemp: 18.0)
    end

    it "caps history at HISTORY_LIMIT, newest first" do
      (described_class::HISTORY_LIMIT + 3).times do |i|
        described_class.record_telemetry(VehicleSpeed: i + 1)
      end

      history = telemetry_cache[:history]
      expect(history.length).to eq(described_class::HISTORY_LIMIT)
      expect(history.first[:data][:VehicleSpeed]).to eq(described_class::HISTORY_LIMIT + 3)
    end

    it "stamps section_ts when telemetry record includes a field for that section" do
      described_class.record_telemetry(HvacPower: "HvacPowerStateOn")
      expect(telemetry_cache[:section_ts][:climate]).to be_present
      expect(telemetry_cache[:section_ts][:drive]).to be_nil
    end
  end

  describe "car_data projection" do
    it "exposes battery from the endpoint poll" do
      described_class.record_endpoint(charge_state: { battery_level: 87, battery_range: 250.4, timestamp: 1 })
      expect(car_data[:battery]).to include(pct: 87, range_mi: 250.4)
    end

    it "exposes climate.hvac_on as true when telemetry says HvacPowerStateOn" do
      described_class.record_telemetry(HvacPower: "HvacPowerStateOn", InsideTemp: 22.0)
      expect(car_data.dig(:climate, :hvac_on)).to be(true)
      expect(car_data.dig(:climate, :inside_f)).to eq(71.6) # 22C → 71.6F
    end

    it "exposes climate.hvac_on as false for HvacPowerStateOff" do
      described_class.record_telemetry(HvacPower: "HvacPowerStateOff")
      expect(car_data.dig(:climate, :hvac_on)).to be(false)
    end

    it "falls back to endpoint is_climate_on when telemetry hasn't sent HvacPower" do
      described_class.record_endpoint(climate_state: { is_climate_on: true })
      expect(car_data.dig(:climate, :hvac_on)).to be(true)
    end

    it "exposes trip data from the endpoint poll when nav is active" do
      described_class.record_endpoint(drive_state: {
        active_route_latitude:           40.5,
        active_route_longitude:          -111.5,
        active_route_miles_to_arrival:   2.34,
        active_route_minutes_to_arrival: 6.7,
        timestamp:                       ms_ago(10.seconds),
      })
      expect(car_data[:trip]).to include(
        miles_to_arrival:   2.34,
        minutes_to_arrival: 6.7,
      )
      expect(car_data.dig(:trip, :destination)).to include(lat: 40.5, lng: -111.5)
    end

    it "resolves trip.destination.name from the address book (used by the dashboard route line)" do
      home = double(name: "Home", present?: true)
      allow_any_instance_of(AddressBook).to receive(:find_contact_near).with([40.5, -111.5], any_args).and_return(home)
      described_class.record_endpoint(drive_state: {
        active_route_latitude:           40.5,
        active_route_longitude:          -111.5,
        active_route_miles_to_arrival:   1.0,
        active_route_minutes_to_arrival: 2.0,
      })
      expect(car_data.dig(:trip, :destination, :name)).to eq("Home")
    end

    it "names a route by what the car calls it when no saved place is under the pin" do
      allow_any_instance_of(AddressBook).to receive(:reverse_geocode).and_return("Herriman")
      described_class.record_telemetry(
        DestinationLocation: { latitude: 40.479011, longitude: -111.999985 },
        DestinationName:     "Home",
        MinutesToArrival:    12.0,
      )

      expect(car_data.dig(:trip, :destination, :name)).to eq("Home")
    end

    it "drops the car's name for a route once a newer destination arrives without one" do
      allow_any_instance_of(AddressBook).to receive(:reverse_geocode).and_return("Herriman")
      described_class.record_telemetry(
        DestinationLocation: { latitude: 40.479011, longitude: -111.999985 },
        DestinationName:     "Home",
      )
      travel_to(1.minute.from_now) do
        described_class.record_telemetry(DestinationLocation: { latitude: 40.5, longitude: -111.5 })

        expect(car_data.dig(:trip, :destination, :name)).to eq("Herriman")
      end
    end

    it "names a polled route by the destination the car reported" do
      allow_any_instance_of(AddressBook).to receive(:reverse_geocode).and_return("Herriman")
      described_class.record_endpoint(drive_state: {
        active_route_latitude:           40.479011,
        active_route_longitude:          -111.999985,
        active_route_destination:        "Home",
        active_route_miles_to_arrival:   3.0,
        active_route_minutes_to_arrival: 8.0,
        timestamp:                       ms_ago(5.seconds),
      })

      expect(car_data.dig(:trip, :destination, :name)).to eq("Home")
    end

    it "heads for the route telemetry named after the last poll, not the one that poll held" do
      described_class.record_endpoint(drive_state: {
        active_route_latitude:  40.780523,
        active_route_longitude: -111.899058,
        timestamp:              ms_ago(30.minutes),
      })
      described_class.record_telemetry(
        DestinationLocation: { latitude: 40.480434, longitude: -111.998186 },
        MilesToArrival:      26.36,
        MinutesToArrival:    36.75,
      )

      expect(car_data.dig(:trip, :destination)).to include(lat: 40.480434, lng: -111.998186)
      expect(car_data.dig(:trip, :miles_to_arrival)).to eq(26.36)
    end

    it "keeps the poll's destination when telemetry's is older" do
      described_class.record_telemetry(DestinationLocation: { latitude: 40.480434, longitude: -111.998186 })
      travel_to(1.minute.from_now) do
        described_class.record_endpoint(drive_state: {
          active_route_latitude:           40.5,
          active_route_longitude:          -111.5,
          active_route_miles_to_arrival:   2.0,
          active_route_minutes_to_arrival: 4.0,
          timestamp:                       ms_ago(1.second),
        })

        expect(car_data.dig(:trip, :destination)).to include(lat: 40.5, lng: -111.5)
      end
    end

    it "returns no trip when nav is cleared (endpoint drops miles+minutes even if stale lat/lng linger)" do
      # Simulate a prior active route recorded in telemetry, then a nav-clear
      # reflected in the endpoint (miles/minutes gone, stale coords remain).
      described_class.record_telemetry(
        DestinationLocation: { latitude: 40.4, longitude: -112.0 },
        MilesToArrival:      1.85,
        MinutesToArrival:    3.5,
      )
      # The clear has to be the newer word, which is what a nav-clear is: the
      # route was reported, and then a later poll found it gone. An explicit
      # negative wins immediately rather than waiting out the staleness window.
      travel_to(1.minute.from_now) do
        described_class.record_endpoint(drive_state: {
          active_route_latitude:           40.4,
          active_route_longitude:          -112.0,
          active_route_miles_to_arrival:   nil,
          active_route_minutes_to_arrival: nil,
          timestamp:                       ms_ago(1.second),
        })

        expect(car_data[:trip]).to be_nil
      end
    end

    # The 2026-09-17 phantom: parked at home, and the route line still read
    # "→ Home (23mi/26min)" off a poll taken 46 minutes earlier while the car
    # really was 23 miles out. Neither source ever says "no route" — the
    # endpoint keeps its active_route_* fields until the next poll and telemetry
    # keeps its deep-merged copy forever — so the only thing that can retire a
    # finished drive is the age of the last word about it.
    it "drops a trip whose only evidence is an endpoint poll older than the window" do
      stamp = ms_ago(46.minutes)
      described_class.record_telemetry(RouteLine: "abc", MilesToArrival: 23.12)
      travel_to(40.minutes.from_now) do
        described_class.record_endpoint(drive_state: {
          active_route_latitude:           40.480434,
          active_route_longitude:          -111.998186,
          active_route_miles_to_arrival:   23.12,
          active_route_minutes_to_arrival: 26.3,
          timestamp:                       stamp,
        })

        expect(car_data[:trip]).to be_nil
      end
    end

    # Arrival is the direct answer the staleness window can only approximate:
    # the car is at the place it was routing to, so there is nothing left to
    # count down. Retires the route on the position alone, no waiting.
    it "drops the trip the moment the car is at its own destination" do
      described_class.record_telemetry(
        RouteLine:           "abc",
        Location:            { latitude: 40.480396, longitude: -111.99818 },
        DestinationLocation: { latitude: 40.480434, longitude: -111.998186 },
        MilesToArrival:      0.1,
        MinutesToArrival:    1.0,
      )

      expect(car_data.dig(:location, :lat)).to eq(40.480396)
      expect(car_data[:trip]).to be_nil
    end

    it "keeps the trip while the car is still short of the destination" do
      described_class.record_telemetry(
        RouteLine:           "abc",
        Location:            { latitude: 40.52, longitude: -111.99818 },
        DestinationLocation: { latitude: 40.480434, longitude: -111.998186 },
        MilesToArrival:      2.8,
        MinutesToArrival:    6.0,
      )

      expect(car_data[:trip]).to include(miles_to_arrival: 2.8)
    end

    it "keeps a route set from the driveway to somewhere else" do
      # Sitting at home is not arrival at a destination that isn't home.
      described_class.record_telemetry(
        RouteLine:           "abc",
        Location:            { latitude: 40.480396, longitude: -111.99818 },
        DestinationLocation: { latitude: 40.77158, longitude: -111.899307 },
        MilesToArrival:      23.12,
        MinutesToArrival:    26.3,
      )

      expect(car_data[:trip]).to include(miles_to_arrival: 23.12)
    end

    it "keeps a trip alive on a fresh telemetry push when the last poll predates it" do
      described_class.record_endpoint(drive_state: {
        active_route_miles_to_arrival:   nil,
        active_route_minutes_to_arrival: nil,
        timestamp:                       ms_ago(40.minutes),
      })
      described_class.record_telemetry(
        RouteLine:           "abc",
        DestinationLocation: { latitude: 40.5, longitude: -111.5 },
        MilesToArrival:      4.2,
        MinutesToArrival:    9.1,
      )

      expect(car_data[:trip]).to include(miles_to_arrival: 4.2, minutes_to_arrival: 9.1)
      expect(car_data.dig(:trip, :destination)).to include(lat: 40.5, lng: -111.5)
    end

    it "prefers the countdown from whichever source restated it last" do
      described_class.record_endpoint(drive_state: {
        active_route_latitude:           40.5,
        active_route_longitude:          -111.5,
        active_route_miles_to_arrival:   23.12,
        active_route_minutes_to_arrival: 26.3,
        timestamp:                       ms_ago(4.minutes),
      })
      described_class.record_telemetry(MilesToArrival: 2.68, MinutesToArrival: 5.24)

      expect(car_data[:trip]).to include(miles_to_arrival: 2.68, minutes_to_arrival: 5.24)
      # The address string only the poll carries survives the swap.
      expect(car_data.dig(:trip, :destination)).to include(lat: 40.5, lng: -111.5)
    end

    it "stamps the countdown with when its chosen source said it" do
      poll_ms = ms_ago(10.seconds)
      described_class.record_endpoint(drive_state: {
        active_route_latitude:           40.5,
        active_route_longitude:          -111.5,
        active_route_miles_to_arrival:   23.12,
        active_route_minutes_to_arrival: 26.3,
        timestamp:                       poll_ms,
      })
      expect(car_data.dig(:trip, :countdown_ts)).to eq(poll_ms)

      described_class.record_telemetry(MilesToArrival: 2.68, MinutesToArrival: 5.24)
      expect(car_data.dig(:trip, :countdown_ts)).to eq(telemetry_cache.dig(:field_ts, :MilesToArrival))
    end

    it "drops the trip when the car reports no countdown, despite the last route's leftovers" do
      described_class.record_telemetry(
        RouteLine:           "abc",
        Location:            { latitude: 40.48, longitude: -112.0 },
        DestinationLocation: { latitude: 40.479011, longitude: -111.999985 },
        MilesToArrival:      0.17,
        MinutesToArrival:    0.58,
      )

      # The car parks, sleeps, and a day later wakes to send a full snapshot:
      # the old destination in full, the countdown `<invalid>`.
      travel_to(1.day.from_now) do
        described_class.record_telemetry(RouteLine: "EgUN5BNiPhIHDdhhTD4QAQ==")
        described_class.record_telemetry(
          Location:            { latitude: 40.480393, longitude: -111.998185 },
          Gear:                "<invalid>",
          MilesToArrival:      "<invalid>",
          MinutesToArrival:    "<invalid>",
          OriginLocation:      { latitude: 40.625496, longitude: -112.303833 },
          DestinationName:     "9343 S 1300 E",
          DestinationLocation: { latitude: 40.479011, longitude: -111.999985 },
        )

        expect(car_data[:trip]).to be_nil
      end
    end

    it "takes the next route after a route-off record" do
      described_class.record_telemetry(
        MilesToArrival:      "<invalid>",
        MinutesToArrival:    "<invalid>",
        DestinationLocation: { latitude: 40.479011, longitude: -111.999985 },
      )
      described_class.record_telemetry(
        RouteLine:           "abc",
        DestinationLocation: { latitude: 40.77158, longitude: -111.899307 },
        MilesToArrival:      23.12,
        MinutesToArrival:    26.3,
      )

      expect(car_data[:trip]).to include(miles_to_arrival: 23.12)
    end

    it "does not resurrect a trip once both sources have gone quiet" do
      described_class.record_telemetry(
        RouteLine:           "abc",
        DestinationLocation: { latitude: 40.5, longitude: -111.5 },
        MilesToArrival:      2.68,
        MinutesToArrival:    5.24,
      )
      expect(car_data[:trip]).to be_present

      # Parked. Only non-trip telemetry keeps arriving, exactly as it does in
      # production — which is what kept `updated_at` reading "just now".
      travel_to(5.minutes.from_now) do
        described_class.record_telemetry(Gear: "ShiftStateP", ChargeState: "Charging")

        expect(car_data[:trip]).to be_nil
        expect(car_data[:updated_at]).to be_within(2000).of((Time.current.to_f * 1000).round)
      end
    end

    describe "drive.shift normalization" do
      it "accepts the enum-string, single-letter and integer-as-string forms" do
        { "ShiftStateP" => ["P", true], "D" => ["D", false], "2" => ["P", true] }.each do |gear, (shift, parked)|
          described_class.record_telemetry(Gear: gear)

          expect(car_data.dig(:drive, :shift)).to eq(shift), gear
          expect(car_data.dig(:drive, :parked)).to be(parked), gear
        end
      end

      it "falls through to endpoint drive_state.shift_state when telemetry hasn't sent Gear" do
        described_class.record_endpoint(drive_state: { shift_state: "D", speed: 0, timestamp: 1 })
        expect(car_data.dig(:drive, :shift)).to eq("D")
      end

      it "drops unknown shift shapes (returns nil rather than poisoning .parked)" do
        described_class.record_telemetry(Gear: "ShiftStateQuasar")
        expect(car_data.dig(:drive, :shift)).to be_nil
        expect(car_data.dig(:drive, :parked)).to be(false)
      end

      it "telemetry Gear wins over endpoint shift_state (endpoint poll can be stale mid-drive)" do
        described_class.record_endpoint(drive_state: { shift_state: "P", speed: 0, timestamp: 1 })
        described_class.record_telemetry(Gear: "ShiftStateD", VehicleSpeed: 25)

        expect(car_data.dig(:drive, :shift)).to eq("D")
        expect(car_data.dig(:drive, :parked)).to be(false)
        expect(car_data.dig(:drive, :speed_mph)).to eq(25)
      end

      # Gear is pushed on CHANGE only, so a missed record (bridge restart,
      # downtime) strands the merged value until the next physical shift.
      # A later endpoint poll is then the more truthful source.
      it "a LATER endpoint poll overrides a stale telemetry Gear" do
        described_class.record_telemetry(Gear: "ShiftStateP")
        travel 1.hour
        described_class.record_endpoint(drive_state: { shift_state: "D", speed: 61, timestamp: 2 })

        expect(car_data.dig(:drive, :shift)).to eq("D")
        expect(car_data.dig(:drive, :parked)).to be(false)
      end

      # The bug as it actually presented: 69mph in Park. VehicleSpeed shares
      # the :drive section with Gear, so the section stamp kept looking fresh
      # on every speed tick while Gear itself was an hour old.
      it "a speed push does not refresh a stale Gear (69mph in Park)" do
        described_class.record_telemetry(Gear: "ShiftStateP")
        travel 1.hour
        described_class.record_endpoint(drive_state: { shift_state: "D", speed: 0, timestamp: 2 })
        travel 1.hour
        described_class.record_telemetry(VehicleSpeed: 69)

        expect(car_data.dig(:drive, :speed_mph)).to eq(69)
        expect(car_data.dig(:drive, :shift)).to eq("D")
        expect(car_data.dig(:drive, :parked)).to be(false)
      end
    end

    it "filters 'ClearFaults' (transient pulse) from charging.state" do
      described_class.record_endpoint(charge_state: { battery_level: 50, charging_state: "Charging" })
      described_class.record_telemetry(ChargeState: "ClearFaults")
      expect(car_data.dig(:charging, :state)).to eq("Charging")
    end

    it "endpoint charging_state=Disconnected overrides stale telemetry Idle (Tesla doesn't push Disconnected via telemetry)" do
      described_class.record_telemetry(ChargeState: "Idle")
      described_class.record_endpoint(charge_state: { battery_level: 90, charging_state: "Disconnected" })
      expect(car_data.dig(:charging, :state)).to eq("Disconnected")
      expect(car_data.dig(:charging, :active)).to be(false)
    end

    it "fresh telemetry wins over a stale endpoint snapshot (timestamp-based)" do
      # Endpoint polled first (older), then telemetry pushes a live update.
      described_class.record_endpoint(charge_state: { battery_level: 30, charging_state: "Disconnected" })
      described_class.record_telemetry(ChargeState: "Enable")
      expect(car_data.dig(:charging, :state)).to eq("Starting")
      expect(car_data.dig(:charging, :active)).to be(true)
    end

    it "says telemetry's charger steps in the car's own words" do
      words = %w[Startup QualifyLineConfig WaitForLineVoltage Enable Charging Shutdown Complete]
      said = words.map { |word|
        described_class.record_telemetry(ChargeState: word)
        car_data.dig(:charging, :state)
      }

      expect(said).to eq(%w[Starting Starting Starting Starting Charging Stopped Complete])
    end

    it "reads a fresh telemetry Idle as the endpoint's resting state, or stopped while it says charging" do
      described_class.record_endpoint(charge_state: { battery_level: 90, charging_state: "Disconnected" })
      travel_to(1.minute.from_now) { described_class.record_telemetry(ChargeState: "Idle") }
      unplugged = car_data[:charging].slice(:state, :active)

      described_class.record_endpoint(charge_state: { battery_level: 90, charging_state: "Charging" })
      travel_to(2.minutes.from_now) { described_class.record_telemetry(ChargeState: "Idle") }
      plugged = car_data[:charging].slice(:state, :active)

      expect(unplugged).to eq(state: "Disconnected", active: false)
      expect(plugged).to eq(state: "Stopped", active: false)
    end

    describe "the car's DetailedChargeState" do
      let(:before_plug_in) { { battery_level: 97, charging_state: "Disconnected" } }

      it "reads a plug-in after a poll that said Disconnected as plugged in" do
        described_class.record_endpoint(charge_state: before_plug_in)
        travel 1.minute
        described_class.record_telemetry(ChargeState: "Enable", DetailedChargeState: "DetailedChargeStateStarting")
        travel 16.minutes
        described_class.record_telemetry(ChargeState: "ClearFaults")
        described_class.record_telemetry(ChargeState: "Idle", DetailedChargeState: "DetailedChargeStateStopped")

        expect(car_data[:charging].slice(:state, :active)).to eq(state: "Stopped", active: false)
      end

      it "holds through a charger step that doesn't repeat it" do
        described_class.record_endpoint(charge_state: before_plug_in)
        travel 1.minute
        described_class.record_telemetry(DetailedChargeState: "DetailedChargeStateCharging")
        travel 1.minute
        described_class.record_telemetry(ChargeState: "Idle")

        expect(car_data[:charging].slice(:state, :active)).to eq(state: "Charging", active: true)
      end

      it "reads an unplug as Disconnected" do
        described_class.record_telemetry(DetailedChargeState: "DetailedChargeStateCharging")
        travel 1.minute
        described_class.record_telemetry(ChargeState: "Idle", DetailedChargeState: "DetailedChargeStateDisconnected")

        expect(car_data[:charging].slice(:state, :active)).to eq(state: "Disconnected", active: false)
      end

      it "gives way to a newer poll, and to the charger when it says Unknown" do
        described_class.record_telemetry(DetailedChargeState: "DetailedChargeStateCharging")
        travel 1.minute
        described_class.record_endpoint(charge_state: { battery_level: 100, charging_state: "Complete" })
        after_poll = car_data.dig(:charging, :state)

        travel 1.minute
        described_class.record_telemetry(ChargeState: "Enable", DetailedChargeState: "DetailedChargeStateUnknown")

        expect([after_poll, car_data.dig(:charging, :state)]).to eq(%w[Complete Starting])
      end
    end

    it "fresh endpoint wins over stale telemetry (unplug: tel goes silent at Idle, endpoint later polls Disconnected)" do
      described_class.record_telemetry(ChargeState: "Idle")
      # Simulate the endpoint poll landing after the tel Idle push (typical unplug sequence).
      described_class.record_endpoint(charge_state: { battery_level: 90, charging_state: "Disconnected" })
      expect(car_data.dig(:charging, :state)).to eq("Disconnected")
    end

    it "rewrites '<invalid>' Gear to ShiftStateP pre-merge (Tesla's key-out signal)" do
      described_class.record_telemetry(Gear: "ShiftStateR")
      described_class.record_telemetry(Gear: "<invalid>")
      expect(car_data.dig(:drive, :shift)).to eq("P")
      expect(car_data.dig(:drive, :parked)).to be(true)
    end

    it "maps DoorState (PascalCase telemetry) to descriptive keys in doors" do
      described_class.record_telemetry(DoorState: {
        DriverFront: true, TrunkFront: false, TrunkRear: true,
      })
      expect(car_data.dig(:doors, :driver_front)).to be(true)
      expect(car_data.dig(:doors, :frunk)).to be(false)
      expect(car_data.dig(:doors, :trunk)).to be(true)
    end

    it "believes a poll taken after the last DoorState push" do
      travel_to(1.minute.ago) {
        described_class.record_telemetry(DoorState: { TrunkRear: false }, Locked: true)
      }
      described_class.record_endpoint(vehicle_state: { rt: 32, locked: false, timestamp: ms_ago(0) })

      expect(car_data.dig(:doors, :trunk)).to eq(32)
      expect(car_data.dig(:doors, :locked)).to be(false)
    end

    it "keeps a DoorState push that arrived after the poll" do
      described_class.record_endpoint(vehicle_state: { rt: 32, locked: false, timestamp: ms_ago(1.minute) })
      described_class.record_telemetry(DoorState: { TrunkRear: false }, Locked: true)

      expect(car_data.dig(:doors, :trunk)).to be(false)
      expect(car_data.dig(:doors, :locked)).to be(true)
    end

    it "normalizes window-state strings to bool open/closed (matching door key names)" do
      described_class.record_telemetry(FdWindow: "WindowStateClosed", FpWindow: "WindowStateVent")
      expect(car_data.dig(:windows, :driver_front)).to be(false)
      expect(car_data.dig(:windows, :passenger_front)).to be(true)
    end

    it "converts BAR tire pressures to PSI in tires section" do
      described_class.record_endpoint(vehicle_state: {
        tpms_pressure_fl: 3.0, tpms_pressure_fr: 3.1, tpms_pressure_rl: 2.95, tpms_pressure_rr: 2.975
      })
      expect(car_data.dig(:tires, :fl_psi)).to eq(43.5)
      expect(car_data.dig(:tires, :fr_psi)).to eq(45.0)
    end

    it "omits tire psi when sensor offline" do
      described_class.record_endpoint(vehicle_state: { tpms_pressure_fl: 3.0, tpms_pressure_fr: 0 })
      expect(car_data.dig(:tires, :fl_psi)).to eq(43.5)
      expect(car_data.dig(:tires, :fr_psi)).to be_nil
    end

    it "exposes per-tire soft/hard warnings from endpoint" do
      described_class.record_endpoint(vehicle_state: {
        tpms_pressure_fl: 3.0, tpms_soft_warning_fl: true, tpms_hard_warning_fl: false
      })
      expect(car_data.dig(:tires, :fl_soft)).to be(true)
      expect(car_data.dig(:tires, :fl_hard)).to be(false)
    end
  end

  describe "location overlay" do
    it "applies a partial Location (lat only) without clobbering existing lng" do
      described_class.record_endpoint(drive_state: { latitude: 40.0, longitude: -111.0 })
      described_class.record_telemetry(Location: { latitude: 40.5 })
      expect(car_data.dig(:location, :lat)).to eq(40.5)
      expect(car_data.dig(:location, :lng)).to eq(-111.0)
    end

    it "believes a poll taken after the last Location push" do
      described_class.record_telemetry(Location: { latitude: 40.5, longitude: -111.5 })
      described_class.record_endpoint(drive_state: {
        latitude:  40.6,
        longitude: -111.6,
        heading:   90,
        timestamp: ms_ago(-1.second),
      })

      expect(car_data[:location]).to include(lat: 40.6, lng: -111.6, heading: 90.0)
    end

    it "keeps the Location push over an older poll" do
      described_class.record_endpoint(drive_state: { latitude: 40.6, longitude: -111.6, timestamp: ms_ago(5.minutes) })
      described_class.record_telemetry(Location: { latitude: 40.5, longitude: -111.5 })

      expect(car_data[:location]).to include(lat: 40.5, lng: -111.5)
    end

    it "uses telemetry Location when both coords present" do
      described_class.record_telemetry(Location: { latitude: 40.5, longitude: -111.5 })
      expect(car_data.dig(:location, :lat)).to eq(40.5)
      expect(car_data.dig(:location, :lng)).to eq(-111.5)
    end

    it "sets location.name from matched contact when one is nearby" do
      contact = double(name: "Home", present?: true)
      allow_any_instance_of(AddressBook).to receive(:find_contact_near).and_return(contact)
      described_class.record_telemetry(Location: { latitude: 40.5, longitude: -111.5 })
      expect(car_data.dig(:location, :name)).to eq("Home")
    end

    it "says whether the car is at home" do
      allow(LocationCache).to receive(:at_home?).and_return(false)
      allow(LocationCache).to receive(:at_home?).with([40.48, -111.998]).and_return(true)

      described_class.record_telemetry(Location: { latitude: 40.48, longitude: -111.998 })
      expect(car_data.dig(:location, :home)).to be(true)

      described_class.record_telemetry(Location: { latitude: 40.6, longitude: -111.5 })
      expect(car_data.dig(:location, :home)).to be(false)
    end

    it "falls back to reverse-geocoded city when no contact is near" do
      allow_any_instance_of(AddressBook).to receive(:find_contact_near).and_return(nil)
      allow_any_instance_of(AddressBook).to receive(:reverse_geocode).and_return("Salt Lake City")
      described_class.record_telemetry(Location: { latitude: 40.7, longitude: -111.9 })
      expect(car_data.dig(:location, :name)).to eq("Salt Lake City")
    end

    # `ts` moves on every push; `moved_at` is when the car last went somewhere.
    it "keeps moved_at while the car stays put and restarts it once it leaves" do
      first = Time.current
      travel_to(first) { described_class.record_telemetry(Location: { latitude: 40.5, longitude: -111.5 }) }
      first_ms = car_data.dig(:location, :moved_at)

      travel_to(first + 10.minutes) {
        described_class.record_telemetry(Location: { latitude: 40.50001, longitude: -111.50001 })
      }
      expect(car_data.dig(:location, :moved_at)).to eq(first_ms)
      expect(car_data.dig(:location, :ts)).to be > first_ms

      travel_to(first + 20.minutes) { described_class.record_telemetry(Location: { latitude: 40.6, longitude: -111.5 }) }
      expect(car_data.dig(:location, :moved_at)).to eq(car_data.dig(:location, :ts))
      expect(car_data.dig(:location, :moved_at)).to be > first_ms
    end

    it "keeps drive.shifted_at across speed ticks and restarts it on a gear change" do
      first = Time.current
      travel_to(first) { described_class.record_telemetry(Gear: "ShiftStateP") }
      first_ms = car_data.dig(:drive, :shifted_at)

      travel_to(first + 10.minutes) { described_class.record_telemetry(VehicleSpeed: 0, Gear: "ShiftStateP") }
      expect(car_data.dig(:drive, :shifted_at)).to eq(first_ms)

      travel_to(first + 20.minutes) { described_class.record_telemetry(Gear: "ShiftStateD") }
      expect(car_data.dig(:drive, :shifted_at)).to be > first_ms
    end
  end

  # `updated_at` is what the dashboard renders as "x ago". It has to mean "when
  # Tesla last told us something" — a poll that asks and learns nothing is not
  # an update, and reporting it as one hid an 18-hour telemetry outage behind a
  # timestamp that never read older than the hourly poll interval.
  describe "updated_at freshness" do
    it "uses Tesla's own section timestamps, not the clock at poll time" do
      travel_to(Time.zone.at(2_000)) {
        described_class.record_endpoint(climate_state: { is_climate_on: true, timestamp: 1_000 })
      }
      expect(car_data[:updated_at]).to eq(1_000)
    end

    it "does not advance when a later poll returns the same stale snapshot" do
      snapshot = { charge_state: { battery_level: 80, battery_range: 200.0, timestamp: 1_000 } }
      described_class.record_endpoint(snapshot)
      travel_to(Time.zone.at(9_999)) { described_class.record_endpoint(snapshot) }
      expect(car_data[:updated_at]).to eq(1_000)
    end

    it "advances when the poll comes back with a newer section timestamp" do
      described_class.record_endpoint(charge_state: { battery_level: 80, timestamp: 1_000 })
      described_class.record_endpoint(charge_state: { battery_level: 81, timestamp: 5_000 })
      expect(car_data[:updated_at]).to eq(5_000)
    end

    it "takes the newest section when the poll's sections disagree" do
      described_class.record_endpoint(
        charge_state:  { battery_level: 80, timestamp: 1_000 },
        climate_state: { is_climate_on: true, timestamp: 7_000 },
        drive_state:   { shift_state: "P", timestamp: 3_000 },
      )
      expect(car_data[:updated_at]).to eq(7_000)
    end

    it "still counts an arriving telemetry record as an update" do
      described_class.record_endpoint(charge_state: { battery_level: 80, timestamp: 1_000 })
      travel_to(Time.zone.at(8)) { described_class.record_telemetry(HvacPower: "HvacPowerStateOn") }
      expect(car_data[:updated_at]).to eq(8_000)
    end

    it "reports no freshness at all rather than a fake one when nothing has arrived" do
      described_class.record_endpoint(state: "online", vin: "5YJ3E1EA9NF355991")
      expect(car_data).not_to have_key(:updated_at)
    end
  end

  describe "the tesla_state invocation" do
    let(:fired) { [] }

    before do
      allow(Arcana).to receive(:invoke) { |_user, scope, data={}, **| fired << [scope, data] }
    end

    it "carries only the sections a telemetry record touched, in composed units" do
      described_class.record_telemetry(TpmsPressureFl: 3.0, Odometer: 1234.56)

      scope, data = fired.last
      expect(scope).to eq(:tesla_state)
      expect(data[:sections]).to contain_exactly(:tires, :odometer)
      expect(data[:tires][:fl_psi]).to eq(43.5)
      expect(data).not_to have_key(:climate)
      expect(Arcana::AttunementMatch.call("tesla_state:sections:tires", :tesla_state, data)).to be(true)
      climate = Arcana::AttunementMatch.call("tesla_state:sections:climate", :tesla_state, data)
      expect(climate).to be(false)
    end

    it "carries every reported section from a poll" do
      described_class.record_endpoint(
        state:         "online",
        vehicle_state: { odometer: 1200.0, tpms_pressure_fl: 3.0, timestamp: ms_ago(1.minute) },
      )

      expect(fired.last.last[:sections]).to include(:tires, :odometer)
    end
  end
end

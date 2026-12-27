require "rails_helper"

# Locks in the side-effect detections owned by TeslaTelemetry: the Arcana
# invocations that fire on real state changes (drive start/stop, charge
# transition, HVAC on/off, trip start/update/end), and the tire-pressure
# chore-maintenance check. All raw recording / projection lives in
# TeslaCacheStore and is covered there.
RSpec.describe TeslaTelemetry do
  let(:user) { User.me }

  before do
    [:tesla_endpoint, :tesla_telemetry, :car_data].each do |key|
      user.crystals.find_or_create_by!(key: key).update!(data: {})
    end
    allow(::TeslaCommand).to receive(:broadcast)
    # Stub one level below Arcana.invoke so RSpec's verify_partial_doubles
    # doesn't choke on the kwargs-vs-positional hash binding when we call
    # Arcana.invoke(user, :scope, { ... }). Arcana.invoke itself runs normally
    # and forwards to ::Arcana::Casting.invoke, where we capture the call.
    @invocations = []
    allow(::Arcana::Casting).to receive(:invoke) { |*a, **k|
      @invocations << [a, k]
      nil
    }
    allow(::TeslaParkedLocationWorker).to receive(:perform_async)
    allow(::TeslaParkedLocationWorker).to receive(:perform_in)
    allow_any_instance_of(AddressBook).to receive(:find_contact_near).and_return(nil)
    allow_any_instance_of(AddressBook).to receive(:reverse_geocode).and_return(nil)
  end

  def seed_endpoint(snapshot)
    user.crystals.set(:tesla_endpoint, { current: snapshot, timestamp: 1 })
  end

  def seed_car_data(snapshot)
    user.crystals.set(:car_data, snapshot)
  end

  delegate :process, to: :described_class

  def invoked?(scope, data_match=nil)
    @invocations.any? { |(args, _kw)|
      next false unless args[1] == scope

      data_match.nil? || data_match.call(args[2])
    }
  end

  describe "envelope unwrapping" do
    it "reads from the inner :data hash when given Fleet Telemetry's record_payload shape" do
      process({ data: { ChargeState: "Charging" }, metadata: { vin: "X" }, msg: "record_payload" })
      expect(user.crystals.get(:car_data).dig(:charging, :state)).to eq("Charging")
    end

    it "handles a flat hash" do
      process(ChargeState: "Idle")
      expect(user.crystals.get(:car_data).dig(:charging, :state)).to eq("Stopped")
    end

    it "tolerates Fleet Telemetry's alert envelope where :data is an Array (no Symbol-into-Integer crash)" do
      # Real-world shape from Fleet Telemetry's alert/error payloads —
      # used to blow up every detect_* via `@raw.dig(:data, :Field)`
      # because Array#dig refuses a Symbol index.
      seed_car_data(drive: { speed_mph: 0 })
      expect { process({ data: [{ name: "VCFRONT_a460_railVoltage" }], msg: "alerts" }) }.not_to raise_error
      expect(invoked?(:tesla_drive_start)).to be(false)
      expect(invoked?(:tesla_parked)).to be(false)
    end
  end

  describe "#detect_charge_changes" do
    it "announces a plug-in the car states only through DetailedChargeState" do
      seed_endpoint(charge_state: { charging_state: "Disconnected" })
      seed_car_data(charging: { state: "Disconnected" })
      process(DetailedChargeState: "DetailedChargeStateStopped")

      expect(invoked?(:tesla_charge, ->(data) { data[:state] == "Stopped" })).to be(true)
    end
  end

  describe "#detect_hvac_changes" do
    it "fires :tesla_hvac_on when HvacPower transitions to on" do
      seed_car_data(climate: { hvac_on: false })
      process(HvacPower: "HvacPowerStateOn")
      expect(invoked?(:tesla_hvac_on)).to be(true)
    end

    it "fires :tesla_hvac_off when HvacPower transitions to off" do
      seed_car_data(climate: { hvac_on: true })
      process(HvacPower: "HvacPowerStateOff")
      expect(invoked?(:tesla_hvac_off)).to be(true)
    end

    it "does NOT fire when HvacPower stays the same" do
      seed_car_data(climate: { hvac_on: true })
      process(HvacPower: "HvacPowerStateOn")
      expect(invoked?(:tesla_hvac_on)).to be(false)
      expect(invoked?(:tesla_hvac_off)).to be(false)
    end

    it "does NOT fire when HvacPower isn't in the inbound record" do
      seed_car_data(climate: { hvac_on: true })
      process(VehicleSpeed: 10)
      expect(invoked?(:tesla_hvac_off)).to be(false)
    end
  end

  describe "#detect_trip_changes" do
    let(:dest) { { latitude: 40.5, longitude: -111.5 } }
    let(:other_dest) { { latitude: 41.0, longitude: -112.0 } }

    it "fires :tesla_trip_started when destination appears" do
      seed_car_data(trip: nil)
      seed_endpoint(drive_state: {
        active_route_latitude:           40.5,
        active_route_longitude:          -111.5,
        active_route_miles_to_arrival:   5.0,
        active_route_minutes_to_arrival: 10.0,
      })
      process(DestinationLocation: dest, MilesToArrival: 5.0, MinutesToArrival: 10.0)
      expect(invoked?(:tesla_trip_started) { |d| d.key?(:destination_lat) }).to be(true)
    end

    it "fires :tesla_trip_updated when destination changes to a new location" do
      seed_car_data(trip: { destination: { lat: 40.5, lng: -111.5 } })
      seed_endpoint(drive_state: {
        active_route_latitude:           41.0,
        active_route_longitude:          -112.0,
        active_route_miles_to_arrival:   8.0,
        active_route_minutes_to_arrival: 15.0,
      })
      process(DestinationLocation: other_dest)
      expect(invoked?(:tesla_trip_updated) { |d| d.key?(:destination_lat) }).to be(true)
    end

    it "does NOT re-fire trip_updated for tiny GPS jitter" do
      seed_car_data(trip: { destination: { lat: 40.5, lng: -111.5 } })
      process(DestinationLocation: { latitude: 40.5001, longitude: -111.5001 })
      expect(invoked?(:tesla_trip_updated)).to be(false)
    end
  end

  describe "#detect_drive_changes" do
    it "fires :tesla_drive_start when speed goes 0 → positive" do
      seed_car_data(drive: { speed_mph: 0 })
      process(VehicleSpeed: 35)
      expect(invoked?(:tesla_drive_start) { |d| d == { speed: 35 } }).to be(true)
    end

    it "fires :tesla_drive_stop when speed goes positive → 0" do
      seed_car_data(drive: { speed_mph: 35 })
      process(VehicleSpeed: 0)
      expect(invoked?(:tesla_drive_stop)).to be(true)
    end

    it "skips '<invalid>' VehicleSpeed records (sensor offline, not a real stop)" do
      seed_car_data(drive: { speed_mph: 35 })
      process(VehicleSpeed: "<invalid>")
      expect(invoked?(:tesla_drive_stop)).to be(false)
    end
  end

  describe "#detect_shift_changes" do
    it "fires :tesla_shift on any gear transition with { shift, previous }" do
      seed_car_data(drive: { speed_mph: 0, shift: "D" })
      process(Gear: "ShiftStateN")
      expect(invoked?(:tesla_shift) { |d| d[:shift] == "N" && d[:previous] == "D" }).to be(true)
    end

    it "does NOT fire when shift is unchanged" do
      seed_car_data(drive: { speed_mph: 0, shift: "N" })
      process(Gear: "ShiftStateN")
      expect(invoked?(:tesla_shift)).to be(false)
    end

    it "does NOT fire on '<invalid>' Gear records, and neither does parking" do
      seed_car_data(drive: { speed_mph: 0, shift: "D" })
      process(Gear: "<invalid>")
      expect(invoked?(:tesla_shift)).to be(false)
      expect(invoked?(:tesla_parked)).to be(false)
    end
  end

  describe "#detect_park_changes" do
    it "fires :tesla_parked, alongside :tesla_shift, on shift INTO P (from D)" do
      seed_car_data(drive: { speed_mph: 0, shift: "D" })
      process(Gear: "ShiftStateP")
      expect(invoked?(:tesla_parked) { |d| d[:shift] == "P" && d[:previous] == "D" }).to be(true)
      expect(invoked?(:tesla_shift) { |d| d[:shift] == "P" }).to be(true)
    end

    it "accepts short-form 'P' shift values" do
      seed_car_data(drive: { speed_mph: 0, shift: "D" })
      process(Gear: "P")
      expect(invoked?(:tesla_parked)).to be(true)
    end

    it "does NOT fire when shift stays at P" do
      seed_car_data(drive: { speed_mph: 0, shift: "P", parked: true })
      process(Gear: "ShiftStateP")
      expect(invoked?(:tesla_parked)).to be(false)
    end

    it "does NOT fire on transitions to non-park gears (D, R, N)" do
      seed_car_data(drive: { speed_mph: 0, shift: "P" })
      process(Gear: "ShiftStateD")
      expect(invoked?(:tesla_parked)).to be(false)
    end

    it "does NOT fire when Gear isn't in the inbound record at all" do
      seed_car_data(drive: { speed_mph: 0, shift: "D" })
      process(VehicleSpeed: 5)
      expect(invoked?(:tesla_parked)).to be(false)
    end
  end

  describe "#check_tire_pressure" do
    let(:chores) { instance_double(List, ensure_item: nil, remove: nil) }

    before { allow(user).to receive(:list_by_name).with(:Chores).and_return(chores) }

    it "does NOT add chore items when all tires are healthy" do
      seed_endpoint(vehicle_state: {
        tpms_pressure_fl:     3.0,
        tpms_pressure_fr:     3.1,
        tpms_pressure_rl:     2.95,
        tpms_pressure_rr:     2.975,
        tpms_soft_warning_fl: false,
        tpms_soft_warning_fr: false,
        tpms_soft_warning_rl: false,
        tpms_soft_warning_rr: false,
      })
      process(ChargeState: "Idle")
      expect(chores).not_to have_received(:ensure_item)
    end

    it "flags only the soft-warned + truly-low tire" do
      seed_endpoint(vehicle_state: {
        tpms_pressure_fl:     41.0,
        tpms_pressure_fr:     41.5,
        tpms_pressure_rl:     35.0,
        tpms_pressure_rr:     42.0,
        tpms_soft_warning_fl: false,
        tpms_soft_warning_fr: false,
        tpms_soft_warning_rl: true,
        tpms_soft_warning_rr: false,
      })
      process(ChargeState: "Idle")
      expect(chores).to have_received(:ensure_item).with("Back Left tire pressure low")
      expect(chores).not_to have_received(:ensure_item).with(/Front/)
    end
  end

  # The car is the only thing in the house that knows it went somewhere
  # without Rocco. Scoped to the home boundary: every other place name that
  # changes mid-drive is a city, not a leg.
  describe "the car's travel legs" do
    let(:home) { [40.48038, -111.99827] }
    let(:down_the_road) { [40.48250, -111.99827] }
    let(:away) { [40.52292, -111.85389] }

    before { user.crystals.find_or_create_by!(key: :car_leg).update!(data: {}) }

    # filter_map, not select.pluck(2): the rows are [args, kwargs] pairs, and
    # `pluck(2)` indexes the PAIR rather than the args inside it.
    def travel_invocations
      @invocations.filter_map { |(args, _kw)| args[2] if args[1] == :trytravel }
    end

    def travel_invocation
      travel_invocations.first
    end

    def parked_at(coord, name="Home")
      spot = { lat: coord.first, lng: coord.last, name: name }
      seed_car_data(location: spot, drive: { speed_mph: 0, shift: "P" })
      user.crystals.set(:car_leg, { parked: spot })
      move_to(coord)
    end

    def move_to(coord)
      process(Location: { latitude: coord.first, longitude: coord.last })
    end

    def shift(gear)
      process(Gear: "ShiftState#{gear}")
    end

    # Gear lands within seconds and the position up to a minute behind it, so
    # the push that settles where it parked comes after the shift into Park.
    def park_at(coord)
      shift(:P)
      move_to(coord)
    end

    def drive_away!
      parked_at(home)
      shift(:D)
      move_to(down_the_road)
    end

    it "reports the car leaving once it has left the spot it was parked in" do
      drive_away!

      expect(travel_invocations.length).to eq(1)
      expect(travel_invocation).to include(action: :departed, source: :tesla)
    end

    it "places the departure where it was parked" do
      drive_away!

      expect(travel_invocation).to include(lat: home.first, lng: home.last, location: "Home", departed: "Home")
    end

    it "says nothing on the shift itself, before it has gone anywhere" do
      parked_at(home)

      shift(:D)

      expect(travel_invocation).to be_nil
    end

    it "counts reversing out of the garage as setting off" do
      parked_at(home)
      shift(:R)
      move_to(down_the_road)

      expect(travel_invocation).to include(action: :departed)
    end

    it "reports it leaving anywhere, not only home" do
      parked_at(away, "Draper")
      shift(:D)
      move_to(home)

      expect(travel_invocation).to include(action: :departed, departed: "Draper")
    end

    it "reports the car arriving when it goes back into Park" do
      drive_away!
      move_to(away)

      park_at(away)

      expect(travel_invocations.last).to include(action: :arrived, source: :tesla, lat: away.first, lng: away.last)
    end

    it "places the arrival where it settles, not the last position from the road" do
      drive_away!
      move_to(down_the_road)

      shift(:P)
      expect(travel_invocations.pluck(:action)).to eq([:departed])

      move_to(home)
      expect(travel_invocations.last).to include(action: :arrived, lat: home.first, lng: home.last)
    end

    it "arrives where it last was once no newer position is coming" do
      drive_away!
      move_to(away)
      shift(:P)

      travel_to(2.minutes.from_now) { process(VehicleSpeed: 0) }

      expect(travel_invocations.last).to include(action: :arrived, lat: away.first, lng: away.last)
    end

    describe "asking the car where it parked" do
      def polled_at(coord)
        TeslaCacheStore.record_endpoint(drive_state: {
          latitude:  coord.first,
          longitude: coord.last,
          timestamp: (Time.current.to_f * 1000).round + 1000,
        })
      end

      it "asks on the shift into Park at the end of a leg" do
        drive_away!
        shift(:P)

        expect(TeslaParkedLocationWorker).to have_received(:perform_async)
        expect(TeslaParkedLocationWorker).to have_received(:perform_in).with(95, false)
      end

      it "doesn't ask when it goes back into Park without having left" do
        parked_at(home)
        shift(:R)
        shift(:P)

        expect(TeslaParkedLocationWorker).not_to have_received(:perform_async)
      end

      it "arrives where the car says it is, not at the last push from the road" do
        drive_away!
        move_to(down_the_road)
        shift(:P)

        polled_at(away)
        described_class.settle_travel

        expect(travel_invocations.last).to include(action: :arrived, lat: away.first, lng: away.last)
      end

      it "arrives once the wait runs out for a car that went quiet after parking" do
        drive_away!
        move_to(away)
        shift(:P)

        travel_to(2.minutes.from_now) { described_class.settle_travel }

        expect(travel_invocations.last).to include(action: :arrived, lat: away.first, lng: away.last)
      end

      it "runs the poll and then the leg check" do
        allow(TeslaControl).to receive(:me).and_return(instance_double(TeslaControl, vehicle_data: {}))
        allow(TeslaTelemetry).to receive(:settle_travel)

        TeslaParkedLocationWorker.new.perform

        expect(TeslaControl.me).to have_received(:vehicle_data)
        expect(TeslaTelemetry).to have_received(:settle_travel)
      end
    end

    # Pulled forward onto the charger or out to let the other car by.
    it "says nothing when it goes back into Park without leaving the spot" do
      parked_at(home)
      shift(:R)
      move_to([home.first + 0.0002, home.last])
      shift(:P)

      expect(travel_invocation).to be_nil
    end

    it "reports the leg when the push that parks it is the first to show it gone" do
      parked_at(home)
      shift(:D)

      process(Gear: "ShiftStateP", Location: { latitude: away.first, longitude: away.last })

      expect(travel_invocations.pluck(:action)).to eq(%i[departed arrived])
    end

    it "says nothing about a red light" do
      drive_away!
      move_to(away)

      process(VehicleSpeed: 0)

      expect(travel_invocations.length).to eq(1)
    end

    it "says nothing on the first push after a deploy, and starts from there" do
      park_at(home)
      shift(:D)
      move_to(down_the_road)

      expect(travel_invocations.pluck(:action)).to eq([:departed])
    end

    it "arrives wherever it next parks when first heard already on the road" do
      shift(:D)
      move_to(away)

      park_at(away)

      expect(travel_invocations.pluck(:action)).to eq([:arrived])
    end

    # Tesla drops a push now and then. The next leg must not be lost with it.
    describe "a shift that never arrived" do
      it "still leaves once it is driving away from where it was parked" do
        parked_at(home)
        shift(:P)

        process(VehicleSpeed: 35, Location: { latitude: down_the_road.first, longitude: down_the_road.last })

        expect(travel_invocation).to include(action: :departed, departed: "Home")
      end

      # The car going to sleep pushes `<invalid>`, which reads as Park.
      it "still arrives on the next push that shows it parked" do
        drive_away!
        move_to(away)

        process(Gear: "<invalid>", VehicleSpeed: 0)
        move_to(away)

        expect(travel_invocations.pluck(:action)).to eq(%i[departed arrived])
      end
    end

    # The key coming out sends the gear as `<invalid>`, read as Park, and the
    # car drove off without sending a gear again until it was home.
    it "takes no red light for an arrival when the shift out of Park never came", :aggregate_failures do
      drive_away!
      park_at(away)
      travel_to(1.minute.from_now) { process(Gear: "<invalid>", VehicleSpeed: "<invalid>") }

      travel_to(4.minutes.from_now) {
        process(VehicleSpeed: 30)
        move_to(down_the_road)
      }
      travel_to(5.minutes.from_now) { process(VehicleSpeed: 0) }
      travel_to(6.minutes.from_now) { process(VehicleSpeed: 40) }
      travel_to(7.minutes.from_now) {
        process(VehicleSpeed: 0)
        move_to(home)
      }
      expect(travel_invocations.pluck(:action)).to eq(%i[departed arrived departed])

      travel_to(8.minutes.from_now) { park_at(home) }
      expect(travel_invocations.pluck(:action)).to eq(%i[departed arrived departed arrived])
      expect(travel_invocations.last).to include(lat: home.first, lng: home.last)
    end

    # GPS wanders in a parking structure while the car sits there.
    it "says nothing when the position jumps while it sits in Park" do
      parked_at(home)
      shift(:P)

      move_to(away)

      expect(travel_invocation).to be_nil
    end

    describe "whether the phone went with it" do
      # The car's departure row as TravelResolver leaves it, with the phone's
      # own report of leaving merged in when they went together.
      def departure_row!(phone:, at: Time.current)
        data = { tesla: { lat: home.first, lng: home.last } }
        data[:phone] = { lat: home.first, lng: home.last } if phone
        user.action_events.create!(name: :departed, notes: "Home", data: data, timestamp: at)
      end

      def drive_to_away!
        move_to(away)
        park_at(away)
      end

      it "reports only the car leaving, whoever is in it" do
        drive_away!

        expect(travel_invocations.pluck(:source)).to eq([:tesla])
      end

      it "reports them arriving too when their phone left with it", :aggregate_failures do
        drive_away!
        departure_row!(phone: true)

        drive_to_away!

        expect(travel_invocations.last(2).pluck(:action, :source)).to eq([%i[arrived tesla], %i[arrived phone]])
        expect(travel_invocations.last).to include(via: :car)
      end

      it "reports only the car arriving when the phone stayed behind" do
        drive_away!
        departure_row!(phone: false)

        drive_to_away!

        expect(travel_invocations.last).to include(action: :arrived, source: :tesla)
        expect(travel_invocations.pluck(:source)).not_to include(:phone)
      end

      it "doesn't take an earlier trip's departure for this one" do
        departure_row!(phone: true, at: 2.hours.ago)
        drive_away!
        departure_row!(phone: false)

        drive_to_away!

        expect(travel_invocations.pluck(:source)).not_to include(:phone)
      end

      # The row can open with the phone's report, before the car moved.
      it "counts the phone leaving a few minutes before the car did" do
        departure_row!(phone: true, at: 3.minutes.ago)
        drive_away!

        drive_to_away!

        expect(travel_invocations.last).to include(action: :arrived, source: :phone)
      end

      it "says whether they're in the car while it drives" do
        drive_away!
        expect(described_class.carrying?(user)).to be(false)

        departure_row!(phone: true)
        expect(described_class.carrying?(user)).to be(true)

        drive_to_away!
        expect(described_class.carrying?(user)).to be(false)
      end
    end

    # Each push runs on its own connection, so these commit, and the crystals are
    # put back as they were afterwards.
    describe "two pushes processed at once" do
      self.use_transactional_tests = false

      around do |example|
        before = Crystal.where(user: User.me).pluck(:id, :data).to_h
        example.run
      ensure
        Crystal.where(user: User.me).where.not(id: before.keys).delete_all
        before.each { |id, data| Crystal.find_by(id: id)&.update!(data: data) }
      end

      # Reading the leg is slowed so both pushes have read it before either
      # has written it back, unless the second is kept waiting.
      before {
        reading = receive(:get).and_wrap_original { |original, key|
          original.call(key).tap { sleep(0.3) if key.to_s == "car_leg" }
        }
        allow(Crystal).to reading
      }

      it "reports the arrival once" do
        allow(::TravelResolver).to receive(:left_with_car?).and_return(true)
        drive_away!
        move_to(away)
        shift(:P)
        @invocations.clear

        2.times.map {
          Thread.new { ActiveRecord::Base.connection_pool.with_connection { move_to(away) } }
        }.each(&:join)

        expect(travel_invocations.pluck(:action, :source)).to eq(
          [%i[arrived tesla], %i[arrived phone]],
        )
        expect(user.crystals.get(:car_leg)).to include(:parked)
      end
    end
  end
end

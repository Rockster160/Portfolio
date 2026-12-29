require "rails_helper"

# Core chain detection + persistence. All AddressBook hits are stubbed
# deterministically so we can pin overlap math without Google network round
# trips. Cases focus on shape: chain forms vs not, before/after, drop-outs,
# fingerprint short-circuit, midnight rollover.
RSpec.describe AgendaTravelChain::Service do
  let(:user) { create(:user) }
  let(:agenda) { create(:agenda, user: user) }

  let(:home_address) { instance_double("Address", street: "Home St", loc: [40.5, -111.9]) }

  # Drive-time matrix in seconds. Keys are [from_text, to_text]; symmetric.
  # All other from/to pairs default to 600s.
  let(:drive_matrix) {
    {
      ["Home St", "Office"]  => 600,    # 10 min
      ["Office",  "Home St"] => 600,
      ["Home St", "Gym"]     => 1200,   # 20 min
      ["Gym",     "Home St"] => 1200,
      ["Office",  "Gym"]     => 600,    # 10 min
      ["Gym",     "Office"]  => 600,
      ["Home St", "Far"]     => 7200,   # 2 hours
      ["Far",     "Home St"] => 7200,
    }
  }

  let(:address_book) { instance_double("AddressBook") }

  before do
    # Stub at any-instance level so the worker — which re-loads User by id —
    # also picks up the stub. Inline Sidekiq + after_commit callback would
    # otherwise route through the real AddressBook + Google.
    allow_any_instance_of(::User).to receive(:address_book).and_return(address_book)
    allow(address_book).to receive(:home).and_return(home_address)
    # Where the person is, for the resolver's distance sanity check. Every
    # geocode in here answers somewhere in the valley, so the bound never bites.
    allow(address_book).to receive(:current_loc).and_return([40.0, -111.0])
    # Every destination in these chain-detection cases is a local, plausible
    # drive; the sanity bound itself is exercised in address_book_spec/resolver_spec.
    allow(address_book).to receive(:plausible_drive?).and_return(true)
    # Default to no contact match — individual specs can override when testing
    # the contact-first branch added in resolver.rb.
    allow(address_book).to receive_messages(match_contact: nil, address_in_phrase: nil)
    allow(address_book).to receive(:valid_loc?) { |loc| ::AddressBook.new(user).valid_loc?(loc) }
    allow(address_book).to receive(:geocode) { |addr| [40.0 + addr.to_s.length * 0.001, -111.0] }
    allow(address_book).to receive(:traveltime_seconds) { |to, from, _opts = {}|
      drive_matrix[[from.to_s, to.to_s]] || 600
    }
    allow(::AddressBook).to receive(:non_travelable?).and_return(false)
  end

  def make_event(name:, start_at:, end_at:, location:, **rest)
    agenda.agenda_items.create!(
      name:     name,
      kind:     :event,
      start_at: start_at,
      end_at:   end_at,
      location: location,
      **rest,
    )
  end

  describe "#run" do
    it "does nothing when there are no candidate events" do
      AgendaTravelChain::Service.new(user, Date.new(2026, 6, 18)).run
      # No raise; no events touched.
      expect(agenda.agenda_items.count).to eq(0)
    end

    it "writes solo metadata for a single isolated event" do
      evt = make_event(
        name:     "Solo meeting",
        start_at: Time.zone.parse("2026-06-18 14:00"),
        end_at:   Time.zone.parse("2026-06-18 15:00"),
        location: "Office",
      )
      described_class.new(user, Date.new(2026, 6, 18)).run

      meta = evt.reload.metadata["travel"]
      expect(meta).to be_present
      expect(meta["chain_predecessor_id"]).to be_nil
      expect(meta["chain_successor_id"]).to be_nil
      expect(meta["chain_head_id"]).to eq(evt.id)
      expect(meta["travel_from"]).to eq("Home St")
      expect(meta["travel_from_kind"]).to eq("home")
      expect(meta["travel_seconds"]).to eq(600)
      expect(meta["travel_minutes"]).to eq(10)
    end

    it "uses metadata.travel.location_address for Distance Matrix when the raw text was resolved via Places (e.g. 'Texas Roadhouse')" do
      resolved = "11593 4000 W, South Jordan, UT 84009, USA"
      # Stubs must be in place BEFORE make_event because the inline-Sidekiq
      # auto-sync fires off the create's after_commit and writes the
      # fingerprint; a later override would be short-circuited by it.
      allow(address_book).to receive(:geocode) { |addr|
        next nil if addr == "Texas Roadhouse"
        [40.0 + addr.to_s.length * 0.001, -111.0]
      }
      allow(address_book).to receive(:nearest_from_name) { |_name, **opts|
        case opts[:extract]
        when :address then resolved
        when :loc then [40.54, -111.98]
        end
      }
      # Distance Matrix only succeeds for the resolved address — proves the
      # service is passing the resolved value, not the raw "Texas Roadhouse".
      allow(address_book).to receive(:traveltime_seconds) { |to, from, _opts = {}|
        if from == "Home St" && to == resolved
          1500
        elsif from == "Home St" && to == "Texas Roadhouse"
          nil # what would happen pre-fix
        else
          drive_matrix[[from.to_s, to.to_s]] || 600
        end
      }

      evt = make_event(
        name:     "Dinner",
        start_at: Time.zone.parse("2026-06-18 20:00"),
        end_at:   Time.zone.parse("2026-06-18 22:00"),
        location: "Texas Roadhouse",
      )
      described_class.new(user, Date.new(2026, 6, 18)).run

      meta = evt.reload.metadata["travel"]
      expect(meta["location_address"]).to eq(resolved)
      expect(meta["travel_seconds"]).to eq(1500)
      expect(meta["travel_minutes"]).to eq(25)
    end

    # The drive home measured from the typed name went to whichever "Dayne's"
    # Google liked, nineteen hours away, while the drive there was right.
    it "drives home from the same resolved address it drove to" do
      resolved = "6559 N Fiona St, Eagle Mountain, UT 84005"
      allow(address_book).to receive(:geocode) { |addr|
        next nil if addr == "Dayne's"

        [40.0 + (addr.to_s.length * 0.001), -111.0]
      }
      allow(address_book).to receive(:nearest_from_name) { |_name, **opts|
        case opts[:extract]
        when :address then resolved
        when :loc then [40.34, -112.01]
        end
      }
      allow(address_book).to receive(:traveltime_seconds) { |to, from, _opts={}|
        case [from, to]
        when ["Home St", resolved], [resolved, "Home St"] then 1500
        when ["Dayne's", "Home St"] then 67_742
        else drive_matrix[[from.to_s, to.to_s]] || 600
        end
      }

      evt = make_event(
        name:     "Fire & Games",
        start_at: Time.zone.parse("2026-06-18 18:00"),
        end_at:   Time.zone.parse("2026-06-18 23:00"),
        location: "Dayne's",
      )
      described_class.new(user, Date.new(2026, 6, 18)).run

      meta = evt.reload.metadata["travel"]
      expect(meta["travel_seconds"]).to eq(1500)
      expect(meta["post_travel_seconds"]).to eq(1500)
      expect(meta["post_arrive_at"]).to eq(evt.end_at.to_i + 1500)
    end

    it "chains two events when going home in between wouldn't fit" do
      a = make_event(
        name:     "Meeting A",
        start_at: Time.zone.parse("2026-06-18 14:00"),
        end_at:   Time.zone.parse("2026-06-18 15:00"),
        location: "Office",
      )
      b = make_event(
        name:     "Workout",
        start_at: Time.zone.parse("2026-06-18 15:15"),
        end_at:   Time.zone.parse("2026-06-18 16:15"),
        location: "Gym",
      )
      described_class.new(user, Date.new(2026, 6, 18)).run

      a_meta = a.reload.metadata["travel"]
      b_meta = b.reload.metadata["travel"]
      expect(a_meta["chain_successor_id"]).to eq(b.id)
      expect(b_meta["chain_predecessor_id"]).to eq(a.id)
      expect(b_meta["chain_head_id"]).to eq(a.id)
      expect(a_meta["chain_head_id"]).to eq(a.id)
      expect(b_meta["travel_from"]).to eq("Office")
      expect(b_meta["travel_from_kind"]).to eq("event")
      expect(b_meta["travel_seconds"]).to eq(600)  # Office→Gym
      expect(b_meta["chain_prev_end_at"]).to eq(a.end_at.to_i)
    end

    it "does NOT chain when the gap is large enough to go home" do
      a = make_event(
        name:     "Morning meeting",
        start_at: Time.zone.parse("2026-06-18 09:00"),
        end_at:   Time.zone.parse("2026-06-18 10:00"),
        location: "Office",
      )
      b = make_event(
        name:     "Evening workout",
        start_at: Time.zone.parse("2026-06-18 18:00"),
        end_at:   Time.zone.parse("2026-06-18 19:00"),
        location: "Gym",
      )
      described_class.new(user, Date.new(2026, 6, 18)).run

      a_meta = a.reload.metadata["travel"]
      b_meta = b.reload.metadata["travel"]
      expect(a_meta["chain_successor_id"]).to be_nil
      expect(b_meta["chain_predecessor_id"]).to be_nil
      expect(b_meta["travel_from_kind"]).to eq("home")
    end

    it "excludes nonav events from the chain entirely" do
      a = make_event(
        name:     "Office",
        start_at: Time.zone.parse("2026-06-18 14:00"),
        end_at:   Time.zone.parse("2026-06-18 15:00"),
        location: "Office",
      )
      _virtual = make_event(
        name:     "Virtual meeting",
        start_at: Time.zone.parse("2026-06-18 15:05"),
        end_at:   Time.zone.parse("2026-06-18 15:15"),
        location: "Some place",
        notes:    "nonav",
      )
      c = make_event(
        name:     "Gym",
        start_at: Time.zone.parse("2026-06-18 15:20"),
        end_at:   Time.zone.parse("2026-06-18 16:20"),
        location: "Gym",
      )
      described_class.new(user, Date.new(2026, 6, 18)).run

      # nonav event should have no travel metadata
      virtual = agenda.agenda_items.find_by(name: "Virtual meeting")
      expect(virtual.metadata["travel"]).to be_nil

      # A and C evaluate as if the virtual event isn't there.
      a_meta = a.reload.metadata["travel"]
      c_meta = c.reload.metadata["travel"]
      expect(a_meta["chain_successor_id"]).to eq(c.id)
      expect(c_meta["chain_predecessor_id"]).to eq(a.id)
    end

    # `bike` keeps the event and its travel band — the leave-by reminders are
    # the whole point — but never links it to a neighbour. The car stays at
    # Home, so every leg around a ride resolves to Home rather than rolling
    # forward from a location the car never reached.
    it "keeps a bike event's own travel band but never chains it to a neighbour" do
      ride = make_event(
        name:     "Ride to the gym",
        start_at: Time.zone.parse("2026-06-18 14:00"),
        end_at:   Time.zone.parse("2026-06-18 15:00"),
        location: "Gym",
        notes:    "bike",
      )
      after = make_event(
        name:     "Meeting",
        start_at: Time.zone.parse("2026-06-18 15:15"),
        end_at:   Time.zone.parse("2026-06-18 16:15"),
        location: "Office",
      )
      described_class.new(user, Date.new(2026, 6, 18)).run

      ride_meta = ride.reload.metadata["travel"]
      after_meta = after.reload.metadata["travel"]
      # Same gap that chains in the "wouldn't fit" case above.
      expect(ride_meta["chain_successor_id"]).to be_nil
      expect(after_meta["chain_predecessor_id"]).to be_nil
      # Still travels from Home, and still gets a leave-by.
      expect(ride_meta["travel_from_kind"]).to eq("home")
      expect(ride_meta["travel_seconds"]).to eq(1200)  # Home St→Gym
      expect(ride_meta["leave_at"]).to eq(ride.start_at.to_i - 1200)
      # And back to Home afterwards rather than handing off to the next event.
      expect(ride_meta["post_travel_to"]).to eq("Home St")
      expect(ride_meta["post_travel_to_kind"]).to eq("home")
      # The neighbour leaves from Home too — the car never went to the Gym.
      expect(after_meta["travel_from_kind"]).to eq("home")
      expect(after_meta["travel_seconds"]).to eq(600)  # Home St→Office
    end

    it "breaks the chain when a bike event sits between two drives" do
      a = make_event(
        name:     "Office",
        start_at: Time.zone.parse("2026-06-18 14:00"),
        end_at:   Time.zone.parse("2026-06-18 15:00"),
        location: "Office",
      )
      make_event(
        name:     "Quick ride",
        start_at: Time.zone.parse("2026-06-18 15:05"),
        end_at:   Time.zone.parse("2026-06-18 15:15"),
        location: "Gym",
        notes:    "bike",
      )
      c = make_event(
        name:     "Gym session",
        start_at: Time.zone.parse("2026-06-18 15:20"),
        end_at:   Time.zone.parse("2026-06-18 16:20"),
        location: "Gym",
      )
      described_class.new(user, Date.new(2026, 6, 18)).run

      # Unlike `nonav` — which drops out and lets A chain straight to C — a
      # bike event stays in the ordering and isolates both sides.
      expect(a.reload.metadata.dig("travel", "chain_successor_id")).to be_nil
      expect(c.reload.metadata.dig("travel", "chain_predecessor_id")).to be_nil
    end

    describe "how they get there" do
      before do
        allow(address_book).to receive(:traveltime_seconds) { |to, from, opts={}|
          next 2400 if opts[:mode] == :walking

          drive_matrix[[from.to_s, to.to_s]] || 600
        }
      end

      it "measures a walk on foot, both ways, and never chains it to a drive" do
        office = make_event(
          name:     "Office",
          start_at: Time.zone.parse("2026-06-18 14:00"),
          end_at:   Time.zone.parse("2026-06-18 15:00"),
          location: "Office",
        )
        walk = make_event(
          name:      "Coffee",
          start_at:  Time.zone.parse("2026-06-18 15:15"),
          end_at:    Time.zone.parse("2026-06-18 16:15"),
          location:  "Gym",
          travel_by: "walk",
        )
        described_class.new(user, Date.new(2026, 6, 18)).run

        meta = walk.reload.metadata["travel"]
        expect(meta["travel_by"]).to eq("walk")
        expect(meta["travel_from_kind"]).to eq("home")
        expect(meta["travel_seconds"]).to eq(2400)
        expect(meta["post_travel_seconds"]).to eq(2400)
        expect(meta["chain_predecessor_id"]).to be_nil
        expect(office.reload.metadata.dig("travel", "chain_successor_id")).to be_nil
        expect(office.metadata.dig("travel", "travel_by")).to eq("car")
      end

      it "treats a bike picked on the event the same as the bike note line" do
        a = make_event(
          name:     "Office",
          start_at: Time.zone.parse("2026-06-18 14:00"),
          end_at:   Time.zone.parse("2026-06-18 15:00"),
          location: "Office",
        )
        ride = make_event(
          name:      "Ride",
          start_at:  Time.zone.parse("2026-06-18 15:15"),
          end_at:    Time.zone.parse("2026-06-18 16:15"),
          location:  "Gym",
          travel_by: "bike",
        )
        described_class.new(user, Date.new(2026, 6, 18)).run

        meta = ride.reload.metadata["travel"]
        expect(meta["travel_by"]).to eq("bike")
        expect(meta["travel_seconds"]).to eq(1200)
        expect(meta["chain_predecessor_id"]).to be_nil
        expect(a.reload.metadata.dig("travel", "chain_successor_id")).to be_nil
      end

      it "drops an event set to none out of the day, the way nonav does" do
        evt = make_event(
          name:     "Office",
          start_at: Time.zone.parse("2026-06-18 14:00"),
          end_at:   Time.zone.parse("2026-06-18 15:00"),
          location: "Office",
        )
        described_class.new(user, Date.new(2026, 6, 18)).run
        expect(evt.reload.metadata["travel"]).to be_present

        evt.update_columns(travel_by: "none")
        described_class.new(user, Date.new(2026, 6, 18)).run

        expect(evt.reload.metadata["travel"]).to be_nil
      end

      it "keeps a walked occurrence's figures off a series that is driven" do
        schedule = create(
          :agenda_schedule,
          agenda:           agenda,
          name:             "TMS",
          start_time:       "14:00",
          duration_minutes: 60,
          recurrence:       { freq: "weekdays" },
          starts_on:        Date.parse("2026-06-01"),
        )
        schedule.update_columns(metadata: { "travel" => { "travel_minutes" => 25 } })
        schedule.agenda_items.delete_all

        agenda.agenda_items.create!(
          agenda_schedule: schedule,
          name:            "TMS",
          kind:            :event,
          location:        "Office",
          travel_by:       "walk",
          start_at:        Time.zone.parse("2026-06-22 14:00"),
          end_at:          Time.zone.parse("2026-06-22 15:00"),
        )
        described_class.new(user, Date.new(2026, 6, 22)).run

        expect(schedule.reload.metadata.dig("travel", "travel_minutes")).to eq(25)
      end
    end

    describe "whose day an event is on" do
      let(:partner) { create(:user) }
      let(:partner_agenda) {
        create(:agenda, user: partner).tap { |cal|
          cal.agenda_shares.create!(user: user, permission: :editor)
        }
      }
      let(:joint_agenda) {
        create(:agenda, user: user).tap { |cal|
          cal.agenda_shares.create!(user: partner, permission: :owner)
        }
      }

      def make_on(cal, name:, start_at:, end_at:, location:)
        cal.agenda_items.create!(
          name:     name,
          kind:     :event,
          start_at: Time.zone.parse(start_at),
          end_at:   Time.zone.parse(end_at),
          location: location,
        )
      end

      it "never chains an event behind a partner's own overlapping one" do
        outing = make_on(
          partner_agenda,
          name:     "Outing",
          start_at: "2026-06-18 12:00",
          end_at:   "2026-06-18 14:30",
          location: "Office",
        )
        talk = make_on(
          agenda,
          name:     "Talk",
          start_at: "2026-06-18 13:00",
          end_at:   "2026-06-18 15:30",
          location: "Gym",
        )
        described_class.new(user, Date.new(2026, 6, 18)).run

        expect(outing.reload.metadata.dig("travel", "chain_successor_id")).to be_nil
        expect(talk.reload.metadata.dig("travel", "chain_predecessor_id")).to be_nil
        expect(talk.metadata.dig("travel", "travel_from_kind")).to eq("home")
      end

      it "chains a joint-calendar event into a personal one" do
        lunch = make_on(
          joint_agenda,
          name:     "Lunch",
          start_at: "2026-06-18 14:00",
          end_at:   "2026-06-18 15:00",
          location: "Office",
        )
        workout = make_on(
          agenda,
          name:     "Workout",
          start_at: "2026-06-18 15:15",
          end_at:   "2026-06-18 16:15",
          location: "Gym",
        )
        described_class.new(user, Date.new(2026, 6, 18)).run

        expect(workout.reload.metadata.dig("travel", "chain_predecessor_id")).to eq(lunch.id)
        expect(workout.metadata.dig("travel", "travel_from")).to eq("Office")
      end

      it "never rolls an event forward from a joint one still going on when it starts", :aggregate_failures do
        coffee = make_on(
          joint_agenda,
          name:     "Coffee",
          start_at: "2026-06-18 14:30",
          end_at:   "2026-06-18 16:00",
          location: "Far",
        )
        nails = make_event(
          name:     "Nails",
          start_at: Time.zone.parse("2026-06-18 15:30"),
          end_at:   Time.zone.parse("2026-06-18 16:30"),
          location: "Gym",
        )
        described_class.new(user, Date.new(2026, 6, 18)).run

        expect(coffee.reload.metadata.dig("travel", "chain_successor_id")).to be_nil
        expect(nails.reload.metadata.dig("travel", "chain_predecessor_id")).to be_nil
        expect(nails.metadata.dig("travel", "travel_from_kind")).to eq("home")
      end

      it "chains past a partner's event sitting between two of their own" do
        meeting = make_event(
          name:     "Meeting",
          start_at: Time.zone.parse("2026-06-18 14:00"),
          end_at:   Time.zone.parse("2026-06-18 15:00"),
          location: "Office",
        )
        yoga = make_on(
          partner_agenda,
          name:     "Yoga",
          start_at: "2026-06-18 15:05",
          end_at:   "2026-06-18 16:00",
          location: "Far",
        )
        workout = make_event(
          name:     "Workout",
          start_at: Time.zone.parse("2026-06-18 15:15"),
          end_at:   Time.zone.parse("2026-06-18 16:15"),
          location: "Gym",
        )
        described_class.new(user, Date.new(2026, 6, 18)).run

        expect(workout.reload.metadata.dig("travel", "chain_predecessor_id")).to eq(meeting.id)
        expect(workout.metadata.dig("travel", "chain_prev_end_at")).to eq(meeting.end_at.to_i)
        expect(yoga.reload.metadata.dig("travel", "chain_predecessor_id")).to be_nil
      end
    end

    it "echoes bike into the stored overrides so the travel spells can read it" do
      ride = make_event(
        name:     "Ride",
        start_at: Time.zone.parse("2026-06-18 14:00"),
        end_at:   Time.zone.parse("2026-06-18 15:00"),
        location: "Gym",
        notes:    "bike",
      )
      described_class.new(user, Date.new(2026, 6, 18)).run

      expect(ride.reload.metadata.dig("travel", "overrides", "bike")).to be(true)
    end

    it "skips all_day events from chain candidacy" do
      make_event(
        name:     "Holiday",
        start_at: Time.zone.parse("2026-06-18 00:00"),
        end_at:   Time.zone.parse("2026-06-19 00:00"),
        location: "Office",
        all_day:  true,
      )
      described_class.new(user, Date.new(2026, 6, 18)).run
      holiday = agenda.agenda_items.first
      expect(holiday.metadata["travel"]).to be_nil
    end

    it "skips events whose location is non-travelable (Google Meet, Zoom, etc.)" do
      allow(::AddressBook).to receive(:non_travelable?).and_call_original

      virtual = make_event(
        name:     "Standup",
        start_at: Time.zone.parse("2026-06-18 14:00"),
        end_at:   Time.zone.parse("2026-06-18 15:00"),
        location: "https://meet.google.com/abc-defg-hij",
      )
      described_class.new(user, Date.new(2026, 6, 18)).run
      expect(virtual.reload.metadata["travel"]).to be_nil
    end

    it "skips events on agendas listed in EXCLUDED_AGENDA_FRAGMENTS" do
      ocs_agenda = create(:agenda, user: user, name: "rocco@oneclaimsolution.com")
      ocs_evt = ocs_agenda.agenda_items.create!(
        kind:     :event,
        name:     "Work meeting",
        start_at: Time.zone.parse("2026-06-18 14:00"),
        end_at:   Time.zone.parse("2026-06-18 15:00"),
        location: "Office",
      )
      described_class.new(user, Date.new(2026, 6, 18)).run
      expect(ocs_evt.reload.metadata["travel"]).to be_nil
    end

    it "skips events with blank locations" do
      no_loc = make_event(
        name:     "Phone call",
        start_at: Time.zone.parse("2026-06-18 14:00"),
        end_at:   Time.zone.parse("2026-06-18 15:00"),
        location: "",
      )
      described_class.new(user, Date.new(2026, 6, 18)).run
      expect(no_loc.reload.metadata["travel"]).to be_nil
    end

    it "clears stale chain metadata when an event drops out (location cleared)" do
      a = make_event(
        name:     "A",
        start_at: Time.zone.parse("2026-06-18 14:00"),
        end_at:   Time.zone.parse("2026-06-18 15:00"),
        location: "Office",
      )
      described_class.new(user, Date.new(2026, 6, 18)).run
      expect(a.reload.metadata["travel"]).to be_present

      # Clear the location via update_columns to skip the after_commit
      # (we're testing Service in isolation, not the callback flow).
      a.update_columns(location: nil)
      described_class.new(user, Date.new(2026, 6, 18)).run
      expect(a.reload.metadata["travel"]).to be_nil
    end

    it "preserves nested travel metadata on non-event items (kind=task)" do
      task_item = agenda.agenda_items.create!(
        kind:     :task,
        name:     "Pick up wine",
        start_at: Time.zone.parse("2026-06-18 14:00"),
        end_at:   Time.zone.parse("2026-06-18 14:30"),
        location: "Liquor Store",
        metadata: {
          "travel" => { "travel_minutes" => 10, "travel_location" => "Liquor Store" },
          "travel_minutes" => 10, "travel_location" => "Liquor Store",
        },
      )
      described_class.new(user, Date.new(2026, 6, 18)).run

      reloaded = task_item.reload
      expect(reloaded.metadata["travel"]).to include(
        "travel_minutes" => 10, "travel_location" => "Liquor Store",
      )
      expect(reloaded.metadata["travel_minutes"]).to eq(10)
      expect(reloaded.metadata["travel_location"]).to eq("Liquor Store")
    end

    it "is a no-op on a second run when inputs are unchanged (fingerprint short-circuit)" do
      make_event(
        name:     "Solo",
        start_at: Time.zone.parse("2026-06-18 14:00"),
        end_at:   Time.zone.parse("2026-06-18 15:00"),
        location: "Office",
      )
      described_class.new(user, Date.new(2026, 6, 18)).run

      # On the second run with identical inputs, AddressBook#geocode is not
      # called again — the location_fingerprint short-circuits.
      reset_count = 0
      allow(address_book).to receive(:geocode) { |_addr|
        reset_count += 1
        [40.5, -111.0]
      }
      described_class.new(user, Date.new(2026, 6, 18)).run
      expect(reset_count).to eq(0)
    end

    # The other half of the short-circuit, and the one prod got wrong: a start
    # that MOVED is not unchanged input. `leave_at` is read verbatim by
    # Familiar::Context#leave_by, so a stale one is
    # quoted to the person as fact — agenda_items 1069 ended up with a leave_at
    # 34 seconds AFTER its own start.
    it "rewrites leave_at when the start moves" do
      evt = make_event(
        name:     "Orchard",
        start_at: Time.zone.parse("2026-06-18 17:00"),
        end_at:   Time.zone.parse("2026-06-18 18:00"),
        location: "Office",
      )
      described_class.new(user, Date.new(2026, 6, 18)).run
      expect(evt.reload.metadata["travel"]["leave_at"]).to eq(evt.start_at.to_i - 600)

      evt.update!(start_at: Time.zone.parse("2026-06-18 16:28"), end_at: Time.zone.parse("2026-06-18 17:28"))
      described_class.new(user, Date.new(2026, 6, 18)).run

      evt.reload
      expect(evt.metadata["travel"]["leave_at"]).to eq(evt.start_at.to_i - 600)
      expect(evt.metadata["travel"]["leave_at"]).to be < evt.start_at.to_i
    end

    it "uses before: list's first entry as the incoming location for chain math" do
      a = make_event(
        name:     "Stop on the way",
        start_at: Time.zone.parse("2026-06-18 14:00"),
        end_at:   Time.zone.parse("2026-06-18 15:00"),
        location: "Office",
        notes:    "before:Gym",  # so we drive Home→Gym→Office
      )
      described_class.new(user, Date.new(2026, 6, 18)).run

      meta = a.reload.metadata["travel"]
      expect(meta["overrides"]["before"]).to eq([{ "location" => "Gym", "dwell_seconds" => 0 }])
      # Multi-segment: Home → Gym (1200) + Gym → Office (600) = 1800.
      expect(meta["travel_seconds"]).to eq(1800)
      expect(meta["before_legs"]).to eq([
        { "from" => "Home St", "to" => "Gym",    "drive_seconds" => 1200, "dwell_seconds" => 0 },
        { "from" => "Gym",     "to" => "Office", "drive_seconds" => 600,  "dwell_seconds" => 0 },
      ])
    end

    it "walks all before: waypoints and sums drive + dwell into travel_seconds" do
      evt = make_event(
        name: "Multi-stop", start_at: Time.zone.parse("2026-06-18 14:00"),
        end_at: Time.zone.parse("2026-06-18 15:00"), location: "Office",
        notes: "before:Gym 10m, Home St 5m",
      )
      described_class.new(user, Date.new(2026, 6, 18)).run

      meta = evt.reload.metadata["travel"]
      # Home → Gym 1200 + 600 dwell + Gym → Home 1200 + 300 dwell + Home → Office 600 = 3900s
      expect(meta["travel_seconds"]).to eq(3900)
      expect(meta["before_legs"]).to eq([
        { "from" => "Home St", "to" => "Gym",     "drive_seconds" => 1200, "dwell_seconds" => 600 },
        { "from" => "Gym",     "to" => "Home St", "drive_seconds" => 1200, "dwell_seconds" => 300 },
        { "from" => "Home St", "to" => "Office",  "drive_seconds" => 600,  "dwell_seconds" => 0 },
      ])
      # leave_at = start - arrive_early - travel_seconds = 14:00 - 0 - 3900s
      expect(meta["leave_at"]).to eq(Time.zone.parse("2026-06-18 14:00").to_i - 3900)
    end

    it "writes no before_legs when there are no waypoints (back-compat)" do
      evt = make_event(
        name: "Solo", start_at: Time.zone.parse("2026-06-18 14:00"),
        end_at: Time.zone.parse("2026-06-18 15:00"), location: "Office",
      )
      described_class.new(user, Date.new(2026, 6, 18)).run

      meta = evt.reload.metadata["travel"]
      expect(meta["travel_seconds"]).to eq(600)
      expect(meta).not_to have_key("before_legs")
    end

    it "walks after: waypoints into post_travel when `to:` is also set" do
      evt = make_event(
        name: "After stops", start_at: Time.zone.parse("2026-06-18 14:00"),
        end_at: Time.zone.parse("2026-06-18 15:00"), location: "Office",
        notes: "after:Gym 10m\nto:Home St",
      )
      described_class.new(user, Date.new(2026, 6, 18)).run

      meta = evt.reload.metadata["travel"]
      # Office → Gym 600 + 600 dwell + Gym → Home 1200 = 2400
      expect(meta["post_travel_seconds"]).to eq(2400)
      expect(meta["after_legs"]).to eq([
        { "from" => "Office", "to" => "Gym",     "drive_seconds" => 600,  "dwell_seconds" => 600 },
        { "from" => "Gym",    "to" => "Home St", "drive_seconds" => 1200, "dwell_seconds" => 0 },
      ])
    end

    describe "backfill mode" do
      def seed_cached_travel(item, seconds)
        item.update_columns(metadata: item.metadata.merge("travel" => { "travel_seconds" => seconds }))
      end

      it "uses cached travel_seconds for the home-leg overlap check (no Google for symmetric assumption)" do
        a = make_event(name: "A", start_at: Time.zone.parse("2026-06-18 14:00"), end_at: Time.zone.parse("2026-06-18 15:00"), location: "Office")
        b = make_event(name: "B", start_at: Time.zone.parse("2026-06-18 15:15"), end_at: Time.zone.parse("2026-06-18 16:15"), location: "Gym")
        seed_cached_travel(a, 600)
        seed_cached_travel(b, 600)

        # In backfill mode the home-leg is read from cache. Only the
        # chain-confirmed A→B drive should hit AddressBook.
        expect(address_book).not_to receive(:traveltime_seconds).with("Home St", anything, anything)
        expect(address_book).not_to receive(:traveltime_seconds).with(anything, "Home St", anything)
        expect(address_book).to receive(:traveltime_seconds).with("Gym", "Office", anything).and_return(600).at_least(:once)

        described_class.new(user, Date.new(2026, 6, 18), mode: :backfill).run

        expect(a.reload.metadata.dig("travel", "chain_successor_id")).to eq(b.id)
        expect(b.reload.metadata.dig("travel", "chain_predecessor_id")).to eq(a.id)
      end

      it "does NOT chain when cached travel_seconds don't satisfy the overlap rule" do
        a = make_event(name: "A", start_at: Time.zone.parse("2026-06-18 09:00"), end_at: Time.zone.parse("2026-06-18 10:00"), location: "Office")
        b = make_event(name: "B", start_at: Time.zone.parse("2026-06-18 18:00"), end_at: Time.zone.parse("2026-06-18 19:00"), location: "Gym")
        seed_cached_travel(a, 600)
        seed_cached_travel(b, 600)

        # Gap is huge — no chain. Nothing should hit the Distance Matrix.
        expect(address_book).not_to receive(:traveltime_seconds)
        described_class.new(user, Date.new(2026, 6, 18), mode: :backfill).run

        expect(a.reload.metadata.dig("travel", "chain_successor_id")).to be_nil
        expect(b.reload.metadata.dig("travel", "chain_predecessor_id")).to be_nil
      end
    end

    describe "from:/to: overrides" do
      it "uses from: as the drive origin and labels travel_from accordingly" do
        evt = make_event(
          name:     "Pickup detour",
          start_at: Time.zone.parse("2026-06-18 14:00"),
          end_at:   Time.zone.parse("2026-06-18 15:00"),
          location: "Office",
          notes:    "from:Gym",
        )
        described_class.new(user, Date.new(2026, 6, 18)).run

        meta = evt.reload.metadata["travel"]
        expect(meta["travel_from"]).to eq("Gym")
        expect(meta["travel_from_kind"]).to eq("override")
        expect(meta["travel_seconds"]).to eq(600)  # Gym→Office, not Home St→Office
        expect(meta["overrides"]["from"]).to eq("Gym")
      end

      it "treats to: as a POST-event leg from event location → to: destination" do
        evt = make_event(
          name:     "Leave",
          start_at: Time.zone.parse("2026-06-18 14:00"),
          end_at:   Time.zone.parse("2026-06-18 15:00"),
          location: "Office",
          notes:    "to:Gym",
        )
        described_class.new(user, Date.new(2026, 6, 18)).run

        meta = evt.reload.metadata["travel"]
        # Incoming = Home St → Office (default 600s); `to:` no longer
        # overrides the incoming destination.
        expect(meta["travel_seconds"]).to eq(600)
        # Post-event = Office → Gym (600s), arriving at end_at + 600s.
        expect(meta["post_travel_to"]).to eq("Gym")
        expect(meta["post_travel_seconds"]).to eq(600)
        expect(meta["post_travel_minutes"]).to eq(10)
        expect(meta["post_arrive_at"]).to eq(evt.end_at.to_i + 600)
        expect(meta["overrides"]["to"]).to eq("Gym")
      end

      it "combines from: (incoming origin) and to: (outgoing endpoint) independently" do
        evt = make_event(
          name:     "Explicit nav",
          start_at: Time.zone.parse("2026-06-18 14:00"),
          end_at:   Time.zone.parse("2026-06-18 15:00"),
          location: "Office",
          notes:    "from:Gym\nto:Gym",
        )
        described_class.new(user, Date.new(2026, 6, 18)).run

        meta = evt.reload.metadata["travel"]
        # Incoming = Gym → Office (600s) — from: overrides origin only.
        expect(meta["travel_seconds"]).to eq(600)
        expect(meta["travel_from"]).to eq("Gym")
        expect(meta["travel_from_kind"]).to eq("override")
        # Post-event = Office → Gym (600s).
        expect(meta["post_travel_seconds"]).to eq(600)
        expect(meta["post_travel_to"]).to eq("Gym")
      end

      it "short-circuits incoming drive to 0 when from: matches the event's location" do
        evt = make_event(
          name:     "Return Home",
          start_at: Time.zone.parse("2026-06-18 20:00"),
          end_at:   Time.zone.parse("2026-06-18 21:00"),
          location: "Greens Lake Campground",
          notes:    "from:Greens Lake Campground\nto:Home St",
        )
        # Fail the spec if resolver gets called for the no-op leg.
        expect(address_book).not_to receive(:traveltime_seconds).with("Greens Lake Campground", "Greens Lake Campground", anything)
        described_class.new(user, Date.new(2026, 6, 18)).run

        meta = evt.reload.metadata["travel"]
        expect(meta["travel_seconds"]).to eq(0)
        expect(meta["travel_minutes"]).to eq(0)
        expect(meta["travel_from"]).to eq("Greens Lake Campground")
        expect(meta["travel_from_kind"]).to eq("override")
      end

      it "short-circuits post-travel to 0 when to: matches the event's location" do
        evt = make_event(
          name:     "Stay put",
          start_at: Time.zone.parse("2026-06-18 14:00"),
          end_at:   Time.zone.parse("2026-06-18 15:00"),
          location: "Greens Lake Campground",
          notes:    "to:greens lake campground",  # case-insensitive match
        )
        expect(address_book).not_to receive(:traveltime_seconds).with("greens lake campground", "Greens Lake Campground", anything)
        described_class.new(user, Date.new(2026, 6, 18)).run

        meta = evt.reload.metadata["travel"]
        expect(meta["post_travel_seconds"]).to eq(0)
        expect(meta["post_travel_minutes"]).to eq(0)
      end

      it "adds a default return-home leg when there's no to: override (solo tail)" do
        evt = make_event(
          name:     "No outbound",
          start_at: Time.zone.parse("2026-06-18 14:00"),
          end_at:   Time.zone.parse("2026-06-18 15:00"),
          location: "Office",
        )
        described_class.new(user, Date.new(2026, 6, 18)).run

        meta = evt.reload.metadata["travel"]
        # Return trip: Office → Home St (600s = 10m), arriving end_at + 600s.
        expect(meta["post_travel_to"]).to eq("Home St")
        expect(meta["post_travel_to_kind"]).to eq("home")
        expect(meta["post_travel_seconds"]).to eq(600)
        expect(meta["post_travel_minutes"]).to eq(10)
        expect(meta["post_arrive_at"]).to eq(evt.end_at.to_i + 600)
      end

      it "does NOT add a return-home leg when the event chains onward to a successor" do
        a = make_event(
          name: "First", start_at: Time.zone.parse("2026-06-18 14:00"),
          end_at: Time.zone.parse("2026-06-18 15:00"), location: "Office",
        )
        b = make_event(
          name: "Second", start_at: Time.zone.parse("2026-06-18 15:10"),
          end_at: Time.zone.parse("2026-06-18 16:00"), location: "Gym",
        )
        described_class.new(user, Date.new(2026, 6, 18)).run

        a_meta = a.reload.metadata["travel"]
        b_meta = b.reload.metadata["travel"]
        # A rolls straight into B → no return-home. B is the tail → returns home.
        expect(a_meta["chain_successor_id"]).to eq(b.id)
        expect(a_meta["post_travel_to"]).to be_nil
        expect(a_meta["post_travel_to_kind"]).to be_nil
        expect(b_meta["post_travel_to"]).to eq("Home St")
        expect(b_meta["post_travel_to_kind"]).to eq("home")
      end

      it "does NOT add a return-home leg when Home is unknown" do
        allow(address_book).to receive(:home).and_return(nil)
        evt = make_event(
          name: "Homeless", start_at: Time.zone.parse("2026-06-18 14:00"),
          end_at: Time.zone.parse("2026-06-18 15:00"), location: "Office",
        )
        described_class.new(user, Date.new(2026, 6, 18)).run

        meta = evt.reload.metadata["travel"]
        expect(meta["post_travel_to"]).to be_nil
        expect(meta["post_travel_to_kind"]).to be_nil
        expect(meta["post_travel_seconds"]).to be_nil
      end

      it "leaves the explicit to: outgoing leg untouched (no home leg appended)" do
        evt = make_event(
          name: "Explicit", start_at: Time.zone.parse("2026-06-18 14:00"),
          end_at: Time.zone.parse("2026-06-18 15:00"), location: "Office",
          notes: "to:Gym",
        )
        described_class.new(user, Date.new(2026, 6, 18)).run

        meta = evt.reload.metadata["travel"]
        expect(meta["post_travel_to"]).to eq("Gym")
        expect(meta["post_travel_to_kind"]).to eq("override")
      end

      it "breaks the travel chain when a successor declares an explicit from:" do
        a = make_event(
          name:     "Meeting A",
          start_at: Time.zone.parse("2026-06-18 14:00"),
          end_at:   Time.zone.parse("2026-06-18 15:00"),
          location: "Office",
        )
        b = make_event(
          name:     "Workout",
          start_at: Time.zone.parse("2026-06-18 15:15"),
          end_at:   Time.zone.parse("2026-06-18 16:15"),
          location: "Gym",
          notes:    "from:Home St",  # explicit — break chain even though gap is tight
        )
        described_class.new(user, Date.new(2026, 6, 18)).run

        a_meta = a.reload.metadata["travel"]
        b_meta = b.reload.metadata["travel"]
        expect(a_meta["chain_successor_id"]).to be_nil
        expect(b_meta["chain_predecessor_id"]).to be_nil
        expect(b_meta["travel_from_kind"]).to eq("override")
        expect(b_meta["travel_from"]).to eq("Home St")
      end

      it "uses before: as the incoming first stop independent of to:" do
        evt = make_event(
          name:     "Stop first",
          start_at: Time.zone.parse("2026-06-18 14:00"),
          end_at:   Time.zone.parse("2026-06-18 15:00"),
          location: "Home St",
          notes:    "before:Gym\nto:Far",
        )
        described_class.new(user, Date.new(2026, 6, 18)).run

        meta = evt.reload.metadata["travel"]
        # Multi-segment: Home St → Gym (1200) + Gym → Home St (1200, symmetric) = 2400.
        expect(meta["travel_seconds"]).to eq(2400)
        # Post-event = Home St → to:Far = 7200s.
        expect(meta["post_travel_seconds"]).to eq(7200)
        expect(meta["post_travel_to"]).to eq("Far")
      end
    end

    describe "schedule write-through" do
      it "mirrors an item's chain-computed travel onto its parent schedule" do
        schedule = create(:agenda_schedule, agenda: agenda, name: "TMS", start_time: "14:00",
          duration_minutes: 60, recurrence: { freq: "weekdays" },
          starts_on: Date.parse("2026-06-01"))
        schedule.update_columns(metadata: {})
        # Wipe any auto-materialized rows so this test owns the items.
        schedule.agenda_items.delete_all

        evt = agenda.agenda_items.create!(
          agenda_schedule: schedule,
          name: "TMS", kind: :event, location: "Office",
          start_at: Time.zone.parse("2026-06-22 14:00"),
          end_at:   Time.zone.parse("2026-06-22 15:00"),
        )
        described_class.new(user, Date.new(2026, 6, 22)).run

        schedule.reload
        sched_travel = schedule.metadata["travel"]
        expect(sched_travel["travel_minutes"]).to eq(10)
        expect(sched_travel["travel_seconds"]).to eq(600)
        expect(sched_travel["travel_from"]).to eq("Home St")
        # Return-home baseline mirrors too, so recurring phantoms render the
        # return band without a per-occurrence Google call. The arrive epoch
        # and destination address stay per-occurrence and must NOT leak.
        expect(sched_travel["post_travel_minutes"]).to eq(10)
        expect(sched_travel["post_travel_to_kind"]).to eq("home")
        expect(sched_travel).not_to have_key("post_arrive_at")
        expect(sched_travel).not_to have_key("post_travel_to")
        # Chain pointers and `leave_at` are item-specific — must NOT leak.
        expect(sched_travel).not_to have_key("chain_predecessor_id")
        expect(sched_travel).not_to have_key("leave_at")
      end

      it "does nothing for standalone items with no parent schedule" do
        evt = make_event(name: "Standalone", start_at: Time.zone.parse("2026-06-22 14:00"),
          end_at: Time.zone.parse("2026-06-22 15:00"), location: "Office")
        described_class.new(user, Date.new(2026, 6, 22)).run

        expect(evt.reload.metadata.dig("travel", "travel_minutes")).to eq(10)
        # No raise — schedule is nil.
      end

      it "does NOT clobber the schedule's from-Home baseline when the occurrence is chained behind another event at the same location" do
        # The TMS bug: a recurring event (every weekday at the same place)
        # chains behind a back-to-back predecessor at the same address, the
        # chain-derived travel_minutes=0 used to overwrite the schedule's
        # cached from-Home baseline (e.g. 10m), poisoning every future
        # phantom and stripping prepare/go vows across the calendar.
        schedule = create(:agenda_schedule, agenda: agenda, name: "TMS", start_time: "14:00",
          duration_minutes: 60, recurrence: { freq: "weekdays" },
          starts_on: Date.parse("2026-06-01"))
        schedule.update_columns(metadata: {
          "travel" => {
            "travel_from"      => "Home St",
            "travel_from_kind" => "home",
            "travel_seconds"   => 600,
            "travel_minutes"   => 10,
            "location_address" => "Office",
          },
        })
        schedule.agenda_items.delete_all

        predecessor = make_event(
          name:     "Prep",
          start_at: Time.zone.parse("2026-06-22 13:40"),
          end_at:   Time.zone.parse("2026-06-22 14:00"),
          location: "Office",
        )
        tms = agenda.agenda_items.create!(
          agenda_schedule: schedule,
          name: "TMS", kind: :event, location: "Office",
          start_at: Time.zone.parse("2026-06-22 14:00"),
          end_at:   Time.zone.parse("2026-06-22 15:00"),
        )
        described_class.new(user, Date.new(2026, 6, 22)).run

        # Per-occurrence: chained behind Prep, so travel_seconds drops to 0
        # and travel_from_kind flips to "event".
        tms_meta = tms.reload.metadata["travel"]
        expect(tms_meta["chain_predecessor_id"]).to eq(predecessor.id)
        expect(tms_meta["travel_from_kind"]).to eq("event")
        expect(tms_meta["travel_seconds"]).to eq(0)
        # Schedule baseline survives untouched — phantoms for next week still
        # see 10m from home.
        schedule.reload
        sched_travel = schedule.metadata["travel"]
        expect(sched_travel["travel_minutes"]).to eq(10)
        expect(sched_travel["travel_seconds"]).to eq(600)
        expect(sched_travel["travel_from_kind"]).to eq("home")
      end

      it "does NOT mirror travel cost when the occurrence has before: waypoints (per-occurrence delta, not baseline)" do
        schedule = create(:agenda_schedule, agenda: agenda, name: "Errands", start_time: "14:00",
          duration_minutes: 60, recurrence: { freq: "weekdays" },
          starts_on: Date.parse("2026-06-01"))
        schedule.update_columns(metadata: {
          "travel" => {
            "travel_from"      => "Home St",
            "travel_from_kind" => "home",
            "travel_seconds"   => 600,
            "travel_minutes"   => 10,
          },
        })
        schedule.agenda_items.delete_all

        agenda.agenda_items.create!(
          agenda_schedule: schedule,
          name: "Errands", kind: :event, location: "Office",
          start_at: Time.zone.parse("2026-06-22 14:00"),
          end_at:   Time.zone.parse("2026-06-22 15:00"),
          notes:    "before:Gym 5m",
        )
        described_class.new(user, Date.new(2026, 6, 22)).run

        sched_travel = schedule.reload.metadata["travel"]
        # Baseline 10m / 600s is intact — the per-occurrence Gym stop's cost
        # didn't get mirrored back.
        expect(sched_travel["travel_minutes"]).to eq(10)
        expect(sched_travel["travel_seconds"]).to eq(600)
      end
    end

    describe "chain-flip refire" do
      # write_metadata uses update_columns to avoid recursive self-fire,
      # which also bypasses after_commit — so Spell 388 ("Agenda Travel
      # Schedule") never sees the chain_predecessor_id flip and its
      # already-scheduled prepare/go go stale. The Service must emit
      # :agenda_item :updated explicitly when chain state changes.
      def collect_invocations
        invocations = []
        allow(::Arcana::Casting).to receive(:invoke) { |*args, **_kw|
          invocations << args
          nil
        }
        invocations
      end

      def flips_for(invocations, evt)
        # ::Arcana::Casting.invoke receives (user, scope, data, auth: …) — the
        # AgendaItem with cast_attrs is the data positional, args[2].
        invocations.count { |args|
          payload = args[2]
          args[1] == :agenda_item &&
            payload.respond_to?(:cast_attrs) &&
            payload.cast_attrs.is_a?(::Hash) &&
            payload.cast_attrs[:action] == :updated &&
            payload.id == evt.id
        }
      end

      it "fires :agenda_item :updated on BOTH sides when a link forms" do
        a = make_event(
          name:     "Prep",
          start_at: Time.zone.parse("2026-06-22 13:40"),
          end_at:   Time.zone.parse("2026-06-22 14:00"),
          location: "Office",
        )
        # Seed B without inline auto-sync interference by directly running
        # the Service after capture begins. First create has no chain (only
        # A exists at time of create), then B is added and we explicitly
        # rerun the Service to detect the new chain link.
        b = make_event(
          name:     "TMS",
          start_at: Time.zone.parse("2026-06-22 14:00"),
          end_at:   Time.zone.parse("2026-06-22 15:00"),
          location: "Office",
        )
        # Pre-clear B's chain metadata so the explicit run below sees a
        # nil→a.id transition. (Inline auto-sync from B's create has
        # already-run unpredictably across rspec configurations; this
        # makes the assertion deterministic.)
        b.update_columns(metadata: b.metadata.except("travel"))
        a.update_columns(metadata: a.metadata.except("travel"))

        invocations = collect_invocations
        described_class.new(user, Date.new(2026, 6, 22)).run

        # B gains a predecessor, A gains a successor. Both are Spell 388's
        # business: the predecessor decides B's prepare/go, the successor
        # decides whether A keeps its drive-home. Watching only the
        # predecessor left A's nav-home un-reconsidered.
        expect(flips_for(invocations, b)).to eq(1)
        expect(flips_for(invocations, a)).to eq(1)
      end

      it "fires for the event BEFORE one that just became a bike ride" do
        a = make_event(
          name:     "Meeting",
          start_at: Time.zone.parse("2026-06-22 13:00"),
          end_at:   Time.zone.parse("2026-06-22 14:00"),
          location: "Office",
        )
        b = make_event(
          name:     "Ride",
          start_at: Time.zone.parse("2026-06-22 14:15"),
          end_at:   Time.zone.parse("2026-06-22 15:00"),
          location: "Gym",
        )
        described_class.new(user, Date.new(2026, 6, 22)).run
        expect(a.reload.metadata.dig("travel", "chain_successor_id")).to eq(b.id)

        invocations = collect_invocations
        b.update_columns(notes: "bike")
        described_class.new(user, Date.new(2026, 6, 22)).run

        # A only loses a successor — nothing about its predecessor changes —
        # but Spell 388 has to put back the drive-home it removed while the
        # link existed.
        expect(a.reload.metadata.dig("travel", "chain_successor_id")).to be_nil
        expect(flips_for(invocations, a)).to eq(1)
        expect(flips_for(invocations, b)).to eq(1)
      end

      it "does NOT refire when chain state is unchanged across runs" do
        evt = make_event(
          name:     "Solo",
          start_at: Time.zone.parse("2026-06-22 14:00"),
          end_at:   Time.zone.parse("2026-06-22 15:00"),
          location: "Office",
        )
        # Establish baseline first.
        described_class.new(user, Date.new(2026, 6, 22)).run

        invocations = collect_invocations
        # Second run — fingerprint matches, write skipped, no refire.
        described_class.new(user, Date.new(2026, 6, 22)).run

        expect(flips_for(invocations, evt)).to eq(0)
      end

      it "fires :agenda_item :updated when an occurrence becomes unchained (predecessor removed)" do
        a = make_event(
          name:     "Prep",
          start_at: Time.zone.parse("2026-06-22 13:40"),
          end_at:   Time.zone.parse("2026-06-22 14:00"),
          location: "Office",
        )
        b = make_event(
          name:     "TMS",
          start_at: Time.zone.parse("2026-06-22 14:00"),
          end_at:   Time.zone.parse("2026-06-22 15:00"),
          location: "Office",
        )
        # Seed chained state.
        described_class.new(user, Date.new(2026, 6, 22)).run
        expect(b.reload.metadata.dig("travel", "chain_predecessor_id")).to eq(a.id)

        # A goes away — B's chain dissolves.
        a.destroy!

        invocations = collect_invocations
        described_class.new(user, Date.new(2026, 6, 22)).run

        expect(b.reload.metadata.dig("travel", "chain_predecessor_id")).to be_nil
        expect(flips_for(invocations, b)).to eq(1)
      end
    end

    describe "to: post-travel and chain detection" do
      it "chains A → B when A has to:X and B follows tightly via X" do
        # A: 14:00-15:00 at Home St, to:Office. Via Office, drive to B's
        # location (Gym) is 600s. B starts 15:05 at Gym — the gap
        # (14:55 leave-by) is BEFORE A's end + via-drive (15:10), so chain.
        a = make_event(
          name:     "Leave",
          start_at: Time.zone.parse("2026-06-18 14:00"),
          end_at:   Time.zone.parse("2026-06-18 15:00"),
          location: "Home St",
          notes:    "to:Office",
        )
        b = make_event(
          name:     "Arrive",
          start_at: Time.zone.parse("2026-06-18 15:05"),
          end_at:   Time.zone.parse("2026-06-18 16:00"),
          location: "Gym",
        )
        described_class.new(user, Date.new(2026, 6, 18)).run

        a_meta = a.reload.metadata["travel"]
        b_meta = b.reload.metadata["travel"]
        expect(a_meta["chain_successor_id"]).to eq(b.id)
        expect(b_meta["chain_predecessor_id"]).to eq(a.id)
      end

      it "does not chain when the via-to: route fits within the gap" do
        # A ends 12:00, to:Office. B starts 16:00 at Gym — plenty of slack.
        a = make_event(
          name:     "Meeting",
          start_at: Time.zone.parse("2026-06-18 11:00"),
          end_at:   Time.zone.parse("2026-06-18 12:00"),
          location: "Home St",
          notes:    "to:Office",
        )
        b = make_event(
          name:     "Workout",
          start_at: Time.zone.parse("2026-06-18 16:00"),
          end_at:   Time.zone.parse("2026-06-18 17:00"),
          location: "Gym",
        )
        described_class.new(user, Date.new(2026, 6, 18)).run

        a_meta = a.reload.metadata["travel"]
        b_meta = b.reload.metadata["travel"]
        expect(a_meta["chain_successor_id"]).to be_nil
        expect(b_meta["chain_predecessor_id"]).to be_nil
      end
    end

    it "uses after: list's last entry as the outgoing location for next chain decision" do
      a = make_event(
        name:     "A",
        start_at: Time.zone.parse("2026-06-18 14:00"),
        end_at:   Time.zone.parse("2026-06-18 15:00"),
        location: "Office",
        notes:    "after:Gym",
      )
      b = make_event(
        name:     "B",
        start_at: Time.zone.parse("2026-06-18 16:00"),
        end_at:   Time.zone.parse("2026-06-18 17:00"),
        location: "Office",
      )
      described_class.new(user, Date.new(2026, 6, 18)).run

      # Chain decision compares Gym→Home vs leaving for B from Home.
      # Gym→Home is 1200s = 20m, A ends 15:00, so user can be home at 15:20.
      # B leave time = 16:00 - Home→Office (600s = 10m) = 15:50. Plenty of room.
      # So chain should NOT form.
      a_meta = a.reload.metadata["travel"]
      expect(a_meta["chain_successor_id"]).to be_nil
    end
  end

  # travel_nav_address lets a display-only location name ("Eyebrow
  # appointment", "Far") point the geocoder + Distance Matrix at a real
  # address, so the car navigates correctly and the drive time is right —
  # without changing the label the user sees.
  describe "travel_nav_address override" do
    it "resolves + measures against the nav address, not the display location" do
      evt = make_event(
        name:               "Eyebrow appointment",
        start_at:           Time.zone.parse("2026-06-18 14:00"),
        end_at:             Time.zone.parse("2026-06-18 15:00"),
        location:           "Far",     # would be Home→Far = 7200s = 120m
        travel_nav_address: "Office",  # real address: Home→Office = 600s = 10m
      )
      described_class.new(user, Date.new(2026, 6, 18)).run

      meta = evt.reload.metadata["travel"]
      # Distance Matrix used the nav address, not the far-away display name.
      expect(meta["location_address"]).to eq("Office")
      expect(meta["travel_seconds"]).to eq(600)
      expect(meta["travel_minutes"]).to eq(10)
      # The display location itself is untouched.
      expect(evt.location).to eq("Far")
    end

    # A geocode that answered for the OLD location text is not an answer about
    # the new one. It is also what the Distance Matrix leg is measured against,
    # so keeping it reports a confident drive to somewhere this event isn't.
    describe "when the corrected location can't be placed" do
      let(:evt) {
        make_event(
          name:     "Yappy Hour",
          start_at: Time.zone.parse("2026-06-18 18:30"),
          end_at:   Time.zone.parse("2026-06-18 21:00"),
          location: "Yappy Hour",
        )
      }

      # The bare event name: nothing geocodes it, and Places answers with
      # whatever is nearest to where they already are.
      before do
        allow(address_book).to receive(:geocode).with("Yappy Hour").and_return(nil)
        allow(address_book).to receive(:nearest_from_name) { |_name, extract:|
          extract == :address ? "A House In Herriman" : [40.49, -112.02]
        }
        evt
        described_class.new(user, Date.new(2026, 6, 18)).run
        expect(evt.reload.metadata["travel"]["location_address"]).to eq("A House In Herriman")

        allow(address_book).to receive(:geocode).and_return(nil)
        allow(address_book).to receive(:nearest_from_name).and_return(nil)
        evt.update!(location: "1060 S 900 W, Salt Lake City")
        described_class.new(user, Date.new(2026, 6, 18)).run
      end

      # The fingerprint stays off, so the next run tries again rather than
      # treating the gap as settled.
      it "forgets the old address, measures the typed location, and leaves the fingerprint off", :aggregate_failures do
        meta = evt.reload.metadata["travel"]
        expect(meta["location_address"]).to be_nil
        expect(meta["location_fingerprint"]).to be_nil
        expect(address_book).to have_received(:traveltime_seconds).with(
          "1060 S 900 W, Salt Lake City", any_args,
        ).at_least(:once)
      end
    end

    it "writes nothing when a resolve fails and there was nothing there before" do
      allow(address_book).to receive(:geocode).and_return(nil)
      allow(address_book).to receive(:nearest_from_name).and_return(nil)
      evt = make_event(
        name:     "Yappy Hour",
        start_at: Time.zone.parse("2026-06-18 18:30"),
        end_at:   Time.zone.parse("2026-06-18 21:00"),
        location: "Yappy Hour",
      )
      described_class.new(user, Date.new(2026, 6, 18)).run

      expect(evt.reload.metadata["travel"]).not_to have_key("location_address")
    end

    it "re-resolves when the nav address changes (fingerprint tracks it)" do
      evt = make_event(
        name:     "Eyebrow appointment",
        start_at: Time.zone.parse("2026-06-18 14:00"),
        end_at:   Time.zone.parse("2026-06-18 15:00"),
        location: "Far",
      )
      described_class.new(user, Date.new(2026, 6, 18)).run
      expect(evt.reload.metadata["travel"]["travel_minutes"]).to eq(120)

      evt.update!(travel_nav_address: "Office")
      described_class.new(user, Date.new(2026, 6, 18)).run

      meta = evt.reload.metadata["travel"]
      expect(meta["location_address"]).to eq("Office")
      expect(meta["travel_minutes"]).to eq(10)
    end
  end

  it "doesn't leave from an event that was cancelled" do
    office = make_event(
      name: "Meeting", location: "Office",
      start_at: Time.zone.parse("2026-06-18 14:00"), end_at: Time.zone.parse("2026-06-18 15:00")
    )
    gym = make_event(
      name: "Workout", location: "Gym",
      start_at: Time.zone.parse("2026-06-18 15:20"), end_at: Time.zone.parse("2026-06-18 16:00")
    )
    office.update_columns(status: :cancelled) # rubocop:disable Rails/SkipsModelValidations
    described_class.new(user, Date.new(2026, 6, 18)).run

    expect(gym.reload.metadata["travel"]["travel_from"]).to eq("Home St")
  end
end

require "rails_helper"

# One leg, one row, however many things saw it. The reporters disagree about
# vocabulary ("depart" / "departed" / "left"), about coordinate shape (a pair,
# two keys, or the `"lat,lng"` string the offline queue tokenizes out of a
# Shortcut line), and about timing — a phone geofence trips at its radius and
# the car when it rolls, minutes apart on the same journey.
RSpec.describe TravelResolver do
  let(:user) { create(:user) }
  let(:home) { [40.48038, -111.99827] }

  # `home` is a saved place, as it is for anyone. Which contacts exist is
  # otherwise whatever the shared test database holds for `User.me`, and a
  # departure from somewhere unsaved names itself differently.
  before {
    allow(::LocationCache).to receive(:current_location_name).and_return("Home")
    allow(::LocationCache).to receive(:nearby_contact) { |loc| Contact.new(name: "Home") if loc == home }
  }

  def record(**payload)
    described_class.record({ action: :departed, lat: home.first, lng: home.last }.merge(payload), user: user)
  end

  describe "the words each reporter uses" do
    it "reads them all as the same two things" do
      words = {
        depart:   :departed,
        departed: :departed,
        left:     :departed,
        exit:     :departed,
        arrive:   :arrived,
        arrived:  :arrived,
        enter:    :arrived,
      }

      expect(words.transform_values { |_| nil }.keys.index_with { |word|
        described_class.normalize_action(word)
      }).to eq(words)
    end

    it "is not case or whitespace sensitive" do
      expect(described_class.normalize_action(" Arrived ")).to eq(:arrived)
    end

    it "records nothing for a word it doesn't know" do
      expect(record(action: :loitering)).to be_nil
    end
  end

  describe "the coordinate" do
    # The string is what `Tokenizing.parse` pulls out of `location:"40.48,-111.99"`.
    it "takes separate keys, a pair, or the offline queue's string, and none from a place name" do
      expect(described_class.coord_from(lat: 40.1, lng: -111.9)).to eq([40.1, -111.9])
      expect(described_class.coord_from(coord: [40.1, -111.9])).to eq([40.1, -111.9])
      expect(described_class.coord_from(location: "40.48045593063188,-111.9983115258447"))
        .to eq([40.48045593063188, -111.9983115258447])
      expect(described_class.coord_from(location: "Home")).to be_nil
    end
  end

  describe "recording a leg" do
    it "opens a row named for what happened" do
      result = record(source: :phone)

      event = ActionEvent.find(result[:event_id])
      expect(event.name).to eq("departed")
      expect(event.notes).to eq("Home")
    end

    # How a report reached us decides whether to believe it; it is not a fact
    # about the leg, and it does not go on the row.
    it "files the reporter's coordinate under the reporter's own key, and nothing else" do
      result = record(source: :phone)

      expect(ActionEvent.find(result[:event_id]).data).to eq(
        "phone" => { "lat" => home.first, "lng" => home.last, "name" => "Home" },
      )
    end

    it "adds a second reporter to the same row" do
      first = record(source: :phone)
      second = record(source: :tesla, lat: 40.480359, lng: -111.998125)

      expect(second[:event_id]).to eq(first[:event_id])
      expect(ActionEvent.find(first[:event_id]).data.keys).to contain_exactly("phone", "tesla")
    end

    it "opens a new row once the window has passed" do
      first = record(source: :phone)

      second = travel_to((described_class::MERGE_WINDOW + 1.minute).from_now) { record(source: :tesla) }

      expect(second[:event_id]).not_to eq(first[:event_id])
    end

    it "keeps departures and arrivals apart" do
      departed = record(action: :departed, source: :phone)
      arrived = record(action: :arrived, source: :phone)

      expect(arrived[:event_id]).not_to eq(departed[:event_id])
    end

    # The car's reverse-geocode is the coarser of the two names, and `notes` is
    # what a person reads off the event.
    it "lets the phone name the place, not the car" do
      allow(::LocationCache).to receive(:current_location_name).and_return("Herriman")
      first = record(source: :tesla)
      allow(::LocationCache).to receive(:current_location_name).and_return("Home")

      record(source: :phone)

      expect(ActionEvent.find(first[:event_id]).notes).to eq("Home")
    end

    # Reported from past the boundary, so the coordinate itself names the town.
    describe "naming a departure for the place it left" do
      let(:down_the_road) { [40.47818, -111.98158] }

      before { allow(::LocationCache).to receive(:current_location_name).and_return("Herriman") }

      def depart_from_road
        record(source: :phone, lat: down_the_road.first, lng: down_the_road.last)
      end

      it "takes where they last arrived" do
        travel_to(2.hours.ago) {
          user.action_events.create!(name: :arrived, notes: "Home", data: { phone: { lat: home.first, lng: home.last } })
        }

        expect(depart_from_road[:location]).to eq("Home")
      end

      it "keeps the name of a leg another reporter just opened" do
        user.action_events.create!(name: :departed, notes: "Home", data: { tesla: { lat: home.first, lng: home.last } })

        expect(depart_from_road[:location]).to eq("Home")
      end

      it "is where they last arrived, not the saved place next door the geofence tripped by" do
        allow(::LocationCache).to receive_messages(current_location_name: "B's", nearby_contact: Contact.new(name: "B's"))
        travel_to(6.hours.ago) {
          user.action_events.create!(name: :arrived, notes: "Home", data: { phone: { lat: home.first, lng: home.last } })
        }

        expect(record(source: :phone, lat: 40.479019, lng: -111.998513)[:location]).to eq("Home")
      end

      it "is the town when their last arrival was somewhere else entirely" do
        user.action_events.create!(name: :arrived, notes: "Costco", data: { phone: { lat: 40.7, lng: -111.85 } })

        expect(depart_from_road[:location]).to eq("Herriman")
      end

      it "is the town once they've already left" do
        travel_to(1.hour.ago) {
          user.action_events.create!(name: :departed, notes: "Home", data: { phone: { lat: home.first, lng: home.last } })
        }

        expect(depart_from_road[:location]).to eq("Herriman")
      end
    end
  end

  # Home's fence is 150 m out, and B's sits inside it, nearer the point where a
  # car coming up the street crosses it than the house is.
  describe "a geofence that names its place" do
    let(:crossing) { [40.47980, -111.99958] }
    let(:storage) { user.contacts.create!(name: "Storage") }
    let(:place) { storage.addresses.create!(user: user, label: "Herriman", lat: 40.4887, lng: -112.0107) }

    before { allow(::LocationCache).to receive(:current_location_name).and_return("B's") }

    def cross(action, **payload)
      record(action: action, lat: crossing.first, lng: crossing.last, place_id: place.id.to_s, **payload)
    end

    it "is named for that place, not for whatever is nearest where it tripped" do
      expect(cross(:arrived)[:location]).to eq("Storage")
    end

    it "renames a leg an earlier report named for a house down the street", :aggregate_failures do
      first = record(action: :arrived, lat: crossing.first, lng: crossing.last)
      cross(:arrived)

      event = ActionEvent.find(first[:event_id])
      expect(event.notes).not_to eq("B's")
      expect(event.notes).to eq("Storage")
    end

    it "is where it says they left, over a last arrival named for a house down the street" do
      user.action_events.create!(name: :arrived, notes: "B's", data: { phone: { lat: home.first, lng: home.last } })

      expect(cross(:departed)[:location]).to eq("Storage")
    end

    it "is never another person's saved place" do
      elsewhere = create(:user).contacts.create!(name: "Theirs")
      address = elsewhere.addresses.create!(user: elsewhere.user, lat: 40.4887, lng: -112.0107)

      expect(cross(:arrived, place_id: address.id.to_s)[:location]).to eq("B's")
    end
  end

  describe "who is allowed to announce it" do
    it "lets the phone, which is where the person is" do
      expect(record(source: :phone)[:announce]).to be(true)
    end

    # Everything listening on `travel:` — the garage verify, the TODO ping, the
    # queued arrival commands — is about Rocco being gone, not the car.
    it "does not let the car" do
      expect(record(source: :tesla)[:announce]).to be(false)
    end

    # The car crosses the home boundary before a geofence at its radius does,
    # so on any drive the car opens the row and the phone arrives second.
    # Announcing on row creation would hand every leg to the one reporter that
    # must never announce.
    it "still lets the phone announce a leg the car opened" do
      record(source: :tesla)

      expect(record(source: :phone)[:announce]).to be(true)
    end

    it "announces the leg once, not once per phone report" do
      record(source: :phone)

      expect(record(source: :phone)[:announce]).to be(false)
    end

    it "announces a second leg the person reports from somewhere else inside the window" do
      record(source: :phone, lat: 40.480958, lng: -111.98846)

      later = record(source: :phone, lat: 40.48449, lng: -111.98563)

      expect(later[:announce]).to be(true)
      expect(user.action_events.where(name: :departed).count).to eq(2)
    end

    # A phone that was offline replays its queued edges together: home, out
    # past the fence, home again, all in one second.
    it "announces coming back after going the other way inside the window" do
      record(source: :phone, action: :arrived)
      record(source: :phone, action: :departed)

      back = record(source: :phone, action: :arrived)

      expect(back[:announce]).to be(true)
      expect(user.action_events.order(:id).pluck(:name)).to eq(["arrived", "departed", "arrived"])
    end

    it "still merges the car's copy of a leg into the person's, however far apart" do
      record(source: :phone, lat: 40.48449, lng: -111.98563)

      record(source: :tesla, lat: 40.480958, lng: -111.98846)

      expect(user.action_events.where(name: :departed).count).to eq(1)
    end

    # The geofence tripped 400 m out; the car's copy for the phone aboard
    # carries the car's point at the boundary, which the car already put on
    # the row.
    it "folds the car's copy for the phone into a leg the geofence opened far off" do
      record(source: :phone, lat: 40.478615, lng: -112.002299)
      record(source: :tesla, lat: 40.480569, lng: -111.998742)

      copy = record(source: :phone, lat: 40.480569, lng: -111.998742)

      expect(copy[:announce]).to be(false)
      expect(user.action_events.where(name: :departed).count).to eq(1)
    end

    # The same drive the other way round: the car and its copy for the phone
    # land first at the boundary, and the geofence 400 m out lands after them.
    it "folds a geofence that trips far off into a leg the car is already on" do
      record(source: :tesla, lat: 40.480402, lng: -111.998186)
      record(source: :phone, lat: 40.480402, lng: -111.998186)

      geofence = record(source: :phone, lat: 40.478698, lng: -112.001716)

      expect(geofence[:announce]).to be(false)
      expect(user.action_events.where(name: :departed).count).to eq(1)
    end

    # Left the neighbor's, got home, and then the car's copy of both a few
    # seconds behind. Getting home isn't coming back to the neighbor's.
    it "doesn't take arriving somewhere else as coming back" do
      next_door = [40.47918, -111.99830]
      allow(::LocationCache).to receive(:current_location_name) { |loc| loc == next_door ? "B's" : "Home" }
      allow(::LocationCache).to receive(:nearby_contact) { |loc|
        Contact.new(name: loc == next_door ? "B's" : "Home")
      }

      record(source: :phone, action: :arrived, lat: next_door.first, lng: next_door.last)
      left = record(source: :phone, action: :departed, lat: next_door.first, lng: next_door.last)
      home_again = record(source: :phone, action: :arrived)

      copies = [
        record(source: :phone, action: :departed, lat: next_door.first, lng: next_door.last),
        record(source: :phone, action: :arrived),
      ]

      expect([left, home_again].pluck(:announce)).to eq([true, true])
      expect(copies.pluck(:announce)).to eq([false, false])
      expect(user.action_events.order(:id).pluck(:name, :notes)).to eq([
        ["arrived", "B's"],
        ["departed", "B's"],
        ["arrived", "Home"],
      ])
    end

    it "defaults an unnamed reporter to the phone" do
      expect(record[:source]).to eq(:phone)
    end
  end

  # A phone out of signal replays its queued edges on reconnecting, each
  # carrying the time it really happened.
  describe "a report that arrives late" do
    let(:away) { [43.6, -116.4] }

    it "drops one that something newer has already overtaken" do
      fresh = record(action: :arrived, source: :tesla, lat: away.first, lng: away.last)

      late = record(action: :departed, source: :phone, timestamp: 20.minutes.ago)

      expect(late).to be_nil
      expect(ActionEvent.where(user: user).pluck(:id)).to eq([fresh[:event_id]])
    end

    it "files one nothing has overtaken at the time it happened, without announcing it" do
      happened = 30.minutes.ago.change(usec: 0)

      result = record(action: :arrived, source: :phone, timestamp: happened.iso8601)

      expect(result[:announce]).to be(false)
      expect(ActionEvent.find(result[:event_id]).timestamp).to eq(happened)
    end

    it "treats a report stamped now as news" do
      result = record(action: :arrived, source: :phone, timestamp: Time.current)

      expect(result[:announce]).to be(true)
    end
  end

  # 2026-09-10: the radio connected and dropped five times in three minutes
  # from the same spot in the garage while Rocco was inside the house, and the
  # first of those recorded a departure that stood unmatched all day.
  describe "a Bluetooth pairing in the garage" do
    let(:garage) { [40.480456, -111.998311] }

    before do
      allow(::LocationCache).to receive(:at_home?) { |coord| coord.present? && coord.first > 40.48 && coord.first < 40.481 }
    end

    def pairing(**payload)
      described_class.record(
        { action: :depart, lat: garage.first, lng: garage.last, via: :bluetooth }.merge(payload), user: user
      )
    end

    it "records nothing at all, and says so" do
      result = :unset
      expect { result = pairing }.not_to change(ActionEvent, :count)
      expect(result).to be_nil
    end

    it "stays quiet through the whole storm" do
      expect {
        5.times { pairing(action: :depart) && pairing(action: :arrive) }
      }.not_to change(ActionEvent, :count)
    end

    # The live post says `bluetooth_connected` outright and is labelled in
    # Ruby. The copy the Shortcut replays carries only the coordinate, so its
    # own vocabulary is the only marker it has: 80 of 81 `depart` lines and 74
    # of 75 `arrive` lines in the log window arrived alongside a Bluetooth
    # post, against 10 of 59 `arrived` lines.
    # The half-word separates the two automations, and an explicit label beats
    # the word.
    it "knows the queued copy by its word, believes the geofence's, and takes a label over either" do
      expect(described_class.normalize_via(action: "depart")).to eq(:bluetooth)
      expect(described_class.normalize_via(action: "arrive")).to eq(:bluetooth)
      expect(described_class.normalize_via(action: "arrived")).to eq(:geofence)
      expect(described_class.normalize_via(action: "departed")).to eq(:geofence)
      expect(described_class.normalize_via(action: "depart", via: "geofence")).to eq(:geofence)
      expect(described_class.normalize_via(action: "departed", via: "bluetooth")).to eq(:bluetooth)
    end

    it "refuses the queued copy at home, by its word alone" do
      expect { pairing(action: :depart, via: nil) }.not_to change(ActionEvent, :count)
    end

    # Which is the whole point of keeping the distinction: the geofence
    # reporting from the same spot is the signal, not the noise.
    it "does not refuse a geofence departure from the same spot" do
      expect { pairing(action: :departed, via: nil) }.to change(ActionEvent, :count).by(1)
    end

    # The geofence is what the house is meant to listen to at home, and it
    # trips at its own radius — sometimes right on the pin.
    it "does not swallow the geofence reporting from the same spot" do
      expect { pairing(action: :departed, via: :geofence) }.to change(ActionEvent, :count).by(1)
    end

    # The pairing that matters: connect at Home, drop at Horsetail Falls.
    it "does not swallow the same radio away from home" do
      expect { pairing(action: :arrive, lat: 40.48263, lng: -111.75021) }.to change(ActionEvent, :count).by(1)
    end
  end

  # The radio connecting and dropping in a parked car is the same storm
  # wherever the car is parked.
  describe "a Bluetooth pairing where they last arrived" do
    let(:parked) { [40.491365, -112.027578] }

    before {
      allow(::LocationCache).to receive(:at_home?).and_return(false)
      record(action: :arrived, source: :phone, lat: parked.first, lng: parked.last)
    }

    def pairing(action, lat: 40.49134349, lng: -112.02751470)
      described_class.record({ action: action, lat: lat, lng: lng, via: :bluetooth }, user: user)
    end

    it "records no leg out and back from the spot they're parked on" do
      expect {
        pairing(:depart)
        pairing(:arrive)
        pairing(:depart)
      }.not_to change(ActionEvent, :count)
    end

    it "still records the radio dropping somewhere else after a departure" do
      record(action: :departed, source: :phone, lat: parked.first, lng: parked.last)

      expect { pairing(:arrive, lat: 40.48263, lng: -111.75021) }.to change(ActionEvent, :count).by(1)
    end

    it "still records the radio somewhere other than where they arrived" do
      expect { pairing(:depart, lat: 40.48263, lng: -111.75021) }.to change(ActionEvent, :count).by(1)
    end

    it "still believes the geofence on the same spot" do
      expect {
        described_class.record({ action: :departed, lat: parked.first, lng: parked.last }, user: user)
      }.to change(ActionEvent, :count).by(1)
    end
  end

  # Chelsea taking the car while Rocco stays in: a `departed` row that carries
  # the car and nothing else. This is the query that answers it.
  it "leaves the car's solo legs findable and silent" do
    record(source: :tesla)

    solo = user.action_events.where(name: :departed).search_data_source(:tesla).reject { |e|
      e.data.key?("phone")
    }
    expect(solo.length).to eq(1)
  end

  # Each report runs on its own connection, so these commit, and the rows they
  # made are removed afterwards.
  describe "two reports of one leg at once" do
    self.use_transactional_tests = false

    around do |example|
      last = ActionEvent.maximum(:id).to_i
      example.run
    ensure
      ActionEvent.where("id > ?", last).delete_all
    end

    # Asking whether the leg was announced is slowed so both reports have asked
    # before either has written, unless the second is kept waiting.
    before {
      asking = receive(:announced_already?).and_wrap_original { |original, *args, **opts|
        original.call(*args, **opts).tap { sleep(0.3) }
      }
      allow(described_class).to asking
    }

    it "announces the leg once, on one row" do
      payload = { action: :arrived, source: :phone, lat: home.first, lng: home.last }

      results = 2.times.map {
        Thread.new {
          ActiveRecord::Base.connection_pool.with_connection {
            described_class.record(payload, user: User.me)
          }
        }
      }.map(&:value)

      expect(results.pluck(:announce)).to contain_exactly(true, false)
      expect(results.pluck(:event_id).uniq.length).to eq(1)
    end
  end
end

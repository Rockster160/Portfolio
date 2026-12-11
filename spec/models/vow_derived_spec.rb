require "rails_helper"

# Verifies the source-linked Vow feature end-to-end:
#   - the FK + offset columns persist
#   - source.start_at changes propagate to derived rows
#   - source destroy cascades the derived rows
#   - Universal.vow_for upserts (no dupes per (source, name))
#   - Universal.release_vow_for tears down
#   - Google sync no-longer-suppresses :agenda_item invocations on incremental
#     runs (sync_token present), still suppresses on bootstrap (blank token)
RSpec.describe "Derived Vow (source_item_id + offset)" do
  let(:user) { create(:user) }
  let(:agenda) { create(:agenda, user: user) }
  let(:event) {
    create(:agenda_item, agenda: agenda, kind: :event,
      name: "Serenity",
      location: "3300 N TRIUMPH BLVD STE 500",
      start_at: 2.hours.from_now,
      end_at:   2.hours.from_now + 30.minutes,
    )
  }

  describe "AR-level propagation" do
    it "moves a pending derived row when source.start_at changes, and skips a started one" do
      vow = user.vows.create!(
        source_item:    event,
        name:           "suite-reminder",
        offset_seconds: -5 * 60,
        invoke:         "suite-reminder",
        execute_at:     event.start_at - 5.minutes,
        data:           { e_name: "Serenity", suite: "STE 500" },
      )
      started = user.vows.create!(
        source_item:    event,
        name:           "started-reminder",
        offset_seconds: -5 * 60,
        invoke:         "suite-reminder",
        execute_at:     event.start_at - 5.minutes,
        started_at:     Time.current,
        data:           {},
      )
      old_execute_at = started.execute_at
      new_start = event.start_at + 3.hours
      event.update!(start_at: new_start, end_at: new_start + 30.minutes)
      expect(vow.reload.execute_at).to be_within(1.second).of(new_start - 5.minutes)
      expect(started.reload.execute_at).to be_within(1.second).of(old_execute_at)
    end

    # A move that lands the vow in the past would fire it on the spot —
    # the "reminder arrived at the event" that vow_for refuses on create.
    it "removes a derived row the move puts in the past" do
      user.vows.create!(
        source_item: event, name: "suite-reminder", offset_seconds: -30 * 60,
        invoke: "suite-reminder", execute_at: event.start_at - 30.minutes, data: {}
      )
      soon = 10.minutes.from_now
      expect {
        event.update!(start_at: soon, end_at: soon + 30.minutes)
      }.to change { Vow.derived.count }.by(-1)
    end

    describe "a row measured from end_at" do
      let!(:vow) {
        user.vows.create!(
          source_item: event, name: "nav-home", offset_seconds: -10 * 60,
          source_edge: :end, invoke: "nav-home",
          execute_at: event.end_at - 10.minutes, data: {}
        )
      }

      it "follows end_at, not start_at, when the event moves" do
        new_start = event.start_at + 3.hours
        event.update!(start_at: new_start, end_at: new_start + 30.minutes)

        expect(vow.reload.execute_at).to be_within(1.second).of(new_start + 20.minutes)
      end

      it "follows a change to end_at alone" do
        longer = event.end_at + 1.hour
        event.update!(end_at: longer)

        expect(vow.reload.execute_at).to be_within(1.second).of(longer - 10.minutes)
      end

      it "leaves a start_at row alone when only end_at changes" do
        start_row = user.vows.create!(
          source_item: event, name: "suite-reminder", offset_seconds: -300,
          invoke: "suite-reminder", execute_at: event.start_at - 5.minutes, data: {}
        )
        event.update!(end_at: event.end_at + 1.hour)

        expect(start_row.reload.execute_at).to be_within(1.second).of(event.start_at - 5.minutes)
      end
    end

    it "destroys derived rows when source is destroyed (FK cascade)" do
      user.vows.create!(
        source_item: event, name: "suite-reminder", offset_seconds: -300,
        invoke: "suite-reminder", execute_at: event.start_at - 5.minutes, data: {},
      )
      expect { event.destroy }.to change { Vow.count }.by(-1)
    end
  end

  describe "validations on derived rows" do
    it "requires offset_seconds + name when source_item_id is set" do
      vow = user.vows.build(
        source_item: event,
        invoke:      "suite-reminder",
        execute_at:  Time.current,
        data:        {},
      )
      expect(vow).not_to be_valid
      expect(vow.errors[:offset_seconds]).to be_present
      expect(vow.errors[:name]).to be_present
    end

    it "enforces uniqueness of (source_item_id, name) per user" do
      user.vows.create!(
        source_item: event, name: "suite-reminder", offset_seconds: -300,
        invoke: "suite-reminder", execute_at: Time.current, data: {},
      )
      dup = user.vows.build(
        source_item: event, name: "suite-reminder", offset_seconds: -300,
        invoke: "suite-reminder", execute_at: Time.current, data: {},
      )
      expect(dup).not_to be_valid
      expect(dup.errors[:name]).to be_present
    end
  end

  describe "Universal.vow_for via Arcana" do
    let(:code) {
      <<~'ARCANA'
        src = Universal.input_data()::Hash
        payload = Hash.new({
          k1 = Keyval.new("e_name", "Serenity")::Keyval
          k2 = Keyval.new("suite", "STE 500")::Keyval
        })::Hash
        out = Universal.vow_for(src, "suite-reminder", -5, "minutes", "suite-reminder", payload)::Vow
      ARCANA
    }

    it "creates a derived Vow linked to the source, and upserts it on a re-run" do
      expect {
        ::Arcana.cast(user, code, event.serialize.merge(id: event.id))
      }.to change { Vow.derived.count }.by(1)
      vow = Vow.derived.last
      expect(vow.source_item_id).to eq(event.id)
      expect(vow.name).to eq("suite-reminder")
      expect(vow.offset_seconds).to eq(-300)
      expect(vow.execute_at).to be_within(1.second).of(event.start_at - 5.minutes)
      expect(vow.data["e_name"]).to eq("Serenity")

      expect {
        ::Arcana.cast(user, code, event.serialize.merge(id: event.id))
      }.not_to change { Vow.derived.count }
    end

    # An event that moves after its vow already fired has to fire again at
    # the new time, not stay spent.
    describe "re-arming a vow that has already fired" do
      before {
        ::Arcana.cast(user, code, event.serialize.merge(id: event.id))
        Vow.derived.last.update!(started_at: Time.current, completed_at: Time.current)
      }

      # `ready` is `not_started`, so a spent row re-armed to a future time would
      # be a vow nothing ever picks up.
      it "un-fires the row so it comes due again at the new time" do
        moved = event.start_at + 45.minutes
        event.update_columns(start_at: moved, end_at: moved + 30.minutes)
        ::Arcana.cast(user, code, event.reload.serialize.merge(id: event.id))

        vow = Vow.derived.last

        expect(vow.execute_at).to be_within(1.second).of(moved - 5.minutes)
        expect(vow.started_at).to be_nil
        expect(vow.completed_at).to be_nil
        travel_to(moved - 4.minutes) {
          expect(user.vows.ready).to include(vow)
        }
      end

      it "leaves it spent when nothing re-arms it" do
        vow = Vow.derived.last

        expect(vow.started_at).to be_present
        expect(user.vows.ready).not_to include(vow)
      end
    end

    it "refuses to make a derived vow whose execute_at is already past" do
      past_event = create(:agenda_item, agenda: agenda, kind: :event,
        name: "Old", location: "STE 100",
        start_at: 2.minutes.ago, end_at: 30.minutes.from_now)
      expect {
        ::Arcana.cast(user, code, past_event.serialize.merge(id: past_event.id))
      }.not_to change { Vow.derived.count }
    end

    it "releases any existing derived vow when a re-run lands in the past window" do
      # First run while in window — creates the row
      ::Arcana.cast(user, code, event.serialize.merge(id: event.id))
      expect(Vow.derived.count).to eq(1)
      # Move the source's start_at into the past — the next attunement run
      # would otherwise re-upsert a row that fires immediately. Use
      # update_columns so we don't trip the propagate-on-change callback,
      # which would also be a valid path to test, but isn't what we're
      # checking here.
      event.update_columns(start_at: 2.minutes.ago, end_at: 28.minutes.from_now)
      expect {
        ::Arcana.cast(user, code, event.reload.serialize.merge(id: event.id))
      }.to change { Vow.derived.count }.by(-1)
    end

    it "Universal.vow_for_end stamps the row as measured from end_at" do
      end_code = <<~ARCANA
        src = Universal.input_data()::Hash
        out = Universal.vow_for_end(src, "nav-home", -10, "minutes", "nav-home", {})::Vow
      ARCANA
      ::Arcana.cast(user, end_code, event.serialize.merge(id: event.id))

      vow = Vow.derived.sole
      expect(vow).to be_source_edge_end
      expect(vow.execute_at).to be_within(1.second).of(event.end_at - 10.minutes)
    end

    describe "a cancelled source" do
      let(:end_code) {
        <<~ARCANA
          src = Universal.input_data()::Hash
          out = Universal.vow_for_end(src, "nav-home", -10, "minutes", "nav-home", {})::Vow
        ARCANA
      }

      it "re-arms nothing, from either edge, and removes what was there" do
        ::Arcana.cast(user, code, event.serialize.merge(id: event.id))
        ::Arcana.cast(user, end_code, event.serialize.merge(id: event.id))
        event.update_columns(status: AgendaItem.statuses[:cancelled])

        expect {
          ::Arcana.cast(user, code, event.reload.serialize.merge(id: event.id))
          ::Arcana.cast(user, end_code, event.serialize.merge(id: event.id))
        }.to change { Vow.derived.count }.from(2).to(0)
      end
    end

    it "Universal.release_vow_for destroys the row" do
      ::Arcana.cast(user, code, event.serialize.merge(id: event.id))
      removal_code = <<~'ARCANA'
        src = Universal.input_data()::Hash
        out = Universal.release_vow_for(src, "suite-reminder")::Boolean
      ARCANA
      expect {
        ::Arcana.cast(user, removal_code, event.serialize.merge(id: event.id))
      }.to change { Vow.derived.count }.by(-1)
    end
  end

  describe "Google sync suppression" do
    it "invokes :agenda_item during INCREMENTAL sync (token present)" do
      synced_agenda = create(:agenda, user: user, sync_token: "PRIOR_TOKEN")
      synced_item = build(:agenda_item, agenda: synced_agenda, kind: :event,
        name: "X", start_at: 1.hour.from_now, end_at: 2.hours.from_now)
      Thread.current[GoogleCalendar::Sync::SUPPRESS_KEY] = nil # default state
      expect(::Arcana).to receive(:invoke).with(user, :agenda_item, anything)
      synced_item.save!
    end

    it "still suppresses during BOOTSTRAP (thread-local key set)" do
      synced_agenda = create(:agenda, user: user, sync_token: nil)
      synced_item = build(:agenda_item, agenda: synced_agenda, kind: :event,
        name: "X", start_at: 1.hour.from_now, end_at: 2.hours.from_now)
      Thread.current[GoogleCalendar::Sync::SUPPRESS_KEY] = true
      begin
        expect(::Arcana).not_to receive(:invoke).with(user, :agenda_item, anything)
        synced_item.save!
      ensure
        Thread.current[GoogleCalendar::Sync::SUPPRESS_KEY] = nil
      end
    end

    it "the with_suppression(active: false) helper actually lets invocations through" do
      synced_agenda = create(:agenda, user: user, sync_token: "PRIOR_TOKEN")
      synced_item = build(:agenda_item, agenda: synced_agenda, kind: :event,
        name: "X", start_at: 1.hour.from_now, end_at: 2.hours.from_now)
      expect(::Arcana).to receive(:invoke).with(user, :agenda_item, anything)
      sync = GoogleCalendar::Sync.allocate
      sync.send(:with_suppression, active: false) { synced_item.save! }
      expect(Thread.current[GoogleCalendar::Sync::SUPPRESS_KEY]).to be_nil
    end
  end
end

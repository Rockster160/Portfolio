require "rails_helper"

RSpec.describe Arcana::Runes::Agenda, type: :service do
  let(:user) { create(:user) }
  let(:casting_stub) {
    Class.new {
      attr_reader :user, :ctx

      def initialize(user)
        @user = user
        @ctx = nil
      end
    }.new(user)
  }

  subject(:methods) { described_class.new(casting_stub) }

  describe "#find — soft lookup for voice/text inputs" do
    let!(:ours) { user.agendas.create!(name: "Ours 💕", parameterized_name: "ours") }
    let!(:tasks) { user.agendas.create!(name: "Tasks", parameterized_name: "tasks") }

    it "resolves by parameterized name, substring, any case, or exact name" do
      expect(methods.find("ours")).to eq(ours)
      expect(methods.find("our")).to eq(ours)
      expect(methods.find("OURS")).to eq(ours)
      expect(methods.find("Tasks")).to eq(tasks)
    end

    it "returns nil for blank/empty input" do
      expect(methods.find(nil)).to be_nil
      expect(methods.find("")).to be_nil
      expect(methods.find("   ")).to be_nil
    end

    it "returns nil when nothing matches" do
      expect(methods.find("zzzzznothing")).to be_nil
    end
  end

  describe "#search" do
    let(:other_user) { create(:user, phone: "5559876543") }
    let(:agenda) { create(:agenda, user: user) }
    let(:other_agenda) { create(:agenda, user: other_user) }
    let(:casting) { double("casting", user: user, ctx: {}) }
    let(:methods) { described_class.new(casting) }

    # Saving a schedule eagerly materializes every occurrence inside
    # AgendaSchedule::MATERIALIZE_WINDOW (an after_save hook). These examples are
    # about what SEARCH does with an occurrence that is still a phantom, so drop
    # the rows the save left behind and start from the state they describe.
    # Straight SQL rather than the association: `delete_all` on a has_many would
    # NULL out agenda_schedule_id and leave the rows in the table, still matching.
    def phantom_only(schedule)
      AgendaItem.where(agenda_schedule_id: schedule.id).delete_all
      schedule
    end

    it "scopes results to the calling user's agendas" do
      mine = create(
        :agenda_item, agenda: agenda, kind: :task, name: "Mine",
        start_at: 1.hour.ago, completed_at: nil
      )
      _theirs = create(
        :agenda_item, agenda: other_agenda, kind: :task, name: "Theirs",
        start_at: 1.hour.ago, completed_at: nil
      )

      results = methods.search("kind:task is:incomplete", nil, nil)
      expect(results.pluck(:agenda_id)).to all(eq(agenda.id))
      expect(results.pluck(:id)).to include(mine.id.to_s)
    end

    it "includes events on other calendars they were asked to, unless they said they can't go" do
      allow(AgendaInvitationNotifyWorker).to receive(:perform_async)
      at = 2.hours.from_now
      going = create(:agenda_item, agenda: other_agenda, kind: :event, name: "Game", start_at: at, end_at: at + 1.hour)
      declined = create(:agenda_item, agenda: other_agenda, kind: :event, name: "Gala", start_at: at, end_at: at + 1.hour)
      create(:agenda_item, agenda: other_agenda, kind: :event, name: "Theirs", start_at: at, end_at: at + 1.hour)
      going.invitations.create!(user: user, status: :accepted)
      declined.invitations.create!(user: user, status: :declined)

      expect(methods.search("is:upcoming", nil, nil).pluck(:id)).to eq([going.id.to_s])
    end

    it "materializes today's past-due phantoms so 'is:incomplete is:overdue' finds them" do
      # User timezone is America/Denver. Frozen time well past the schedule's
      # 14:00 local start time so occurrence_start_at < Time.current.
      Timecop.freeze(Time.utc(2026, 5, 14, 22, 0)) {
        schedule = phantom_only(create(
          :agenda_schedule, agenda: agenda, kind: :task,
          name: "Garbage Cans In", start_time: "14:00",
          recurrence: { "freq" => "daily" }, starts_on: Date.current - 1
        ))

        expect(schedule.agenda_items.count).to eq(0)

        results = methods.search("kind:task is:incomplete is:overdue", 50, "ASC")
        expect(results.pluck(:name)).to include("Garbage Cans In")
        expect(schedule.agenda_items.where(start_at: ..Time.current).count).to be >= 1
      }
    end

    it "does NOT materialize phantoms that haven't reached their start_at yet" do
      # 13:00 UTC = ~07:00 MDT — before the 14:00 MDT schedule time.
      Timecop.freeze(Time.utc(2026, 5, 14, 13, 0)) {
        schedule = phantom_only(create(
          :agenda_schedule, agenda: agenda, kind: :task,
          name: "Future Task", start_time: "14:00",
          recurrence: { "freq" => "daily" }, starts_on: Date.current
        ))

        methods.search("kind:task is:incomplete", 50, "ASC")
        expect(schedule.agenda_items.count).to eq(0)
      }
    end

    it "respects limit and order" do
      create(
        :agenda_item, agenda: agenda, kind: :task, name: "First",
        start_at: 3.hours.ago, completed_at: nil
      )
      create(
        :agenda_item, agenda: agenda, kind: :task, name: "Last",
        start_at: 1.hour.ago, completed_at: nil
      )

      asc = methods.search("kind:task is:incomplete", 50, "ASC")
      expect(asc.pluck(:name)).to eq(["First", "Last"])

      desc = methods.search("kind:task is:incomplete", 50, "DESC")
      expect(desc.pluck(:name)).to eq(["Last", "First"])

      limited = methods.search("kind:task is:incomplete", 1, "ASC")
      expect(limited.size).to eq(1)
    end

    it "includes future recurring phantoms when the query is upcoming-leaning" do
      Timecop.freeze(Time.utc(2026, 5, 14, 13, 0)) {
        schedule = phantom_only(create(
          :agenda_schedule, agenda: agenda, kind: :event,
          name: "Daily Standup", start_time: "14:00", duration_minutes: 30,
          recurrence: { "freq" => "daily" }, starts_on: Date.current
        ))

        results = methods.search("kind:event is:upcoming", 50, "ASC")
        hits = results.select { |h| h[:name] == "Daily Standup" }
        expect(hits.size).to be >= 1
        expect(hits.first[:phantom]).to be(true)
        # No DB row was materialized for the future phantom.
        expect(schedule.agenda_items.count).to eq(0)
      }
    end

    it "pushes the limit into SQL so it never serializes the whole table" do
      # Create more rows than the requested limit. The SQL LIMIT must cap how
      # many we pull from the DB — if a future refactor accidentally removes
      # `.limit(...)` and limits in-Ruby instead, this test fails.
      20.times do |i|
        create(
          :agenda_item, agenda: agenda, kind: :task,
          start_at: (i + 1).hours.from_now, completed_at: nil, name: "item-#{i}"
        )
      end

      queries = []
      callback = ->(_n, _s, _f, _id, payload) {
        next unless payload[:sql].to_s.include?('FROM "agenda_items"')
        next if payload[:name] == "SCHEMA"

        queries << payload
      }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        methods.search("kind:task is:incomplete", 5, "ASC")
      end

      # The main scope's SELECT is the one without an agenda_schedule_id filter
      # (that's the phantom-materialized-key SQL, which doesn't run here anyway).
      main = queries.find { |p| p[:sql].include?("ORDER BY") && p[:sql].exclude?("agenda_schedule_id") }
      expect(main).to be_present, "expected a SELECT against agenda_items"
      expect(main[:sql]).to include("LIMIT"), "expected SQL LIMIT clause in: #{main[:sql]}"
      expect(main[:type_casted_binds].last).to eq(5), "expected SQL LIMIT bound to 5"
    end

    describe "is:hidden / is:visible query tokens" do
      let(:hidden_schedule) do
        create(
          :agenda_schedule, agenda: agenda, kind: :task,
          name: "Stand Up", start_time: "09:00",
          recurrence: { "freq" => "daily" }, starts_on: Date.current
        )
      end

      before do
        create(
          :agenda_item, agenda: agenda, kind: :task, name: "Visible",
          start_at: 1.hour.ago, completed_at: nil
        )
        create(
          :agenda_item, agenda: agenda, kind: :task, name: "ByPattern",
          start_at: 1.hour.ago, completed_at: nil
        )
        hidden_schedule
        AgendaPreference.create!(
          user:                 user,
          hidden_schedule_ids:  [hidden_schedule.id],
          hidden_name_patterns: ["bypattern"],
        )
      end

      it "reads is:visible / is:not-hidden / is:hidden against the prefs, and nothing by default", :aggregate_failures do
        names = ->(query, limit = 50) { methods.search(query, limit, "ASC").map { |h| h[:name] } }

        expect(names.call("kind:task is:incomplete")).to include("Visible", "ByPattern")
        %w[is:visible is:not-hidden].each do |token|
          expect(names.call("kind:task is:incomplete #{token}")).to include("Visible")
          expect(names.call("kind:task is:incomplete #{token}")).not_to include("ByPattern")
        end
        expect(names.call("kind:task is:incomplete is:hidden")).to include("ByPattern")
        expect(names.call("kind:task is:incomplete is:hidden")).not_to include("Visible")
        # In SQL, so a hidden row ahead of the LIMIT doesn't eat it.
        expect(names.call("kind:task is:incomplete is:visible", 1)).to eq(["Visible"])
      end

      it "is:visible is a no-op when the user has no hide prefs at all" do
        AgendaPreference.find_by(user: user).update!(
          hidden_schedule_ids: [], hidden_name_patterns: [], hidden_item_ids: [], hidden_agenda_ids: [],
        )
        results = methods.search("kind:task is:incomplete is:visible", 50, "ASC")
        names = results.map { |h| h[:name] }
        expect(names).to include("Visible", "ByPattern")
      end
    end

    it "excludes cancelled (archived/deleted) items" do
      live = create(
        :agenda_item, agenda: agenda, kind: :event, name: "Live Meeting",
        start_at: 1.hour.from_now, end_at: 2.hours.from_now
      )
      create(
        :agenda_item, agenda: agenda, kind: :event, name: "Deleted Meeting",
        start_at: 1.hour.from_now, end_at: 2.hours.from_now, status: :cancelled,
        cancelled_at: Time.current
      )

      results = methods.search("kind:event is:upcoming is:visible", 100, "ASC")
      names = results.map { |h| h[:name] }
      expect(names).to include("Live Meeting")
      expect(names).not_to include("Deleted Meeting")
      expect(results.pluck(:id)).to include(live.id.to_s)
    end

    describe "#find_items" do
      it "excludes cancelled (archived/deleted) items" do
        create(
          :agenda_item, agenda: agenda, kind: :event, name: "Live Meeting",
          start_at: 1.hour.from_now, end_at: 2.hours.from_now
        )
        create(
          :agenda_item, agenda: agenda, kind: :event, name: "Deleted Meeting",
          start_at: 1.hour.from_now, end_at: 2.hours.from_now, status: :cancelled,
          cancelled_at: Time.current
        )

        results = methods.find_items(agenda, "kind:event is:upcoming", 100, "ASC")
        names = results.map { |h| h[:name] }
        expect(names).to include("Live Meeting")
        expect(names).not_to include("Deleted Meeting")
      end

      # Regression: materialize_overdue_phantoms_for_today! iterates with
      # `find_each`, so it must be handed a relation, not an Array of one agenda.
      it "materializes today's overdue phantoms for the scoped agenda" do
        Timecop.freeze(Time.utc(2026, 5, 14, 22, 0)) {
          schedule = phantom_only(create(
            :agenda_schedule, agenda: agenda, kind: :task,
            name: "Bins Out", start_time: "14:00",
            recurrence: { "freq" => "daily" }, starts_on: Date.current - 1
          ))

          results = methods.find_items(agenda, "kind:task is:incomplete is:overdue", 50, "ASC")
          expect(results.pluck(:name)).to include("Bins Out")
          expect(schedule.agenda_items.where(start_at: ..Time.current).count).to be >= 1
        }
      end
    end

    it "does NOT include phantoms when the query has no future-leaning is: token" do
      Timecop.freeze(Time.utc(2026, 5, 14, 13, 0)) {
        phantom_only(create(
          :agenda_schedule, agenda: agenda, kind: :task,
          name: "Phantomable", start_time: "14:00",
          recurrence: { "freq" => "daily" }, starts_on: Date.current
        ))

        # `kind:task` alone (no is:upcoming / is:today / is:recurring / is:phantom)
        # keeps the SQL-only behavior — phantoms remain hidden.
        results = methods.search("kind:task", 50, "ASC")
        expect(results.map { |h| h[:name] }).not_to include("Phantomable")
      }
    end
  end

  describe "schema entries" do
    # Each schema entry the agenda methods declare, as real Arcana the validator accepts.
    it "validates every Agenda / AgendaItem schema entry" do
      snippets = [
        <<~'ARCANA',
          items = Agenda.search("kind:task is:incomplete is:overdue" 25 "ASC")::Array
        ARCANA
        <<~'ARCANA',
          my_agenda = Agenda.find("Work")::Agenda
        ARCANA
        <<~'ARCANA',
          my_agenda = Agenda.find("Work")::Agenda
          today_items = my_agenda.items()::Array
        ARCANA
        <<~'ARCANA',
          task = Agenda.add_task("Work" "Standup" "2026-05-15T09:00")::AgendaItem
          meet = Agenda.add_event("Work" "Demo" "2026-05-15T10:00" "2026-05-15T11:00")::AgendaItem
        ARCANA
        <<~'ARCANA',
          items = Agenda.search("kind:task is:incomplete" 50 "ASC")::Array
          first = items.first()::AgendaItem
          done = first.complete()::Boolean
        ARCANA
        <<~'ARCANA',
          items = Agenda.search("kind:task" 50 "ASC")::Array
          first = items.first()::AgendaItem
          item_name = first.name()::String
          item_color = first.color()::String
          item_start = first.start_at()::Date
          done = first.completed?()::Boolean
          recurring = first.recurring?()::Boolean
          parent = first.agenda()::Hash
        ARCANA
        <<~'ARCANA',
          items = Agenda.search("kind:task" 50 "ASC")::Array
          target = items.first()::AgendaItem
          updated = target.update!({
            upd_name = AgendaItemData.name("New Name")::AgendaItemData
            upd_color = AgendaItemData.color("#ff0000")::AgendaItemData
          })::AgendaItem
          gone = updated.destroy()::Boolean
        ARCANA
        <<~'ARCANA',
          my_agenda = Agenda.find("Work")::Agenda
          agenda_id = my_agenda.id()::Numeric
          agenda_color = my_agenda.color()::String
          scheds = my_agenda.schedules()::Array
          renamed = my_agenda.update!({
            upd_name = AgendaData.name("Renamed")::AgendaData
          })::Agenda
        ARCANA
      ]

      snippets.each do |code|
        expect { ::Arcana::Validator.validate!(code) }.not_to raise_error, code
      end
    end
  end

  describe "updating from Arcana" do
    let(:agenda) { create(:agenda, user: user, name: "Work", color: "#aaaaaa") }
    let!(:item) {
      create(:agenda_item, agenda: agenda, kind: :task, name: "Old",
        notes: "old notes", color: "#cccccc", start_at: 1.hour.ago, completed_at: nil)
    }

    it "updates an AgendaItem via the content block syntax" do
      code = <<~ARCANA
        items = Agenda.search("kind:task is:incomplete" 50 "ASC")::Array
        target = items.first()::AgendaItem
        updated = target.update!({
          upd_name = AgendaItemData.name("Renamed")::AgendaItemData
          upd_notes = AgendaItemData.notes("Fresh notes")::AgendaItemData
          upd_color = AgendaItemData.color("#ff0000")::AgendaItemData
        })::AgendaItem
      ARCANA
      ::Arcana.cast(user, code)

      item.reload
      expect(item.name).to eq("Renamed")
      expect(item.notes).to eq("Fresh notes")
      expect(item.color).to eq("#ff0000")
    end

    it "updates an Agenda via the content block syntax" do
      code = <<~ARCANA
        my_agenda = Agenda.find("Work")::Agenda
        renamed = my_agenda.update!({
          upd_name = AgendaData.name("Renamed Work")::AgendaData
          upd_color = AgendaData.color("#00ff00")::AgendaData
        })::Agenda
      ARCANA
      ::Arcana.cast(user, code)

      agenda.reload
      expect(agenda.name).to eq("Renamed Work")
      expect(agenda.color).to eq("#00ff00")
    end
  end

  describe "add_task defaults" do
    let!(:agenda) { create(:agenda, user: user, name: "Inbox") }

    it "defaults to the next top of the hour when start_at is blank" do
      Time.use_zone("America/Denver") {
        travel_to(Time.zone.local(2026, 6, 8, 15, 4, 17)) do
          code = <<~'ARCANA'
            new_task = Agenda.add_task("Inbox" "Take out trash" "")::AgendaItem
          ARCANA
          ::Arcana.cast(user, code)

          item = agenda.agenda_items.find_by!(name: "Take out trash")
          expect(item.kind).to eq("task")
          expect(item.end_at).to be_nil
          expect(item.start_at).to eq(Time.zone.local(2026, 6, 8, 16, 0, 0))
        end
      }
    end

    it "honors an explicit start_at timestamp" do
      Time.use_zone("America/Denver") {
        travel_to(Time.zone.local(2026, 6, 8, 15, 4, 17)) do
          code = <<~'ARCANA'
            new_task = Agenda.add_task("Inbox" "Call mom" "2026-06-09T10:30")::AgendaItem
          ARCANA
          ::Arcana.cast(user, code)

          item = agenda.agenda_items.find_by!(name: "Call mom")
          expect(item.end_at).to be_nil
          expect(item.start_at).to eq(Time.zone.local(2026, 6, 9, 10, 30, 0))
        end
      }
    end
  end
end

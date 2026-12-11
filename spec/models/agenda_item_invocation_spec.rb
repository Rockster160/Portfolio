require "rails_helper"

RSpec.describe "AgendaItem Arcana invocation reach" do
  # Who an agenda item's Arcana invocation reaches, and what it tells them.
  # `AgendaItem#user` is whoever OWNS the calendar, which is a different
  # question from whose day the event is on: a calendar shared IN is part of
  # the recipient's day too, so their spells have to hear about it.
  describe "reach" do
    let(:owner)  { create(:user, username: "Alchemibluum") }
    let(:sharer) { create(:user, username: "Rockster160") }
    let(:agenda) { create(:agenda, user: owner) }

    # [user, serialized payload] for every :agenda_item invocation raised in the
    # block.
    #
    # SNAPSHOTTED at the moment of the call, on purpose. An Arcana invocation's payload is
    # the AR record itself (`with_arcana_attrs` stashes the extra attrs on it and
    # hands back `self`), so all the fires in one fan-out share one object and only
    # the last one's attrs survive the loop. That's fine where it matters —
    # Spell#match_run runs `::Arcana.cast` INLINE, so each viewer's spells have
    # finished before the next viewer's attrs are written — but it means a test
    # holding the object and reading it afterwards is reading the wrong fire.
    def agenda_invocations
      calls = []
      allow(::Arcana).to receive(:invoke) { |user, scope, payload|
        calls << [user, payload.serialize(use_global_id: false)] if scope == :agenda_item
      }
      yield
      calls
    end

    def create_item!
      create(
        :agenda_item, agenda: agenda, kind: "event",
        name: "Games @ lucky ones", start_at: 1.hour.from_now, end_at: 2.hours.from_now
      )
    end

    describe "a calendar shared in" do
      before { AgendaShare.create!(agenda: agenda, user: sharer) }

      it "reaches both the owner and the person it's shared with, on create, update and destroy" do
        item = nil
        created = agenda_invocations { item = create_item! }
        updated = agenda_invocations { item.update!(name: "Games, moved") }
        destroyed = agenda_invocations { item.destroy! }

        [created, updated, destroyed].each do |fired|
          expect(fired.map(&:first)).to contain_exactly(owner, sharer)
        end
      end

      # The payload an attunement matches against is `serialize` — which merges the
      # cast attrs in — NOT `arcana_serialize`, which never reaches matching.
      # Carrying `mine`/`owner` lets a spell skip one person's calendar without
      # knowing the slug of every calendar they own.
      it "tells each recipient whose calendar it is, and an attunement can filter on it", :aggregate_failures do
        fired = agenda_invocations { create_item! }
        ours = fired.find { |u, _| u == owner }.last
        theirs = fired.find { |u, _| u == sharer }.last

        expect(ours[:mine]).to be(true)
        expect(theirs[:mine]).to be(false)
        expect([ours[:owner], theirs[:owner]]).to all(eq("Alchemibluum"))
        expect(theirs[:owner_id]).to eq(owner.id)
        expect(theirs[:action]).to eq(:created)
        expect(theirs[:agenda_slug]).to eq(agenda.parameterized_name)

        matches = ->(attunement, payload) {
          Arcana::AttunementMatch.call(attunement, "agenda_item", payload, serialized: payload)
        }
        expect(matches.call("agenda_item:mine:true", ours)).to be(true)
        expect(matches.call("agenda_item:mine:true", theirs)).to be(false)
        expect(matches.call("agenda_item:mine:false", theirs)).to be(true)
        expect(matches.call("agenda_item:owner:Alchemibluum", theirs)).to be(true)
        expect(matches.call("agenda_item:owner:Someone-Else", theirs)).to be(false)
        # An unfiltered attunement keeps matching every agenda the person can see.
        expect(matches.call("agenda_item:action:created", ours)).to be(true)
        expect(matches.call("agenda_item:action:created", theirs)).to be(true)
      end
    end

    describe "a calendar shared with nobody" do
      it "fires once, for the owner" do
        fired = agenda_invocations { create_item! }

        expect(fired.map(&:first)).to eq([owner])
      end
    end

    # A recurring thing on a partner's calendar is on the day exactly as much as a
    # one-off is, so the series had no business being the half that stayed
    # invisible. Same reach, same spelling — an attunement shouldn't have to check
    # which scope it's on to know what `mine` means.
    describe "a recurring series" do
      before { AgendaShare.create!(agenda: agenda, user: sharer) }

      def schedule_invocations
        calls = []
        allow(::Arcana).to receive(:invoke) { |user, scope, payload|
          calls << [user, payload.serialize(use_global_id: false)] if scope == :agenda_schedule
        }
        yield
        calls
      end

      def create_schedule!
        create(
          :agenda_schedule, agenda: agenda, kind: "event", duration_minutes: 60,
          name: "Yoga", start_time: "09:25", recurrence: { "freq" => "daily" }
        )
      end

      it "reaches both, saying whose calendar it is in the same words an item does" do
        fired  = schedule_invocations { create_schedule! }
        ours   = fired.find { |u, _| u == owner }.last
        theirs = fired.find { |u, _| u == sharer }.last

        expect(fired.map(&:first)).to contain_exactly(owner, sharer)
        expect(ours[:mine]).to be(true)
        expect(theirs[:mine]).to be(false)
        expect(theirs[:owner]).to eq("Alchemibluum")
        expect(theirs[:owner_id]).to eq(owner.id)
      end
    end

    # Suppressed mid-sync so a backfill doesn't storm; fanning out must not have
    # quietly turned that back on, times two.
    it "stays silent during a Google sync" do
      AgendaShare.create!(agenda: agenda, user: sharer)

      fired = agenda_invocations {
        Thread.current[::GoogleCalendar::Sync::SUPPRESS_KEY] = true
        begin
          create_item!
        ensure
          Thread.current[::GoogleCalendar::Sync::SUPPRESS_KEY] = nil
        end
      }

      expect(fired).to be_empty
    end
  end

  describe "kind" do
    let(:user) { create(:user) }
    let(:agenda) { create(:agenda, user: user) }

    describe "AgendaItem#parsed_invocation" do
      it "parses the expression into scope and data with an agenda_item tieback", :aggregate_failures do
        invocation = ->(name, expression) {
          create(:agenda_item, agenda: agenda, kind: "invocation",
            name: name, invocation_expression: expression, start_at: 1.hour.from_now)
        }

        item = invocation.call("Morning routine", "goodMorning")
        scope, data = item.parsed_invocation
        expect(scope).to eq("goodMorning")
        expect(data[:agenda_item]).to include(id: item.id, agenda_id: agenda.id, name: "Morning routine")

        scope, data = invocation.call("Quiet alert", "notify:tone:soft").parsed_invocation
        expect(scope).to eq("notify")
        expect(data[:tone]).to eq("soft")
        expect(data[:agenda_item]).to be_present

        scope, data = invocation.call("Spaced key", 'alert:"my key":value').parsed_invocation
        expect(scope).to eq("alert")
        expect(data[:"my key"]).to eq("value")

        expect(invocation.call("Empty invocation", nil).parsed_invocation).to eq([nil, {}])
        task = create(:agenda_item, agenda: agenda, kind: "task", name: "Walk dog", start_at: 1.hour.from_now)
        expect(task.parsed_invocation).to eq([nil, {}])
      end

      it "non-event invocations have nil end_at when generated from a schedule" do
        sched = create(:agenda_schedule, agenda: agenda, kind: "invocation",
          name: "Morning ping", invocation_expression: "ping",
          recurrence: { "freq" => "daily" }, starts_on: Date.current)
        # 7 days are auto-materialized for invocation schedules; query beyond the
        # window to exercise the phantom path.
        phantom = sched.phantom_for(Date.current + 30)
        expect(phantom.end_at).to be_nil
        expect(phantom.invocation_expression).to eq("ping")
      end
    end

    describe "AgendaSchedule#materialize_upcoming!" do
      it "materializes occurrences that fall inside the forward window" do
        sched = nil
        start_time = 1.hour.from_now.strftime("%H:%M")
        expect {
          sched = create(:agenda_schedule, agenda: agenda, kind: "invocation",
            name: "Morning ping", invocation_expression: "morning_ping",
            start_time: start_time,
            recurrence: { "freq" => "daily" }, starts_on: Date.current)
        }.to change { AgendaItem.where(kind: :invocation).count }.by_at_least(1)
        expect(sched.agenda_items.pluck(:invocation_expression).uniq).to eq(["morning_ping"])
      end

      it "does NOT pre-materialize occurrences whose first match is beyond the window" do
        # Push starts_on past the window so no matching date lands inside it.
        expect {
          create(:agenda_schedule, agenda: agenda, kind: "invocation",
            name: "Late ping", invocation_expression: "late_ping",
            start_time: "08:00",
            recurrence: { "freq" => "daily" }, starts_on: Date.current + 7)
        }.not_to change { AgendaItem.where(kind: :invocation).count }
      end

      # How MANY occurrences land depends on where `now` sits inside
      # MATERIALIZE_WINDOW, so these pin the SHAPE of each one instead. (The
      # earlier version derived start_time from `1.hour.from_now` in the Rails
      # zone and handed the bare "%H:%M" to a schedule that reads it as LOCAL
      # time, so it silently drifted by a day once UTC crossed midnight.)
      it "materializes event schedules forward with end_at derived from duration" do
        travel_to(Time.utc(2026, 5, 14, 18, 0)) {
          sched = create(:agenda_schedule, agenda: agenda, kind: "event",
            name: "Tech Stand-Up", duration_minutes: 30,
            start_time: "14:00",
            recurrence: { "freq" => "daily" }, starts_on: Date.current)

          items = sched.agenda_items.where(kind: :event).to_a
          expect(items).not_to be_empty
          items.each { |item|
            expect(item.end_at).to be_within(1.second).of(item.start_at + 30.minutes)
          }
        }
      end

      it "materializes task schedules forward with nil end_at" do
        travel_to(Time.utc(2026, 5, 14, 18, 0)) {
          sched = create(:agenda_schedule, agenda: agenda, kind: "task",
            name: "Stretch", start_time: "14:00",
            recurrence: { "freq" => "daily" }, starts_on: Date.current)

          items = sched.agenda_items.where(kind: :task).to_a
          expect(items).not_to be_empty
          expect(items.map(&:end_at)).to all(be_nil)
        }
      end

      it "leaves out-of-window event/task occurrences as phantoms" do
        expect {
          create(:agenda_schedule, agenda: agenda, kind: "event",
            name: "Far event", duration_minutes: 30,
            start_time: "08:00",
            recurrence: { "freq" => "daily" }, starts_on: Date.current + 7)
        }.not_to change(AgendaItem, :count)
      end
    end

    describe "FireDueAgendaInvocationsWorker" do
      it "fires due invocation items and stamps fired_at WITHOUT touching completed_at" do
        item = create(:agenda_item, agenda: agenda, kind: "invocation",
          name: "Ping reminder", invocation_expression: "ping",
          start_at: 5.minutes.ago, completed_at: nil)
        expect(::Arcana).to receive(:invoke).with(user, "ping", hash_including(agenda_item: include(id: item.id)),
          auth: :agenda, auth_id: item.id)
        FireDueAgendaInvocationsWorker.new.perform
        expect(item.reload.fired_at).to be_present
        expect(item.completed_at).to be_nil
      end

      it "skips one already fired, one still ahead, and one already completed" do
        [
          { start_at: 5.minutes.ago, fired_at: 4.minutes.ago },
          { start_at: 1.hour.from_now },
          { start_at: 5.minutes.ago, completed_at: 1.minute.ago },
        ].each do |attrs|
          create(:agenda_item, agenda: agenda, kind: "invocation", name: "Ping", invocation_expression: "ping", **attrs)
        end
        expect(::Arcana).not_to receive(:invoke)
        FireDueAgendaInvocationsWorker.new.perform
      end

      it "routes `command:` invocations through Incantation instead of Arcana" do
        item = create(:agenda_item, agenda: agenda, kind: "invocation",
          name: "Wash Dishes Reminder",
          invocation_expression: 'command:"Remind me to wash dishes"',
          start_at: 5.minutes.ago, completed_at: nil)
        expect(::Incantation).to receive(:speak).with(user, "Remind me to wash dishes")
        expect(::Arcana).not_to receive(:invoke)
        FireDueAgendaInvocationsWorker.new.perform
        expect(item.reload.fired_at).to be_present
        expect(item.completed_at).to be_nil
      end

      it "reads the command words unquoted, and keeps quotes nested inside them" do
        create(:agenda_item, agenda: agenda, kind: "invocation", name: "Reminder",
          invocation_expression: "command:Remind me to take out trash", start_at: 5.minutes.ago)
        create(:agenda_item, agenda: agenda, kind: "invocation", name: "Plants Reminder",
          invocation_expression: 'command:Remind me to "add water to plants"', start_at: 5.minutes.ago)
        expect(::Incantation).to receive(:speak).with(user, "Remind me to take out trash")
        expect(::Incantation).to receive(:speak).with(user, 'Remind me to "add water to plants"')
        FireDueAgendaInvocationsWorker.new.perform
      end
    end
  end
end

require "rails_helper"

# Familiar putting things on, and moving things between, calendars.
RSpec.describe "Familiar agenda talents" do
  let(:user) { create(:user) }

  before { allow(AgendaTravelChainSyncWorker).to receive(:perform_async) }

  def ctx = Familiar::TalentContext.new(user)

  describe "the talents" do
    # User#ensure_default_agenda makes this one on save, so it is genuinely the
    # oldest — which is exactly the situation the default-calendar setting exists
    # to override, since a personal calendar always predates a shared one.
    let(:personal)  { user.agendas.order(:id).first }
    let!(:ours)     { create(:agenda, user: user, name: "Ours 💕") }
    let(:at)        { Time.current.tomorrow.change(hour: 13) }

    def run(talent_name, payload)
      talent   = Familiar::Talents[talent_name]
      confirm  = talent[:confirm].call(payload, ctx)
      resolved = payload.merge(confirm[:resolved] || {})
      # Where Turn#resolve asks it, and the only place it is asked.
      talent[:guard]&.call(resolved, ctx)
      # A call of its own, the way Familiar::Talents.dispatch runs it, so a dispel has it.
      result = Interaction.start(user, source: :familiar) { talent[:execute].call(resolved, ctx) }
      [result, confirm]
    end

    def costco_on(agenda)
      agenda.agenda_items.create!(name: "Costco Run", start_at: at, end_at: at + 30.minutes, kind: :event, status: :confirmed)
    end

    describe "edit_agenda_item moving between calendars" do
      it "moves the existing item instead of leaving a second one behind, shows it on the row, and dispels", :aggregate_failures do
        item = costco_on(personal)
        talent = Familiar::Talents[:edit_agenda_item]
        confirm = talent[:confirm].call({ item: "Costco Run", calendar: "Ours" }, ctx)
        row = talent[:label].call({ item: "Costco Run" }.merge(confirm[:resolved]), ctx)
        expect(row[:sub]).to include("#{personal.name} → Ours 💕")

        run(:edit_agenda_item, { item: "Costco Run", calendar: "Ours" })

        expect(item.reload.agenda_id).to eq(ours.id)
        expect(AgendaItem.where(name: "Costco Run").count).to eq(1)

        Dispel.call(user)

        expect(item.reload.agenda_id).to eq(personal.id)
      end

      it "refuses a calendar name that matches nothing rather than picking one" do
        costco_on(personal)

        expect {
          run(:edit_agenda_item, { item: "Costco Run", calendar: "Nonexistent Calendar" })
        }.to raise_error(/no calendar named/)
      end

      # Writing the same id back would still be an executed edit, so the next
      # turn could claim the move again.
      it "refuses a move to the calendar it is already on" do
        costco_on(ours)

        expect {
          run(:edit_agenda_item, { item: "Costco Run", calendar: "Ours" })
        }.to raise_error(/already on Ours/)
      end

      # ...and only when the move was the whole request. The confirm row is what
      # the next turn reads back, so the no-op move stays off it.
      it "still makes the other edit when the calendar clause changes nothing, without claiming a move" do
        item    = costco_on(ours)
        payload = { item: "Costco Run", calendar: "Ours", title: "Costco Trip" }

        expect(Familiar::Talents[:edit_agenda_item][:confirm].call(payload, ctx)[:resolved]).not_to include(:agenda_id, :agenda_from)

        run(:edit_agenda_item, payload)

        expect(item.reload).to have_attributes(name: "Costco Trip", agenda_id: ours.id)
      end

      it "still edits an item on a calendar shared to the person for editing" do
        partner = create(:user)
        shared  = create(:agenda, user: partner, name: "Theirs")
        shared.agenda_shares.create!(user: user, permission: :editor)
        item = shared.agenda_items.create!(name: "Costco Run", start_at: at, end_at: at + 30.minutes, kind: :event, status: :confirmed)

        run(:edit_agenda_item, { item: "Costco Run", title: "Costco Trip" })

        expect(item.reload.name).to eq("Costco Trip")
      end
    end

    # The same-name rule's intent is the soonest, not the oldest row.
    describe "two of the same name on different dates" do
      def shower_at(when_at)
        personal.agenda_items.create!(
          name: "Shower", start_at: when_at, end_at: when_at + 30.minutes,
          kind: :event, status: :confirmed,
        )
      end

      it "edits the soonest one rather than the oldest row" do
        old  = shower_at(4.months.ago)
        soon = shower_at(2.hours.from_now)

        run(:edit_agenda_item, { item: "Shower", title: "Shower and stretch" })

        expect(soon.reload.name).to eq("Shower and stretch")
        expect(old.reload.name).to eq("Shower")
      end

      # One that already happened is still reachable when it is all there is -
      # and then it is the most recent of them, not the first ever.
      it "falls back to the most recent past one when nothing is coming" do
        long_ago = shower_at(4.months.ago)
        recent   = shower_at(2.days.ago)

        run(:edit_agenda_item, { item: "Shower", title: "Shower and stretch" })

        expect(recent.reload.name).to eq("Shower and stretch")
        expect(long_ago.reload.name).to eq("Shower")
      end
    end

    describe "converting between a task and an event" do
      def task_on(agenda, name: "Help Richard")
        agenda.agenda_items.create!(name: name, start_at: at, kind: :task, status: :confirmed)
      end

      it "makes a to-do into an event of the length they asked for, shows it, and dispels both kind and span", :aggregate_failures do
        item    = task_on(personal)
        talent  = Familiar::Talents[:edit_agenda_item]
        payload = { item: "Help Richard", kind: :event, duration: 180 }
        resolved = payload.merge(talent[:confirm].call(payload, ctx)[:resolved])
        expect(talent[:label].call(resolved, ctx)[:sub]).to include("task → event")

        run(:edit_agenda_item, payload)

        expect(item.reload).to be_event
        expect(item.end_at).to eq(item.start_at + 180.minutes)

        Dispel.call(user)

        expect(item.reload).to be_task
        expect(item.end_at).to be_nil
      end

      it "gives a conversion with no length the same 30 minutes a new event gets" do
        item = task_on(personal)

        run(:edit_agenda_item, { item: "Help Richard", kind: :event })

        expect(item.reload.end_at).to eq(item.start_at + 30.minutes)
      end

      it "drops the span when an event becomes a to-do" do
        item = costco_on(personal)

        run(:edit_agenda_item, { item: "Costco Run", kind: :task })

        expect(item.reload).to be_task
        expect(item.end_at).to be_nil
      end

      it "leaves an ordinary edit's kind alone" do
        item = task_on(personal)

        run(:edit_agenda_item, { item: "Help Richard", title: "Help Rich" })

        expect(item.reload).to be_task
        expect(item.end_at).to be_nil
      end

      it "refuses to reshape an agenda invocation, which fires an automation" do
        personal.agenda_items.create!(name: "Porch Light", start_at: at, kind: :invocation, status: :confirmed)

        expect {
          run(:edit_agenda_item, { item: "Porch Light", kind: :event })
        }.to raise_error(/can't be converted/)
      end
    end

    # The checklist row prefixes itself with what tapping it will do, and calling
    # a to-do an "Event" is wrong in the one word that says whether the thing
    # occupies a span of the day. `kind` in `resolved` is what the row BECOMES,
    # which is what it already is unless the edit is a conversion.
    describe "telling the row whether it's a task or an event" do
      def task_on(agenda)
        agenda.agenda_items.create!(name: "Shower", start_at: at, kind: :task, status: :confirmed)
      end

      it "resolves the kind of the item being edited" do
        task_on(personal)
        costco_on(personal)

        _, task_confirm  = run(:edit_agenda_item, { item: "Shower", title: "Long shower" })
        _, event_confirm = run(:edit_agenda_item, { item: "Costco Run", title: "Costco Trip" })

        expect(task_confirm[:resolved][:kind]).to eq("task")
        expect(event_confirm[:resolved][:kind]).to eq("event")
      end
    end

    # Level 2: it goes on the calendar the moment the familiar proposes it, as a
    # pre-checked row that unchecks back off.
    describe "an add landing on its own" do
      let!(:convo) {
        user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current)
      }

      before { allow(MonitorChannel).to receive(:broadcast_to) }

      def propose!(title)
        msg = convo.messages.create!(
          user: user, direction: :inbound, state: :delivered, body: "ok", delivered_at: Time.current,
        )
        Familiar::ProposalBuilder.create(
          user:    user,
          message: msg,
          markers: [{ talent_name: :add_agenda_item, payload: { title: title, at: at.iso8601, kind: "task" } }],
        )
      end

      it "is on the calendar without a tap, as a ticked row that unticking cancels" do
        result = nil
        expect { result = propose!("Shower") }.to change { AgendaItem.where(name: "Shower").count }.by(1)

        action = result[:action]
        row    = action.buttons.first
        expect(row["status"]).to eq("executed")
        expect(row["dispellable"]).to be(true)

        Familiar::ProposalExecutor.dispel!(action.id, row["id"])

        expect(AgendaItem.find_by(name: "Shower")).to be_cancelled
      end

      it "puts an edit back the way it was" do
        item = personal.agenda_items.create!(
          name: "Costco Run", start_at: at, end_at: at + 30.minutes, kind: :event, status: :confirmed,
        )
        msg = convo.messages.create!(
          user: user, direction: :inbound, state: :delivered, body: "ok", delivered_at: Time.current,
        )
        result = Familiar::ProposalBuilder.create(
          user:    user,
          message: msg,
          markers: [{ talent_name: :edit_agenda_item, payload: { item: "Costco Run", title: "Costco Trip" } }],
        )
        expect(item.reload.name).to eq("Costco Trip")

        action = result[:action]
        Familiar::ProposalExecutor.dispel!(action.id, action.buttons.first["id"])

        expect(item.reload.name).to eq("Costco Run")
      end
    end

    # "No need to be early" is an answer, not a missing argument, and 0 is
    # `present?` - which is why nothing here reads `.presence`.
    describe "how early to be" do
      def early_of(name)
        AgendaItem.find_by(name: name).arrive_early_minutes
      end

      it "is five by default, with or without a place, and takes a named number including nought" do
        [
          [{ title: "Eye Follow Up", at: at }, 5],
          [{ title: "Coffee", at: at, location: "Lucky Ones" }, 5],
          [{ title: "Dentist", at: at, arrive_early: 10 }, 10],
          [{ title: "Walk", at: at, arrive_early: 0 }, 0],
        ].each { |payload, expected|
          run(:add_agenda_item, payload)
          expect(early_of(payload[:title])).to eq(expected), payload.inspect
        }
      end

      it "carries the default onto a series rather than zeroing it" do
        run(:add_agenda_item, { title: "Standup", at: at, repeat: "weekdays" })

        expect(AgendaSchedule.find_by(name: "Standup").arrive_early_minutes).to eq(5)
      end

      # No location, no drive time, nothing to work back through - and none of
      # that matters.
      it "sets it on an item that has no drive time at all" do
        item = personal.agenda_items.create!(
          name: "Eye Follow Up", start_at: at, end_at: at + 30.minutes, kind: :event, status: :confirmed
        )

        expect {
          run(:edit_agenda_item, { item: "Eye Follow Up", arrive_early: 10 })
        }.not_to raise_error

        expect(item.reload.arrive_early_minutes).to eq(10)
      end

      it "changes it on the whole rule when they asked for the series" do
        schedule = personal.agenda_schedules.create!(
          name: "Standup", kind: :event, duration_minutes: 15,
          starts_on: Date.current, start_time: "09:00",
          recurrence: { "freq" => "weekly", "by_day" => ["mon"] }, arrive_early_minutes: 5
        )

        run(:edit_agenda_item, { item: "Standup", arrive_early: 20, series: "true" })

        expect(schedule.reload.arrive_early_minutes).to eq(20)
      end
    end

    describe "how they get there" do
      it "is the car unless they said, and takes the choice they named on an add" do
        run(:add_agenda_item, { title: "Dinner", at: at, location: "Lucky Ones" })
        run(:add_agenda_item, { title: "Gym", at: at, location: "Golds Gym", travel_by: :bike })
        run(:add_agenda_item, { title: "Standup", at: at, repeat: "weekdays", travel_by: :walk })

        expect(AgendaItem.find_by(name: "Dinner").travel_by).to eq("car")
        expect(AgendaItem.find_by(name: "Gym").travel_by).to eq("bike")
        expect(AgendaSchedule.find_by(name: "Standup").travel_by).to eq("walk")
      end

      it "changes it on the row and reads the change back" do
        item = personal.agenda_items.create!(
          name:     "Plunge",
          start_at: at,
          end_at:   at + 30.minutes,
          kind:     :event,
          location: "Cold Plunge",
          status:   :confirmed,
        )

        result, = run(:edit_agenda_item, { item: "Plunge", travel_by: :walk })

        expect(item.reload.travel_by).to eq("walk")
        expect(Familiar::Talents[:edit_agenda_item][:receipt].call(result, ctx)).to eq("Plunge - walking ✓")
      end

      it "changes it on the whole rule when they asked for the series" do
        schedule = personal.agenda_schedules.create!(
          name:                 "Standup",
          kind:                 :event,
          duration_minutes:     15,
          starts_on:            Date.current,
          start_time:           "09:00",
          location:             "Office",
          recurrence:           { "freq" => "weekly", "by_day" => ["mon"] },
          arrive_early_minutes: 5,
        )

        run(:edit_agenda_item, { item: "Standup", travel_by: :none, series: "true" })

        expect(schedule.reload.travel_by).to eq("none")
      end

      it "shows the choice wherever the item is read back" do
        item = personal.agenda_items.create!(
          name:      "Plunge",
          start_at:  at,
          end_at:    at + 30.minutes,
          kind:      :event,
          location:  "Cold Plunge",
          travel_by: "bike",
          status:    :confirmed,
        )

        expect(Familiar::AgendaSearch.row(item, user)).to include("by bike")
      end
    end

    describe "add_agenda_item when the thing already exists" do
      it "points at edit_agenda_item when the same item is on another calendar, and not for an unrelated one" do
        costco_on(personal)
        personal.agenda_items.create!(name: "Dentist", start_at: at, end_at: at + 30.minutes, kind: :event, status: :confirmed)
        talent = Familiar::Talents[:add_agenda_item]

        expect(talent[:confirm].call({ title: "Costco Run", at: at, calendar: "Ours" }, ctx)[:summary]).to include("edit_agenda_item")
        expect(talent[:confirm].call({ title: "Lunch", at: at }, ctx)[:summary]).not_to include("edit_agenda_item")
      end

      it "still adds, since two real errands can collide" do
        costco_on(personal)

        run(:add_agenda_item, { title: "Costco Run", at: at, calendar: "Ours" })

        expect(AgendaItem.where(name: "Costco Run").count).to eq(2)
      end
    end

    # The note above is the right answer for a NEAR miss; the exact one is
    # refused, because being told about it was not enough.
    describe "adding the row that is already there" do
      it "refuses instead of making a second copy, whatever the capitalization" do
        costco_on(personal)

        expect { run(:add_agenda_item, { title: "Costco Run", at: at }) }.to raise_error(/already on.*edit_agenda_item|edit_agenda_item.*already on/m)
        expect { run(:add_agenda_item, { title: "costco run", at: at }) }.to raise_error(/already on/)

        expect(AgendaItem.where(name: "Costco Run").count).to eq(1)
      end

      # Scoped to the calendar, because "put it on Ours as well" is a real ask.
      # A cancelled row is a tombstone, and a repeat writes a rule, not a row.
      it "lets it through at another time, on another calendar, over a cancelled row, or as a series" do
        costco_on(personal)
        costco_on(personal).update!(status: :cancelled, start_at: at + 2.hours, end_at: at + 150.minutes)

        run(:add_agenda_item, { title: "Costco Run", at: at + 1.hour })
        run(:add_agenda_item, { title: "Costco Run", at: at, calendar: "Ours" })
        run(:add_agenda_item, { title: "Costco Run", at: at + 2.hours })
        run(:add_agenda_item, { title: "Costco Run", at: at, repeat: "weekly:monday" })

        expect(AgendaItem.where(name: "Costco Run", status: :confirmed, agenda_schedule_id: nil).count).to eq(4)
        expect(AgendaSchedule.where(name: "Costco Run").count).to eq(1)
      end

      # Familiar::AgendaDuplicate decides what counts as the same name.
      it "treats names differing only by emoji, case or punctuation as one, and nothing else", :aggregate_failures do
        costco_on(personal).update!(name: "Momma Lisa B Day Plans 🎂")
        same = ->(name, when_at = at, agenda = personal) { Familiar::AgendaDuplicate.existing(agenda.id, name, when_at) }

        expect(same.call("Momma Lisa B Day Plans")).to be_present
        expect(same.call("momma lisa b-day plans!")).to be_present
        expect(same.call("Yuletide Market")).to be_nil
        expect(same.call("Momma Lisa B Day Plans", at + 1.hour)).to be_nil
        expect(same.call("Momma Lisa B Day Plans", at, ours)).to be_nil
        expect(same.call("🎂")).to be_nil
      end
    end

    # `hint_date` given the date it is moving TO would narrow the lookup to a
    # day the item is not on yet; the fallback is a second pass with one filter
    # fewer, so a hint that DOES match still decides.
    describe "a date hint that matches nothing" do
      it "still finds and moves the item the hint was meant to tell apart" do
        item  = costco_on(personal)
        moved = at + 5.days

        expect(ctx.resolve_agenda_item("Costco Run", hint_date: moved.to_date.to_s)&.id).to eq(item.id)
        expect {
          run(:edit_agenda_item, { item: "Costco Run", hint_date: moved.to_date.to_s, at: moved })
        }.not_to raise_error

        expect(item.reload.start_at).to be_within(1.minute).of(moved)
      end

      it "leaves a hint that matches doing its job" do
        early = costco_on(personal)
        late  = personal.agenda_items.create!(
          name: "Costco Run", start_at: at + 5.days, end_at: at + 5.days + 30.minutes,
          kind: :event, status: :confirmed
        )

        expect(ctx.resolve_agenda_item("Costco Run", hint_date: late.start_at.to_date.to_s)&.id).to eq(late.id)
        expect(ctx.resolve_agenda_item("Costco Run", hint_date: early.start_at.to_date.to_s)&.id).to eq(early.id)
      end
    end

    describe "a repeating item" do
      # Pinned to a Monday morning, which is what the weekly rules below need in
      # order to have materialized anything.
      around { |example| travel_to(Time.utc(2026, 8, 24, 15, 0)) { example.run } }

      def dinner!(on: personal, day: "mon")
        AgendaSchedule.create!(
          agenda: on, name: "Kevin's meal & pilaf", kind: :event, duration_minutes: 60,
          starts_on: Date.current, start_time: "18:00",
          recurrence: { "freq" => "weekly", "by_day" => [day] }
        )
      end

      it "moves the rule, and the occurrences it had already made, when asked for the series" do
        schedule = dinner!
        expect(schedule.reload.agenda_items.count).to be_positive

        run(:edit_agenda_item, { item: "Kevin's meal", calendar: "Ours", series: "true" })

        expect(schedule.reload.agenda_id).to eq(ours.id)
        expect(schedule.agenda_items.pluck(:agenda_id).uniq).to eq([ours.id])
      end

      # An occurrence past MATERIALIZE_WINDOW has no row yet; editing it must
      # still change only THAT date. The person cannot see which dates have rows.
      describe "a date that hasn't been written down yet" do
        # A Friday series, asked about on the Monday the block is pinned to:
        # four days out, so nothing has been materialized for it.
        let!(:friday) { dinner!(day: "fri") }

        # The new row is an exception to its rule, and the original date comes
        # off the rule, or the evening would show up twice.
        it "changes THAT DATE as an exception and leaves the rule alone", :aggregate_failures do
          expect(friday.agenda_items).to be_empty

          run(:edit_agenda_item, { item: "Kevin's meal", calendar: "Ours" })

          made = AgendaItem.find_by(agenda_schedule_id: friday.id)
          expect(friday.reload.agenda_id).to eq(personal.id)
          expect(AgendaItem.where(agenda_schedule_id: friday.id).pluck(:agenda_id)).to eq([ours.id])
          expect(made.detached_at).to be_present
          expect(made.original_start_at).to be_present
          skipped = made.original_start_at.in_time_zone(user.timezone).to_date.iso8601
          expect(friday.recurrence["excluded_dates"]).to include(skipped)
        end

        it "still moves every one of them when they ask for the series" do
          run(:edit_agenda_item, { item: "Kevin's meal", calendar: "Ours", series: "true" })

          expect(friday.reload.agenda_id).to eq(ours.id)
        end

        # Dispelling has to put it back in the cycle. Rewinding the FIELDS would
        # leave a detached row holding the rule's own values beside an excluded
        # date — invisible, and skipped by the next change to the series.
        it "goes back on its normal schedule when dispelled" do
          run(:edit_agenda_item, { item: "Kevin's meal", calendar: "Ours" })
          made = AgendaItem.find_by(agenda_schedule_id: friday.id)

          Dispel.call(user)

          expect(AgendaItem.exists?(made.id)).to be(false)
          expect(friday.reload.recurrence["excluded_dates"].to_a).to be_empty
        end
      end

      it "still changes just the one occurrence when they didn't ask for the series" do
        schedule = dinner!
        item = schedule.reload.agenda_items.first

        run(:edit_agenda_item, { item: "Kevin's meal", calendar: "Ours" })

        expect(item.reload.agenda_id).to eq(ours.id)
        expect(schedule.reload.agenda_id).to eq(personal.id)
      end

      # On a one-off there is no rule, so `series` is redundant rather than wrong.
      it "just moves a one-off when they ask for the series of something that doesn't repeat" do
        item = costco_on(personal)

        run(:edit_agenda_item, { item: "Costco Run", calendar: "Ours", series: "true" })

        expect(item.reload.agenda_id).to eq(ours.id)
      end

      # Calling off a series ends it at the occurrence they named, the way
      # deleting "this and following" does in the app, and the receipt says so
      # rather than "updated".
      it "ends a series at the occurrence it names", :aggregate_failures do
        schedule = dinner!
        tonight  = schedule.reload.agenda_items.order(:start_at).first

        result, = run(:edit_agenda_item, { item: "Kevin's meal", cancelled: "true", series: "true" })

        expect(schedule.reload.until_on).to eq(tonight.start_at.in_time_zone(user.timezone).to_date - 1)
        expect(AgendaItem.not_cancelled.exists?(tonight.id)).to be(false)
        expect(Familiar::Talents[:edit_agenda_item][:receipt].call(result, ctx)).to match(/cancelled from/)
      end
    end

    describe "on a calendar that syncs with Google" do
      let(:google_account) {
        GoogleAccount.create!(user: user, email: "eyes@example.com", access_token: "t", refresh_token: "r")
      }
      let(:synced) {
        create(
          :agenda,
          user:           user,
          name:           "Appointments",
          source:         :google,
          external_id:    "cal-g",
          google_account: google_account,
        )
      }
      let(:api) { instance_double(Oauth::GoogleApi) }

      before {
        allow(Oauth::GoogleApi).to receive(:for_account).and_return(api)
      }

      def eye_appointment
        synced.agenda_items.create!(
          name:         "Eye appointment",
          kind:         :event,
          start_at:     at,
          end_at:       at + 1.hour,
          external_uid: "evt-eye",
        )
      end

      # Weekly, from three days out, so the occurrence asked about has no row and
      # no Google id of its own yet.
      def eye_drops_series
        on = Date.current + 3
        synced.agenda_schedules.create!(
          name:             "Eye drops check",
          kind:             :event,
          duration_minutes: 30,
          starts_on:        on,
          start_time:       "10:00",
          external_uid:     "evt-series",
          recurrence:       { "freq" => "weekly", "by_day" => [AgendaSchedule::WEEKDAY_KEYS[on.wday].to_s] },
        )
      end

      def google_error(code)
        response = instance_double(RestClient::Response, code: code, body: "{}", request: nil)
        { 403 => RestClient::Forbidden }.fetch(code).new(response)
      end

      it "cancels a one-off by deleting it from Google, then on the calendar", :aggregate_failures do
        item = eye_appointment
        expect(api).to receive(:delete_event).with("cal-g", "evt-eye")

        result, = run(:edit_agenda_item, { item: "Eye appointment", cancelled: "true" })

        expect(item.reload).to be_cancelled
        expect(Familiar::Talents[:edit_agenda_item][:receipt].call(result, ctx)).to eq("Cancelled Eye appointment ✓")
      end

      it "cancels one date of a Google series through the instance Google holds for it", :aggregate_failures do
        schedule = eye_drops_series
        on       = schedule.starts_on
        instance = { id: "evt-series_inst", originalStartTime: { dateTime: schedule.occurrence_start_at(on).iso8601 } }
        allow(api).to receive(:list_event_instances).and_return({ items: [instance] })
        expect(api).to receive(:patch_event).with("cal-g", "evt-series_inst", { status: "cancelled" })

        run(:edit_agenda_item, { item: "Eye drops", cancelled: "true" })

        expect(schedule.reload.excluded_dates).to include(on)
      end

      it "leaves the row as it was when Google refuses" do
        item = eye_appointment
        allow(api).to receive(:delete_event).and_raise(google_error(403))

        expect {
          run(:edit_agenda_item, { item: "Eye appointment", cancelled: "true" })
        }.to raise_error(GoogleCalendar::ItemMirror::Failed, /permission/)
        expect(item.reload).not_to be_cancelled
      end

      it "changes it on Google first and keeps Google's etag" do
        item = eye_appointment
        expect(api).to receive(:patch_event).with("cal-g", "evt-eye", { summary: "Eye exam" }).and_return(
          { etag: %("e2") },
        )

        run(:edit_agenda_item, { item: "Eye appointment", title: "Eye exam" })

        expect(item.reload).to have_attributes(name: "Eye exam", external_etag: %("e2"))
      end

      it "ends a Google series by cutting the master's rule upstream" do
        schedule = eye_drops_series
        expect(api).to receive(:patch_event).with("cal-g", "evt-series", hash_including(:recurrence))

        run(:edit_agenda_item, { item: "Eye drops", cancelled: "true", series: "true" })

        expect(schedule.reload.until_on).to eq(schedule.starts_on - 1)
      end

      # The instance_double answers nothing it wasn't told to, so reaching Google
      # at all would fail these.
      it "refuses to move it off Google or make it a task", :aggregate_failures do
        eye_appointment

        expect {
          run(:edit_agenda_item, { item: "Eye appointment", calendar: "Ours" })
        }.to raise_error(/can't move it to another calendar/)
        expect {
          run(:edit_agenda_item, { item: "Eye appointment", kind: :task })
        }.to raise_error(/only holds events/)
      end
    end

    # A name nobody has is a question, not a silent landing on the default.
    describe "a calendar nobody has" do
      it "refuses rather than landing on the default, and writes nothing" do
        expect {
          expect {
            run(:add_agenda_item, { title: "Kevin's meal & pilaf", at: at, calendar: "Dinners" })
          }.to raise_error(/no calendar named "Dinners"/)
        }.not_to change(AgendaItem, :count)
      end

      it "still lands on the default when no calendar was named, and reaches one named loosely" do
        run(:add_agenda_item, { title: "Dentist", at: at })
        run(:add_agenda_item, { title: "Checkup", at: at, calendar: "ours" })

        expect(AgendaItem.find_by(name: "Dentist").agenda_id).to eq(personal.id)
        expect(AgendaItem.find_by(name: "Checkup").agenda_id).to eq(ours.id)
      end

      it "refuses a lookout on one too" do
        expect {
          Familiar::LookoutCondition.resolve({ when: :agenda, target: "Dinners" }, ctx)
        }.to raise_error(/not sure which calendar/)
      end
    end

    describe "the default calendar" do
      it "lands on the oldest writable calendar until the person chooses one" do
        expect(ctx.resolve_writable_agenda(nil)).to eq(personal)

        AgendaPreference.for(user).update!(default_agenda_id: ours.id)

        expect(ctx.resolve_writable_agenda(nil)).to eq(ours)
      end

      it "falls back when the chosen calendar is gone" do
        pref = AgendaPreference.for(user)
        pref.update!(default_agenda_id: ours.id)
        ours.destroy

        expect(pref.reload.default_agenda_id).to be_nil
        expect(Familiar::TalentContext.new(user.reload).resolve_writable_agenda(nil)).to eq(personal)
      end

      it "refuses a calendar the person cannot add to" do
        stranger = create(:user)
        theirs   = create(:agenda, user: stranger, name: "Not Yours")
        pref     = AgendaPreference.for(user)
        pref.default_agenda_id = theirs.id

        expect(pref).not_to be_valid
        expect(pref.errors[:default_agenda_id]).to be_present
      end

      it "stops flagging the calendar on the confirm row once it IS the default" do
        AgendaPreference.for(user).update!(default_agenda_id: ours.id)
        talent  = Familiar::Talents[:add_agenda_item]
        confirm = talent[:confirm].call({ title: "Dentist", at: at, calendar: "Ours" }, ctx)

        expect(confirm[:resolved][:agenda_default]).to be(true)
      end
    end

    describe "edit_agenda_item on a Google-synced calendar" do
      let(:google_account) {
        GoogleAccount.create!(user: user, email: "a@example.com", access_token: "t", refresh_token: "r")
      }
      let(:google) {
        create(:agenda, user: user, name: "Gmail", source: :google, external_id: "cal-1", google_account: google_account)
      }
      let(:api) { instance_double(Oauth::GoogleApi, delete_event: nil, patch_event: nil) }
      let!(:eye) {
        google.agenda_items.create!(
          name: "Eye Follow Up", start_at: at, end_at: at + 30.minutes, kind: :event, status: :confirmed,
          external_uid: "evt-1"
        )
      }

      before { allow(Oauth::GoogleApi).to receive(:for_account).with(google_account).and_return(api) }

      it "cancels it on Google first, then here", :aggregate_failures do
        run(:edit_agenda_item, { item: "Eye Follow Up", cancelled: "true" })

        expect(api).to have_received(:delete_event).with("cal-1", "evt-1")
        expect(eye.reload).to be_cancelled
      end

      it "cancels one date of a repeat on Google without touching the rest", :aggregate_failures do
        schedule = create(:agenda_schedule, agenda: google, name: "Standup", external_uid: "series-1")
        # The series draws its own upcoming rows, and late in the day one of them is
        # sooner than this one, so the talent would land there instead.
        schedule.agenda_items.delete_all
        standup = google.agenda_items.create!(
          name: "Standup", start_at: at, kind: :task, status: :confirmed, agenda_schedule: schedule,
          external_uid: "series-1_20261205"
        )

        run(:edit_agenda_item, { item: "Standup", cancelled: "true" })

        expect(api).to have_received(:patch_event).with("cal-1", "series-1_20261205", { status: "cancelled" })
        expect(api).not_to have_received(:delete_event)
        expect(standup.reload).to be_cancelled
      end

      it "leaves it alone on both sides when Google refuses", :aggregate_failures do
        allow(api).to receive(:delete_event).and_raise(RestClient::Forbidden)

        expect { run(:edit_agenda_item, { item: "Eye Follow Up", cancelled: "true" }) }.to raise_error(/delete the event on Google/)
        expect(eye.reload).not_to be_cancelled
      end
    end
  end

  # A task has no duration - it sits at one moment.
  describe "the shape of an item" do
    let(:at) { Time.current.tomorrow.change(hour: 13) }

    def run(talent_name, payload)
      talent  = Familiar::Talents[talent_name]
      confirm = talent[:confirm].call(payload, ctx)
      merged  = payload.merge(confirm[:resolved] || {})
      { result: talent[:execute].call(merged, ctx), label: talent[:label].call(merged, ctx), merged: merged }
    end

    describe "add_agenda_item" do
      it "leaves a task with no end time at all, even when handed a duration" do
        out  = run(:add_agenda_item, { title: "Shower", at: at, kind: :task, duration: 45 })
        item = AgendaItem.find(out[:result][:agenda_item_id])

        expect(item.kind).to eq("task")
        expect(item.start_at).to be_within(1.second).of(at)
        expect(item.end_at).to be_nil
      end

      it "still gives an event its span" do
        out  = run(:add_agenda_item, { title: "Dinner", at: at, kind: :event, duration: 90 })
        item = AgendaItem.find(out[:result][:agenda_item_id])

        expect(item.end_at).to be_within(1.second).of(at + 90.minutes)
      end

      it "shows one time on the confirm row for a task, a range for an event" do
        local = at.in_time_zone(user.timezone)
        task  = run(:add_agenda_item, { title: "Shower", at: at, kind: :task })
        event = run(:add_agenda_item, { title: "Dinner", at: at, kind: :event, duration: 90 })

        expect(task[:label][:sub]).to include(Familiar::Clock.at(local))
        expect(task[:label][:sub]).not_to include("–")
        expect(event[:label][:sub]).to include(Familiar::Clock.range(local, local + 90.minutes))
      end
    end

    describe "edit_agenda_item" do
      let(:agenda) { user.agendas.order(:id).first }

      it "does not grow an end time on a task that's being retimed" do
        task = agenda.agenda_items.create!(name: "Shower", start_at: at, kind: :task, status: :confirmed)

        run(:edit_agenda_item, { item: "Shower", at: (at + 2.hours), duration: 45 })

        expect(task.reload.start_at).to be_within(1.second).of(at + 2.hours)
        expect(task.end_at).to be_nil
      end

      # end_at doesn't move on its own, so pushing an event later would leave it
      # behind the new start and fail the end-after-start validation.
      it "carries an event's existing length along when only the start moves" do
        event = agenda.agenda_items.create!(name: "Dinner", start_at: at, end_at: at + 90.minutes, kind: :event, status: :confirmed)

        run(:edit_agenda_item, { item: "Dinner", at: (at + 3.hours) })

        expect(event.reload.start_at).to be_within(1.second).of(at + 3.hours)
        expect(event.end_at).to be_within(1.second).of(at + 3.hours + 90.minutes)
      end

      describe "on a chore's calendar entry" do
        let(:household) { ChoreHousehold.create!(name: "Home", owner_user: user) }
        let(:chore) {
          household.chores.create!(
            created_by_user: user,
            name:            "Feed Fish",
            show_on_agenda:  true,
            recurrence:      { "freq" => "weekly", "by_day" => %w[fri] },
          )
        }
        let(:zone) { ActiveSupport::TimeZone[user.timezone] }

        before do
          allow(ChoreBroadcaster).to receive(:broadcast_changes!)
          allow(ChoreListSync).to receive(:enqueue_for_household)
          allow(ChoreAgendaSyncWorker).to receive(:perform_async) { |id|
            ChoreAgendaSyncWorker.new.perform(id)
          }
          user.update!(chore_household_id: household.id)
          chore
        end

        def entries = AgendaItem.where(chore_id: chore.id)

        def receipt(out)
          Familiar::Talents[:edit_agenda_item][:receipt].call(out[:result], ctx)
        end

        it "moves the chore to the day it's moved to, and keeps the entry all day" do
          day = ChoreDay.current(user) + 9
          out = run(:edit_agenda_item, { item: "Feed Fish", at: zone.local(day.year, day.month, day.day, 16) })

          expect(ChoreDay.current(user, at: chore.reload.marked_due_at)).to eq(day)
          drawn = entries.map { |entry| [entry.occurrence_date, entry.all_day, entry.kind] }
          expect(drawn).to eq([[day, true, "event"]])
          expect(receipt(out)).to include("all day on the calendar")
        end

        it "takes the chore off the calendar when it's cancelled, and a dispel puts it back" do
          out = nil
          Interaction.start(user, source: :familiar) {
            out = run(:edit_agenda_item, { item: "Feed Fish", cancelled: "true" })
          }
          expect(chore.reload.show_on_agenda).to be(false)
          expect(entries).to be_empty
          expect(receipt(out)).to eq("Took Feed Fish off the calendar ✓")

          Dispel.call(user)
          expect(chore.reload.show_on_agenda).to be(true)
          expect(entries.count).to eq(1)
        end

        it "refuses to make it a timed task, since the chore has no time to hold" do
          change = { item: "Feed Fish", kind: "task" }
          expect { run(:edit_agenda_item, change) }.to raise_error(/all-day entry that follows it/)
          expect(entries.first).to have_attributes(kind: "event", all_day: true)
        end
      end
    end
  end

  # What time an agenda item actually lands on. Time.zone is UTC app-wide, so
  # a naive ISO string must be read in the person's zone, not the server's.
  describe "times" do
    let(:zone) { ActiveSupport::TimeZone["America/Denver"] }
    let(:now)  { zone.local(2026, 8, 3, 8, 47) }

    def cast(at)
      talent = Familiar::Talents[:add_agenda_item]
      payload, errors = Familiar::Talents.validate_payload(
        talent, { title: "Shower", at: at, kind: :task }, zone: Familiar::Day.zone(user)
      )
      raise errors.join("; ") if errors.any?

      payload
    end

    # confirm is where the time is settled, so the checklist row can't show one
    # thing while the record gets another.
    def settled(at, talent_name=:add_agenda_item, extra={})
      talent = Familiar::Talents[talent_name]
      payload = cast(at).merge(extra)
      confirm = talent[:confirm].call(payload, ctx)
      [payload.merge(confirm[:resolved] || {}), talent]
    end

    def local(payload) = payload[:at].in_time_zone(zone).strftime("%a %-I:%M %p")

    describe "reading the time the model wrote" do
      # With no zone in scope (ritual validation, which only cares about
      # shape) it falls back to UTC.
      it "takes a bare ISO as the person's wall clock, an explicit offset as given, and UTC with no zone" do
        expect(cast("2026-08-03T16:45:00")[:at].in_time_zone(zone).strftime("%-I:%M %p")).to eq("4:45 PM")
        expect(cast("2026-08-03T22:45:00Z")[:at].in_time_zone(zone).strftime("%-I:%M %p")).to eq("4:45 PM")
        expect(cast("2026-08-03T16:45:00-06:00")[:at].in_time_zone(zone).strftime("%-I:%M %p")).to eq("4:45 PM")

        payload, = Familiar::Talents.validate_payload(Familiar::Talents[:add_agenda_item], { title: "Shower", at: "2026-08-03T16:45:00" })
        expect(payload[:at].utc.strftime("%-I:%M %p")).to eq("4:45 PM")
      end
    end

    # Nothing gets nudged forward any more. A time already gone today lands at
    # NOW — see TalentContext#resolve_calendar_time for why the 12-hour bump went.
    describe "a same-day time that's already gone" do
      # A deliberate back-date to another day is a real thing to want; an item
      # must never land half a day from anything that was said.
      it "puts an hour already gone today at now, and leaves now, the future and other days alone" do
        [
          [now, "2026-08-03T04:45:00", "Mon 8:47 AM"],
          [zone.local(2026, 8, 3, 8, 47, 20), "2026-08-03T08:47:00", "Mon 8:47 AM"],
          [now, "2026-08-03T17:15:00", "Mon 5:15 PM"],
          [now, "2026-08-02T04:45:00", "Sun 4:45 AM"],
          [zone.local(2026, 8, 3, 23, 30), "2026-08-03T01:00:00", "Mon 11:30 PM"],
          [now, "2026-08-03T10:45:00Z", "Mon 8:47 AM"],
        ].each { |frozen, iso, expected|
          payload, = Timecop.freeze(frozen) { settled(iso) }
          expect(local(payload)).to eq(expected), "#{iso} at #{frozen}"
        }
      end
    end

    # The row IS the receipt for a level-2 talent, so a correction that the row
    # doesn't show is a correction nobody can check.
    it "shows the time it actually settled on, not the one that was asked for" do
      payload, talent = Timecop.freeze(now) { settled("2026-08-03T04:45:00") }
      label = talent[:label].call(payload, ctx)

      expect(label[:sub]).to include("8:47am")
      expect(label[:sub]).not_to include("4:45")
    end

    describe "moving one that's already on the calendar" do
      let!(:item) {
        user.agendas.first.agenda_items.create!(
          name: "Shower", start_at: zone.local(2026, 8, 3, 17, 15), kind: :task, status: :confirmed,
        )
      }

      # An edit takes the same rule as an add: a moved-to time that's already gone
      # today lands at now, never half a day out.
      it "moves it to now rather than twelve hours on" do
        talent = Familiar::Talents[:edit_agenda_item]
        payload = { item: "Shower", at: cast("2026-08-03T04:45:00")[:at] }
        merged  = Timecop.freeze(now) { payload.merge(talent[:confirm].call(payload, ctx)[:resolved]) }

        Timecop.freeze(now) { talent[:execute].call(merged, ctx) }

        expect(item.reload.start_at.in_time_zone(zone).strftime("%-I:%M %p")).to eq("8:47 AM")
      end
    end

    # `at` is always a start; a leave time is worked back from the drive, and a
    # drive the app can measure is fetched rather than asked for.
    describe "looking a drive time up" do
      let(:talent)   { Familiar::Talents[:check_travel_time] }
      let(:personal) { user.agendas.order(:id).first }
      let(:starts)   { zone.local(2026, 8, 4, 13, 0) }

      def orchard!(travel: nil, agenda: personal, location: "Rowley's Red Barn")
        agenda.agenda_items.create!(
          name: "Orchard", kind: :event, location: location, arrive_early_minutes: 0,
          start_at: starts, end_at: starts + 1.hour,
          metadata: travel ? { "travel" => travel } : {}
        )
      end

      def check
        payload = { item: "Orchard" }
        merged  = payload.merge(talent[:confirm].call(payload, ctx)[:resolved])
        talent[:execute].call(merged, ctx)
      end

      def clock(time) = Familiar::Clock.at(time, zone: zone)

      it "reports a drive it already knows without going back out for it" do
        orchard!(travel: { "travel_seconds" => 1860, "travel_minutes" => 31 })
        expect(AgendaTravelChain).not_to receive(:refresh_for)

        expect(check[:drive_min]).to eq(31)
      end

      it "goes and measures one it hasn't got" do
        item = orchard!
        allow(AgendaTravelChain).to receive(:refresh_for) { |i|
          i.update!(metadata: { "travel" => { "travel_seconds" => 1200 } })
        }

        result = check

        expect(AgendaTravelChain).to have_received(:refresh_for).with(item)
        expect(result[:drive_min]).to eq(20)
      end

      # The whole point of the talent: what comes back is enough for the very next
      # call to set a leave time.
      it "hands back a leave time edit_agenda_item can use" do
        orchard!(travel: { "travel_seconds" => 1860, "leave_at" => (starts - 31.minutes).to_i })

        expect(check[:leave_by]).to eq(clock(starts - 31.minutes))
      end

      # Spaced and rounded, so nothing downstream has to do the arithmetic.
      it "hands back a follow-on that is already spaced and rounded" do
        orchard!(travel: { "travel_seconds" => 1860, "post_travel_seconds" => 1860 })
        home = starts + 1.hour + 31.minutes

        result = check

        expect(result[:home_by]).to eq(clock(home))
        expect(result[:follow_on]).to eq(clock(Familiar::FollowUp.after(home)))
      end

      it "throws away a wrong drive and measures it again when asked to" do
        item = orchard!(travel: { "travel_seconds" => 1860, "post_travel_seconds" => 67_742 })
        allow(AgendaTravelChain).to receive(:reset_and_recompute_for) { |i|
          i.update!(metadata: { "travel" => { "travel_seconds" => 1860, "post_travel_seconds" => 1860 } })
        }
        payload = { item: "Orchard", remeasure: true }
        merged  = payload.merge(talent[:confirm].call(payload, ctx)[:resolved])

        result = talent[:execute].call(merged, ctx)

        expect(AgendaTravelChain).to have_received(:reset_and_recompute_for).with(item)
        expect(result[:remeasured]).to be(true)
        expect(result[:home_by]).to eq(clock(starts + 1.hour + 31.minutes))
        expect(talent[:receipt].call(result, ctx)).to start_with("Orchard - remeasured, 31m to")
      end

      it "refuses something with nowhere to drive to" do
        orchard!(location: "")

        expect { check }.to raise_error(/no location/)
      end

      it "says so plainly when the address can't be placed" do
        orchard!
        allow(AgendaTravelChain).to receive(:refresh_for)

        result = check

        expect(result[:unresolved]).to be(true)
      end

      # Her drive home is a fact about when the house is his again. A viewer
      # share is out of `editable_agendas`, which is right for a write and wrong
      # for a look.
      it "reads an item on a calendar shared in as a viewer" do
        partner = create(:user)
        hers = create(:agenda, user: partner)
        AgendaShare.create!(agenda: hers, user: user, permission: :viewer)
        orchard!(travel: { "travel_seconds" => 1860 }, agenda: hers)

        expect(check[:drive_min]).to eq(31)
      end
    end

    describe "a leave time, which is not a start time" do
      let(:talent) { Familiar::Talents[:edit_agenda_item] }

      # 31-minute drive, 0 arrive-early.
      let!(:orchard) {
        user.agendas.first.agenda_items.create!(
          name:                 "Orchard",
          kind:                 :event,
          start_at:             zone.local(2026, 8, 3, 17, 0),
          end_at:               zone.local(2026, 8, 3, 18, 0),
          location:             "Orchard",
          arrive_early_minutes: 0,
          metadata:             { "travel" => { "travel_seconds" => 1860 } },
        )
      }

      def leave!(at_str, **extra)
        payload = { item: "Orchard", leave_at: cast(at_str)[:at], **extra }
        merged  = Timecop.freeze(now) { payload.merge(talent[:confirm].call(payload, ctx)[:resolved]) }
        [merged, Timecop.freeze(now) { talent[:execute].call(merged, ctx) }]
      end

      it "works the start back from the drive time, writes it, and shows the leave time on the chip" do
        merged, = leave!("2026-08-03T16:00:00")

        expect(merged[:at].in_time_zone(zone).strftime("%-I:%M %p")).to eq("4:31 PM")
        expect(orchard.reload.start_at.in_time_zone(zone).strftime("%-I:%M %p")).to eq("4:31 PM")
        expect(talent[:label].call(merged, ctx)[:sub]).to include("leave 4pm")
      end

      it "adds arrive-early on top of the drive" do
        orchard.update!(arrive_early_minutes: 10)
        merged, = leave!("2026-08-03T16:00:00")

        expect(merged[:at].in_time_zone(zone).strftime("%-I:%M %p")).to eq("4:41 PM")
      end

      # "Leave at 4 and let's be 10 minutes early": the buffer being written this
      # turn is the one to work back through, not the row's.
      it "works back through the arrive-early it is being given, not the old one" do
        merged, = leave!("2026-08-03T16:00:00", arrive_early: 10)

        expect(merged[:at].in_time_zone(zone).strftime("%-I:%M %p")).to eq("4:41 PM")
        expect(orchard.reload.arrive_early_minutes).to eq(10)
      end

      it "refuses when there is no drive time to work back from" do
        orchard.update!(metadata: {})

        expect { leave!("2026-08-03T16:00:00") }.to raise_error(/drive time/)
      end

      # The legacy pair — `travel_minutes` + `travel_location` — is what the Arcana
      # refresh spell writes, and it has no seconds in it.
      it "works back from a minutes-only drive time" do
        orchard.update!(metadata: { "travel" => { "travel_minutes" => 47, "travel_location" => "Orchard" } })

        merged, = leave!("2026-08-03T16:00:00")

        expect(merged[:at].in_time_zone(zone).strftime("%-I:%M %p")).to eq("4:47 PM")
      end

      it "refuses a start and a leave time in the same call" do
        expect {
          leave!("2026-08-03T16:00:00", at: cast("2026-08-03T16:00:00")[:at])
        }.to raise_error(/not both/)
      end

      it "leaves a plain `at` alone" do
        payload = { item: "Orchard", at: cast("2026-08-03T16:00:00")[:at] }
        merged  = Timecop.freeze(now) { payload.merge(talent[:confirm].call(payload, ctx)[:resolved]) }

        expect(merged[:at].in_time_zone(zone).strftime("%-I:%M %p")).to eq("4:00 PM")
        expect(merged[:leave_from]).to be_nil
      end
    end
  end

  # `leave_at` on add, so a departure time never lands as a start or as an
  # arrive-early buffer.
  describe "a leave time on something that does not exist yet" do
    let(:zone)   { ActiveSupport::TimeZone["America/Denver"] }
    let(:now)    { zone.local(2026, 8, 3, 11, 4) }
    let(:talent) { Familiar::Talents[:add_agenda_item] }

    before {
      # Outside production AddressBook#traveltime_seconds answers 2700 flat, so
      # the drive is a fixed 45 minutes and the arithmetic is what is on trial.
      # Home only has to be findable; the chain has its own specs for choosing it.
      home = Struct.new(:street).new("123 Home St")
      allow_any_instance_of(AgendaTravelChain::Resolver).to receive(:home).and_return(home)
    }

    def leave!(payload)
      Timecop.freeze(now) {
        cast, errors = Familiar::Talents.validate_payload(talent, payload, zone: Familiar::Day.zone(user))
        raise errors.join("; ") if errors.any?

        confirm  = talent[:confirm].call(cast, ctx)
        resolved = cast.merge(confirm[:resolved] || {})
        talent[:guard]&.call(resolved, ctx)
        [resolved, confirm]
      }
    end

    def base(**extra)
      {
        title:    "Insidious Movie",
        leave_at: "2026-08-03T16:15:00",
        location: "Cinemark in Herriman",
        duration: 120,
        **extra,
      }
    end

    it "works the start back from the drive, leaving the unnamed buffer at their setting, and shows both on the row" do
      resolved, = leave!(base)
      label     = Timecop.freeze(now) { talent[:label].call(resolved, ctx) }

      # 4:15 out of the door + 45 minutes driving + the 5 they chose = 5:05.
      expect(resolved[:at].in_time_zone(zone).strftime("%-I:%M %p")).to eq("5:05 PM")
      expect(resolved[:arrive_early]).to be_nil
      expect(label[:sub]).to include("leave 4:15pm", "5:05-7:05pm")
    end

    it "works back through a buffer they did name" do
      resolved, = leave!(base(arrive_early: 20))

      expect(resolved[:at].in_time_zone(zone).strftime("%-I:%M %p")).to eq("5:20 PM")
    end

    it "writes that start to the row, and the leave time lands where they asked" do
      resolved, = leave!(base)
      item      = Timecop.freeze(now) { AgendaItem.find(talent[:execute].call(resolved, ctx)[:agenda_item_id]) }

      leave = item.start_at - item.arrive_early_minutes.minutes - 2700.seconds
      expect(leave.in_time_zone(zone).strftime("%-I:%M %p")).to eq("4:15 PM")
    end

    it "refuses a start and a leave time in the same call" do
      expect { leave!(base(at: "2026-08-03T16:15:00")) }.to raise_error(/not both/)
    end

    # Refused rather than guessed, and refused BEFORE anything is created - once
    # the row exists there is nothing to do but let the leave time stand as a
    # start, which is the mistake the argument exists to stop.
    it "refuses a leave time with nowhere to drive to" do
      expect { leave!(base(location: nil)) }.to raise_error(/somewhere to drive/)
    end

    it "leaves a plain `at` alone" do
      resolved, = leave!({ title: "Insidious Movie", at: "2026-08-03T16:40:00", location: "Cinemark" })

      expect(resolved[:at].in_time_zone(zone).strftime("%-I:%M %p")).to eq("4:40 PM")
      expect(resolved[:leave_from]).to be_nil
    end

    # AgendaTravelChain measures each leg from the PREVIOUS stop. The row does
    # not exist yet, so there is nothing to chain and the origin is worked out
    # here - the last place they are due to be before then, home otherwise.
    describe "where they are coming from" do
      it "takes the last place they are due to be that day" do
        user.agendas.first.agenda_items.create!(
          name:     "Lunch",
          kind:     :event,
          start_at: zone.local(2026, 8, 3, 12, 0),
          end_at:   zone.local(2026, 8, 3, 13, 0),
          location: "Lucky Ones",
        )

        expect(ctx.previous_stop_location(zone.local(2026, 8, 3, 16, 15))).to eq("Lucky Ones")
      end

      it "ignores one with nowhere to be, which is not a place they drove to" do
        user.agendas.first.agenda_items.create!(
          name:     "Read",
          kind:     :event,
          start_at: zone.local(2026, 8, 3, 12, 0),
          end_at:   zone.local(2026, 8, 3, 13, 0),
        )

        expect(ctx.previous_stop_location(zone.local(2026, 8, 3, 16, 15))).to be_nil
      end

      it "ignores one that has not happened yet" do
        user.agendas.first.agenda_items.create!(
          name:     "Dinner",
          kind:     :event,
          start_at: zone.local(2026, 8, 3, 19, 0),
          end_at:   zone.local(2026, 8, 3, 20, 0),
          location: "Home",
        )

        expect(ctx.previous_stop_location(zone.local(2026, 8, 3, 16, 15))).to be_nil
      end
    end
  end

  # A repeat makes an AgendaSchedule (Familiar::AgendaSeries) rather than one row.
  describe "adding a repeating series" do
    let!(:convo)   { user.conversations.create!(mode: :familiar, name: "Familiar", last_message_at: Time.current) }
    let(:msg)      { convo.messages.create!(user: user, direction: :inbound, state: :delivered, body: "ok") }
    let!(:agenda)  { Agenda.create!(user: user, name: "Mine") }
    let(:tomorrow) { 1.day.from_now.in_time_zone(user.timezone).change(hour: 8, min: 30) }

    before { allow(MonitorChannel).to receive(:broadcast_to) }

    def add(payload)
      Familiar::ProposalBuilder.create(
        user: user, message: msg,
        markers: [{ talent_name: :add_agenda_item, payload: payload, span: [0, 0] }]
      )
    end

    describe "adding a repeating task" do
      # The rule hash carries the clock inside it because a FamiliarReminder has no
      # column for one. AgendaSchedule does, and leaving `at` in the jsonb lands
      # every occurrence at midnight. Level 2 promises a dispel, and removing the
      # schedule takes its occurrences with it.
      it "creates a series with the clock on the column, and dispel takes the whole series back off", :aggregate_failures do
        result = nil
        expect {
          result = add(
            title: "Check the front flower bed", at: tomorrow.iso8601, kind: :task, repeat: "daily",
          )
        }.to change(AgendaSchedule, :count).by(1)

        schedule = AgendaSchedule.last
        expect(schedule.name).to eq("Check the front flower bed")
        expect(schedule.recurrence["freq"]).to eq("daily")
        expect(schedule.kind).to eq("task")
        expect(schedule.duration_minutes).to be_nil
        expect(schedule.start_time.strftime("%H:%M")).to eq("08:30")
        expect(schedule.recurrence).not_to have_key("at")
        expect(schedule.recurrence).not_to have_key("starts_on")

        btn = result[:action].buttons.first
        expect(btn["status"]).to eq("executed")
        expect(btn["dispellable"]).to be(true)

        Familiar::ProposalExecutor.dispel!(result[:action].id, btn["id"])

        expect(AgendaSchedule.count).to eq(0)
        expect(AgendaItem.count).to eq(0)
      end

      it "takes the clock from `at` unless the spec carries its own" do
        add(title: "Flower bed", at: tomorrow.iso8601, kind: :task, repeat: "weekly:wednesday")
        expect(AgendaSchedule.last.start_time.strftime("%H:%M")).to eq("08:30")
        expect(AgendaSchedule.last.recurrence["by_day"]).to eq(["wed"])

        add(title: "Flower bed", at: tomorrow.iso8601, kind: :task, repeat: "daily:06:15")
        expect(AgendaSchedule.last.start_time.strftime("%H:%M")).to eq("06:15")
      end

      # Pinned to a clock, because AgendaSchedule::MATERIALIZE_WINDOW is 30 hours
      # and whether 08:30 tomorrow falls inside it depends on the hour of the run.
      it "materializes real occurrences off the back of it" do
        travel_to(Time.utc(2026, 8, 19, 15, 0)) do
          expect {
            add(title: "Flower bed", at: tomorrow.iso8601, kind: :task, repeat: "daily")
          }.to change(AgendaItem, :count)

          expect(AgendaItem.where(agenda_schedule_id: AgendaSchedule.last.id)).to exist
        end
      end

      it "honours an end date and an event's duration" do
        ends = 10.days.from_now.to_date
        add(title: "Standup", at: tomorrow.iso8601, kind: :event, duration: 45, repeat: "weekdays", until: ends.iso8601)

        expect(AgendaSchedule.last.until_on).to eq(ends)
        expect(AgendaSchedule.last.duration_minutes).to eq(45)
      end

      it "makes nothing rather than a silent one-off when the spec is unreadable" do
        expect {
          add(title: "Flower bed", at: tomorrow.iso8601, kind: :task, repeat: "everyish")
        }.not_to(change { [AgendaSchedule.count, AgendaItem.count] })
      end

      it "still makes a single row when nothing repeats" do
        expect {
          add(title: "Dentist", at: tomorrow.iso8601, kind: :event)
        }.to change(AgendaItem, :count).by(1)

        expect(AgendaSchedule.count).to eq(0)
      end
    end
  end

  # Neither person shares a calendar with the other, so every path has to derive
  # its agenda ids from the person (`editable_agendas`, `accessible_agendas`,
  # `Agenda.where(user_id:)`). One hand-rolled query loses that.
  describe "two households that share nothing" do
    let(:eve)   { create(:user) }
    let(:rocco) { create(:user) }
    let(:hers)  { eve.agendas.order(:id).first }
    let(:his)   { rocco.agendas.order(:id).first }
    let!(:work) { create(:agenda, user: rocco, name: "Rocco Work") }
    let(:at)    { Time.current.tomorrow.change(hour: 13) }

    def run(talent_name, payload, as:)
      ctx     = Familiar::TalentContext.new(as)
      talent  = Familiar::Talents[talent_name]
      confirm = talent[:confirm].call(payload, ctx)
      [talent[:execute].call(payload.merge(confirm[:resolved] || {}), ctx), confirm]
    end

    it "shares nothing in either direction to begin with" do
      expect(AgendaShare.where(user: [eve, rocco])).to be_empty
      expect(eve.editable_agendas.pluck(:id)).to eq([hers.id])
      expect(eve.accessible_agendas.pluck(:id)).to eq([hers.id])
    end

    describe "writing" do
      it "puts an unaddressed item on her own calendar" do
        run(:add_agenda_item, { title: "Fish food", at: at.iso8601 }, as: eve)

        expect(AgendaItem.find_by(name: "Fish food").agenda_id).to eq(hers.id)
      end

      # `strict:` on the resolve. A name nobody has is a question, not a silent
      # landing on whatever calendar happened to be first.
      it "refuses a calendar she cannot write to rather than falling back" do
        expect {
          run(:add_agenda_item, { title: "Fish food", at: at.iso8601, calendar: "Rocco Work" }, as: eve)
        }.to raise_error(/no calendar named/)

        expect(AgendaItem.where(name: "Fish food")).to be_empty
      end

      it "refuses in the other direction too" do
        expect {
          run(:add_agenda_item, { title: "Standup", at: at.iso8601, calendar: hers.name }, as: rocco)
        }.to raise_error(/no calendar named/)
      end
    end

    it "links only the app pages behind features she holds" do
      eve.update!(familiar_features: %w[agenda lists])
      pages = Familiar::AppPages.for_user(eve)

      expect(pages.find { |p| p[:name] == :agenda }[:url]).to end_with("/agenda")
      expect(pages.pluck(:name)).to include(:agenda, :lists)
      expect(pages.pluck(:name)).not_to include(:chores, :chores_balance, :chores_history, :spells, :summons)
    end

    describe "reading and editing" do
      let!(:his_item) { work.agenda_items.create!(name: "Payroll review", start_at: at, end_at: at + 1.hour, kind: :event, status: :confirmed) }
      let!(:her_item) { hers.agenda_items.create!(name: "Fish food", start_at: at, end_at: at + 30.minutes, kind: :event, status: :confirmed) }

      it "cannot edit an item on a calendar she has no share in" do
        expect { run(:edit_agenda_item, { item: "Payroll review", at: (at + 1.day).iso8601 }, as: eve) }.to raise_error(/.+/)

        expect(his_item.reload.start_at).to be_within(1.second).of(at)
      end

      it "cannot move one of his onto hers" do
        expect { run(:edit_agenda_item, { item: "Payroll review", calendar: hers.name }, as: eve) }.to raise_error(/.+/)

        expect(his_item.reload.agenda_id).to eq(work.id)
      end

      it "does not surface his items in her search" do
        found = Familiar::AgendaSearch.call(user: eve, query: "payroll", direction: :any)

        expect(found[:items]).to be_empty
        expect(Familiar::AgendaSearch.call(user: eve, query: "fish", direction: :any)[:items]).to be_present
      end

      it "does not surface his items in her agenda context" do
        ids = Familiar::Context.agenda_source_map(eve).keys

        expect(ids).to eq([hers.id])
      end

      # The bridge that turns "remind me at the plunge" into coordinates reads
      # agenda items by name, and it is the one that reads them OWN-ONLY rather
      # than through a share.
      it "does not resolve a place off somebody else's calendar" do
        work.agenda_items.create!(
          name: "Payroll review", start_at: at + 1.week, end_at: at + 1.week + 1.hour,
          kind: :event, status: :confirmed, location: "1 Ledger Lane"
        )

        expect(Familiar::TalentContext.new(eve).send(:agenda_location_for, "Payroll review")).to be_nil
      end
    end
  end
end

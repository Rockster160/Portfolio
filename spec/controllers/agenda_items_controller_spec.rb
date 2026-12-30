require "rails_helper"

RSpec.describe AgendaItemsController, type: :controller do
  let(:user) { create(:user) }
  let!(:agenda) { create(:agenda, user: user) }

  before { sign_in user }

  describe "client_mutation_id idempotency" do
    # Offline-first contract — every PWA mutation carries a client-generated
    # UUID. The server stores it on the row and dedupes on retry so a
    # replayed POST (queue drained twice, two tabs, browser killed
    # mid-flight) never creates duplicates.
    it "POST: stores client_mutation_id and dedupes a retry with the same id" do
      mid = SecureRandom.uuid
      expect {
        post :create, params: {
          agenda_item: {
            agenda_id:          agenda.id,
            name:               "Coffee",
            kind:               "task",
            start_at:           Time.current.to_i,
            client_mutation_id: mid,
          },
        }, format: :json
      }.to change(AgendaItem, :count).by(1)
      created = AgendaItem.order(created_at: :desc).first
      expect(created.client_mutation_id).to eq(mid)
      body = JSON.parse(response.body)
      expect(body["client_mutation_id"]).to eq(mid)
      expect(body["presentation_attrs"]).to be_present

      # Replay — must NOT create a second row, must return the same one.
      expect {
        post :create, params: {
          agenda_item: {
            agenda_id:          agenda.id,
            name:               "Coffee (retry — should dedupe)",
            kind:               "task",
            start_at:           Time.current.to_i,
            client_mutation_id: mid,
          },
        }, format: :json
      }.not_to change(AgendaItem, :count)
      retry_body = JSON.parse(response.body)
      expect(retry_body["id"]).to eq(created.id.to_s)
      expect(retry_body["name"]).to eq("Coffee") # original, not the retry's body
      expect(retry_body["deduped"]).to be(true)
    end

    it "PATCH: dedupes a retry whose client_mutation_id matches what's already on the row" do
      mid = SecureRandom.uuid
      item = create(
:agenda_item, agenda: agenda, kind: :task, name: "Original",
        start_at: Time.current, client_mutation_id: mid)
      patch :update, params: {
        id:          item.id,
        agenda_item: { name: "Should not apply", client_mutation_id: mid },
      }, format: :json
      expect(response).to be_successful
      body = JSON.parse(response.body)
      expect(body["deduped"]).to be(true)
      expect(item.reload.name).to eq("Original")
    end
  end

  describe "X-Client-Mutation-At conflict resolution" do
    # Every JS mutation (offline-queued OR online) stamps the request
    # with the wall-clock moment the user actually clicked / typed.
    # Server compares against the row's current updated_at so a stale
    # offline edit can't clobber a fresher edit that happened on
    # another device while the first device was disconnected.
    let!(:item) {
      create(
        :agenda_item, agenda: agenda, kind: :task, name: "Original",
        start_at: Time.current
      )
    }

    it "accepts an edit whose client_ts is newer than the row's updated_at" do
      future_ms = ((item.updated_at + 1.minute).to_f * 1000).round
      request.headers["X-Client-Mutation-At"] = future_ms.to_s
      patch :update, params: {
        id:          item.id,
        agenda_item: { name: "Renamed by fresher edit" },
      }, format: :json
      expect(response).to be_successful
      expect(item.reload.name).to eq("Renamed by fresher edit")
    end

    it "rejects an edit whose client_ts predates the row's updated_at (409 with canonical current row)" do
      # Simulate another device having touched the row 30s ago.
      Interaction.open(user, source: :app) { item.update!(name: "Already touched by other device") }
      stale_ms = ((item.updated_at - 60.seconds).to_f * 1000).round
      request.headers["X-Client-Mutation-At"] = stale_ms.to_s

      patch :update, params: {
        id:          item.id,
        agenda_item: { name: "Stale edit that should NOT apply" },
      }, format: :json

      expect(response).to have_http_status(:conflict)
      body = JSON.parse(response.body)
      expect(body["current"]).to be_present
      expect(body["current"]["name"]).to eq("Already touched by other device")
      expect(item.reload.name).to eq("Already touched by other device")
    end

    it "accepts an edit made before the app's own writes to the row" do
      made_at = ((item.updated_at - 1.second).to_f * 1000).round
      item.mark_notified!
      Interaction.open(user, source: :app) {
        item.update!(metadata: item.metadata.merge("travel" => { "travel_minutes" => 12 }))
      }
      request.headers["X-Client-Mutation-At"] = made_at.to_s

      patch :update, params: { id: item.id, agenda_item: { name: "Renamed offline" } }, format: :json

      expect(response).to be_successful
      expect(item.reload.name).to eq("Renamed offline")
    end

    it "accepts an edit with no client_ts header, or a malformed one" do
      [nil, "not a number"].each do |header|
        request.headers["X-Client-Mutation-At"] = header
        patch :update, params: { id: item.id, agenda_item: { name: "Header #{header.inspect}" } },
          format: :json

        expect(response).to be_successful
        expect(item.reload.name).to eq("Header #{header.inspect}")
      end
    end

    it "rejects a stale destroy too — not just updates" do
      Interaction.open(user, source: :app) { item.update!(name: "Renamed") }
      stale_ms = ((item.updated_at - 60.seconds).to_f * 1000).round
      request.headers["X-Client-Mutation-At"] = stale_ms.to_s

      expect {
        delete :destroy, params: { id: item.id }
      }.not_to(change { AgendaItem.exists?(item.id) })
      expect(response).to have_http_status(:conflict)
    end
  end

  describe "PATCH #update with location/notes" do
    let!(:item) {
      create(
        :agenda_item, agenda: agenda, kind: :task, name: "Task",
        start_at: Time.current, location: "", notes: ""
      )
    }

    it "persists location and notes on a non-recurring item" do
      patch :update, params: {
        id:          item.id,
        agenda_item: {
          agenda_id: agenda.id,
          name:      "Task",
          location:  "Living room",
          notes:     "Bring tools",
        },
      }, format: :json
      item.reload
      expect(item.location).to eq("Living room")
      expect(item.notes).to eq("Bring tools")
    end

    it "persists location and notes when scope=occurrence on a recurring item" do
      sched = create(
        :agenda_schedule, agenda: agenda, kind: :task, name: "Daily",
        start_time: "09:00", recurrence: { "freq" => "daily" }, starts_on: Date.current
      )
      occ = sched.agenda_items.create!(
        agenda: agenda, kind: :task, name: "Daily",
        start_at: Time.current, detached_at: Time.current
      )
      patch :update, params: {
        id:          occ.id,
        scope:       :occurrence,
        agenda_item: { agenda_id: agenda.id, name: "Daily", location: "Office", notes: "Sync" },
      }, format: :json
      occ.reload
      expect(occ.location).to eq("Office")
      expect(occ.notes).to eq("Sync")
    end

    it "persists location and notes when scope=series on a recurring item" do
      sched = create(
        :agenda_schedule, agenda: agenda, kind: :task, name: "Daily",
        start_time: "09:00", recurrence: { "freq" => "daily" }, starts_on: Date.current
      )
      phantom_id = "p-#{sched.id}-#{(Date.current + 5.days).iso8601}"
      patch :update, params: {
        id:          phantom_id,
        scope:       :series,
        agenda_item: { agenda_id: agenda.id, name: "Daily", location: "HQ", notes: "All-hands" },
      }, format: :json
      sched.reload
      expect(sched.location).to eq("HQ")
      expect(sched.notes).to eq("All-hands")
    end

    # The shape the page sends for a series edit: an `agenda_schedule` block alongside the item.
    it "persists location and notes on a series edit when the full agenda_schedule payload is sent" do
      sched = create(
        :agenda_schedule, agenda: agenda, kind: :task, name: "Daily",
        start_time: "09:00", recurrence: { "freq" => "daily" }, starts_on: Date.current
      )
      phantom_id = "p-#{sched.id}-#{Date.current.iso8601}"
      patch :update, params: {
        id:              phantom_id,
        scope:           :series,
        agenda_item:     { agenda_id: agenda.id, name: "Daily", location: "HQ", notes: "All-hands" },
        agenda_schedule: {
          name:       "Daily",
          kind:       "task",
          color:      "#0160ff",
          start_time: "09:00",
          starts_on:  Date.current.iso8601,
          recurrence: { freq: "daily" },
          location:   "HQ",
          notes:      "All-hands",
        },
      }, format: :json
      sched.reload
      expect(sched.location).to eq("HQ")
      expect(sched.notes).to eq("All-hands")
    end
  end

  describe "PATCH #update with travel_nav_address" do
    let!(:item) {
      create(
        :agenda_item, agenda: agenda, kind: :event, name: "Eyebrow appointment",
        start_at: Time.current, end_at: Time.current + 1.hour, location: "Eyebrow appointment"
      )
    }

    it "persists the nav-address override on a non-recurring item" do
      patch :update, params: {
        id:          item.id,
        agenda_item: {
          agenda_id:          agenda.id,
          name:               "Eyebrow appointment",
          location:           "Eyebrow appointment",
          travel_nav_address: "1234 S Main St, Denver CO",
        },
      }, format: :json
      item.reload
      expect(item.travel_nav_address).to eq("1234 S Main St, Denver CO")
      expect(item.location).to eq("Eyebrow appointment") # display name untouched
    end

    it "carries the nav-address override to the schedule on a series edit" do
      sched = create(
        :agenda_schedule, agenda: agenda, kind: :event, name: "Waxing",
        start_time: "09:00", duration_minutes: 60,
        recurrence: { "freq" => "weekly" }, starts_on: Date.current
      )
      phantom_id = "p-#{sched.id}-#{Date.current.iso8601}"
      patch :update, params: {
        id:              phantom_id,
        scope:           :series,
        agenda_item:     { agenda_id: agenda.id, name: "Waxing", location: "Waxing" },
        agenda_schedule: {
          name:               "Waxing",
          kind:               "event",
          start_time:         "09:00",
          starts_on:          Date.current.iso8601,
          recurrence:         { freq: "weekly" },
          location:           "Waxing",
          travel_nav_address: "1234 S Main St, Denver CO",
        },
      }, format: :json
      sched.reload
      expect(sched.travel_nav_address).to eq("1234 S Main St, Denver CO")
    end
  end

  describe "POST #create" do
    # `at_least` because the row announces itself on commit as well — see
    # AgendaItem#broadcast_agenda_refresh, which is what makes a create from
    # the familiar or a script reach an open page. The controller keeps its own
    # broadcast for the paths that skip callbacks on purpose (`update_all`
    # on a series move), so a controller create says it twice. The client
    # coalesces both into one delta.
    it "creates a one-off task and broadcasts" do
      expect(MonitorChannel).to receive(:broadcast_to).with(user, hash_including(id: :agenda)).at_least(:once)
      expect {
        post :create, params: {
          agenda_item: { agenda_id: agenda.id, name: "Walk dog", kind: "task", start_at: Time.current.to_i },
        }, format: :json
      }.to change { agenda.agenda_items.count }.by(1)
    end

    it "creates into a shared agenda only when the user is an editor, 404ing otherwise" do
      unshared, viewer, editor = 3.times.map { create(:agenda, user: create(:user)) }
      AgendaShare.create!(agenda: viewer, user: user, permission: :viewer)
      AgendaShare.create!(agenda: editor, user: user, permission: :editor)
      create_in = ->(target) {
        post :create, params: {
          agenda_item: { agenda_id: target.id, name: "Team task", kind: "task", start_at: Time.current.to_i },
        }, format: :json
      }

      expect { create_in.call(editor) }.to change { editor.agenda_items.count }.by(1)
      [unshared, viewer].each do |target|
        create_in.call(target)
        expect(response).to have_http_status(:not_found)
        expect(target.agenda_items).to be_empty
      end
    end

    it "zeroes arrive_early_minutes on create when the location is non-travelable" do
      post :create, params: {
        agenda_item: {
          agenda_id:            agenda.id,
          name:                 "Standup",
          kind:                 "event",
          start_at:             Time.current.to_i,
          end_at:               (Time.current + 30.minutes).to_i,
          location:             "https://zoom.us/j/123",
          arrive_early_minutes: 5,
        },
      }, format: :json
      created = AgendaItem.order(created_at: :desc).first
      expect(created.location).to eq("https://zoom.us/j/123")
      expect(created.arrive_early_minutes).to eq(0)
    end

    it "keeps the arrive_early_minutes default when the location is blank" do
      post :create, params: {
        agenda_item: {
          agenda_id:            agenda.id,
          name:                 "Read book",
          kind:                 "task",
          start_at:             Time.current.to_i,
          arrive_early_minutes: 5,
        },
      }, format: :json
      created = AgendaItem.order(created_at: :desc).first
      expect(created.arrive_early_minutes).to eq(5)
    end
  end

  describe "moving an item between agendas" do
    let(:other) { create(:agenda, user: user, name: "Personal") }
    let(:item) { create(:agenda_item, agenda: agenda, kind: :task, name: "Walk", start_at: Time.current) }

    it "fires one combined broadcast covering both agendas" do
      _ = item
      payloads = []
      allow(MonitorChannel).to receive(:broadcast_to) { |_u, p| payloads << p }
      patch :update, params: {
        id:          item.id,
        agenda_item: { agenda_id: other.id, name: "Walk" },
      }, format: :json
      expect(item.reload.agenda_id).to eq(other.id)

      move_payload = payloads.find { |p| p.dig(:data, :changed)&.size == 2 }
      expect(move_payload).not_to be_nil
      ids = move_payload[:data][:changed].pluck(:agenda_id)
      expect(ids).to contain_exactly(agenda.id, other.id)
    end
  end

  describe "phantom interactions" do
    # `let!` so the schedule's after_save → materialize_upcoming! runs
    # in the test setup, not inside the `change(...).by(1)` block. The
    # daily standup pre-materializes tomorrow's occurrence on create;
    # without this, that row would count toward each test's count delta
    # and throw the assertions off by one.
    let!(:sched) {
      create(
        :agenda_schedule, agenda: agenda, name: "Standup", kind: "task",
        start_time: "09:00", recurrence: { "freq" => "daily" }, starts_on: Date.current
      )
    }
    let(:phantom_id) { "p-#{sched.id}-#{(Date.current + 30.days).iso8601}" }

    # The page always sends `client_mutation_id` alongside `completed_at`, so this must still
    # count as a completion-only update: the generic path would parse "now" as an epoch and save
    # nil.
    it "checking the box on a phantom materializes the row with completed_at" do
      expect {
        patch :update, params: {
          id:          phantom_id,
          agenda_item: { completed_at: "now", client_mutation_id: "cm-1" },
        }, format: :json
      }.to change(AgendaItem, :count).by(1)

      expect(response).to be_successful, "body=#{response.body}"
      row = AgendaItem.last
      expect(row.agenda_schedule_id).to eq(sched.id)
      expect(row.completed_at).to be_present
      expect(row.client_mutation_id).to eq("cm-1")
    end

    it "occurrence-scope edit materializes a detached row, keeping the schedule link, and excludes the date" do
      patch :update, params: {
        id:          phantom_id,
        scope:       :occurrence,
        agenda_item: { name: "One-off Standup" },
      }, format: :json

      row = AgendaItem.find_by(name: "One-off Standup")
      expect(row.agenda_schedule_id).to eq(sched.id)
      expect(row.detached_at).to be_present
      expect(row.original_start_at).to be_present
      expect(sched.reload.excluded?(Date.current + 30.days)).to be true
    end

    it "moving an occurrence to a date that already has the recurring event doesn't overwrite the other one" do
      target_date = Date.current + 30.days
      origin_date = Date.current + 29.days
      origin_phantom = "p-#{sched.id}-#{origin_date.iso8601}"
      origin_zone   = sched.send(:user_zone)
      target_time   = origin_zone.local(target_date.year, target_date.month, target_date.day, 9, 0)

      patch :update, params: {
        id:          origin_phantom,
        scope:       :occurrence,
        agenda_item: { name: "Moved Standup", start_at: target_time.to_i },
      }, format: :json

      moved = AgendaItem.find_by(name: "Moved Standup")
      expect(moved).to be_present
      expect(moved.detached_at).to be_present
      expect(moved.agenda_schedule_id).to eq(sched.id) # historical link preserved
      expect(moved.start_at.in_time_zone(origin_zone).to_date).to eq(target_date)

      # Target date: moved row + the schedule's own phantom for that date = 2.
      items = agenda.items_for(target_date)
      expect(items.size).to eq(2)
      phantom_target = items.find(&:phantom?)
      expect(phantom_target).to be_present
      expect(phantom_target.agenda_schedule_id).to eq(sched.id)

      # Origin date: phantom suppressed via excluded_dates; no real row here = 0.
      expect(agenda.items_for(origin_date)).to be_empty
    end

    it "restore puts a detached row back into the recurring cycle" do
      origin_date = Date.current + 30.days
      patch :update, params: {
        id:          phantom_id,
        scope:       :occurrence,
        agenda_item: { name: "Renamed" },
      }, format: :json
      row = AgendaItem.where(name: "Renamed").first
      expect(row).to be_present
      expect(row.original_start_at).to be_present
      expect(sched.reload.excluded?(origin_date)).to be true

      post :restore, params: { id: row.id }, format: :json
      expect(response).to be_successful
      expect(AgendaItem.find_by(id: row.id)).to be_nil
      expect(sched.reload.excluded?(origin_date)).to be false
      phantom = agenda.items_for(origin_date).first
      expect(phantom).to be_present
      expect(phantom).to be_phantom
      expect(phantom.agenda_schedule_id).to eq(sched.id)
    end

    it "series-scope edit updates the schedule directly" do
      patch :update, params: {
        id:          phantom_id,
        scope:       :series,
        agenda_item: { name: "All-future name" },
      }, format: :json
      expect(sched.reload.name).to eq("All-future name")
    end

    # Today's occurrence has already started, so it is the row `materialize_upcoming!` is most
    # likely to pass over. The clock is pinned after 7pm so that is always true.
    it "series-scope edit propagates all_day=true to the schedule + today's already-started row" do
      zone = ActiveSupport::TimeZone[user.timezone]
      seven_pm_today = zone.local(Date.current.year, Date.current.month, Date.current.day, 19, 0)
      travel_to(seven_pm_today + 30.minutes) do
        event_sched = create(
:agenda_schedule, agenda: agenda, name: "Bday", kind: "event",
          start_time: "19:00", duration_minutes: 60, all_day: false,
          recurrence: { "freq" => "yearly" }, starts_on: Date.current)
        materialized = event_sched.agenda_items.first
        expect(materialized).to be_present, "expected today's 7pm row to materialize"
        phantom = "p-#{event_sched.id}-#{Date.current.iso8601}"

        patch :update, params: {
          id:              phantom,
          scope:           :series,
          agenda_item:     {
            name: "Bday", 
kind: "event", 
all_day: true,
            start_at: Time.current.to_i, 
end_at: (Time.current + 1.day).to_i,
          },
          # What the page's buildSchedulePayload sends for an all-day series.
          agenda_schedule: {
            name: "Bday", 
kind: "event", 
all_day: true,
            start_time: "00:00", 
duration_minutes: 1440,
            recurrence: { freq: "yearly", interval: 1, unit: "year" },
          },
        }, format: :json

        expect(response).to be_successful, "body=#{response.body}"
        expect(event_sched.reload.all_day).to be true
        expect(event_sched.start_time.strftime("%H:%M")).to eq("00:00")
        expect(event_sched.duration_minutes).to eq(1440)
        materialized.reload
        expect(materialized.all_day).to be true
        expect(materialized.start_at.in_time_zone(user.timezone).strftime("%H:%M")).to eq("00:00")
      end
    end

    it "occurrence-scope delete just pushes to excluded_dates (no row created)" do
      expect {
        delete :destroy, params: { id: phantom_id, scope: :occurrence }
      }.not_to change(AgendaItem, :count)
      expect(sched.reload.excluded?(Date.current + 30.days)).to be true
    end

    it "non-recurring hard destroy broadcasts the display_id so the FE store prunes the gone row" do
      one_off = create(
        :agenda_item, agenda: agenda, kind: :task,
        name: "One-off", start_at: Time.current
      )
      payloads = []
      allow(MonitorChannel).to receive(:broadcast_to) { |_user, payload| payloads << payload }

      expect {
        delete :destroy, params: { id: one_off.id }
      }.to change { AgendaItem.exists?(one_off.id) }.from(true).to(false)

      destroy_payload = payloads.find { |p| p[:id] == :agenda }
      expect(destroy_payload).to be_present
      expect(destroy_payload.dig(:data, :destroyed_item_ids)).to eq([one_off.id.to_s])
    end

    it "cancel-only deletes (recurring occurrence) do NOT populate destroyed_item_ids — delta carries them" do
      payloads = []
      allow(MonitorChannel).to receive(:broadcast_to) { |_user, payload| payloads << payload }
      delete :destroy, params: { id: phantom_id, scope: :occurrence }

      payload = payloads.find { |p| p[:id] == :agenda }
      expect(payload.dig(:data, :destroyed_item_ids)).to eq([])
    end

    context "deleting a detached recurring item" do
      let(:garbage) {
        create(
          :agenda_schedule,
          agenda:     agenda,
          kind:       :task,
          name:       "Garbage Cans In",
          recurrence: { "freq" => "daily" },
          starts_on:  Date.current - 1,
        )
      }
      let(:item) {
        garbage.agenda_items.create!(
          agenda:      agenda,
          kind:        :task,
          name:        "Garbage Cans In",
          start_at:    Time.current,
          detached_at: Time.current,
        )
      }

      it "soft-cancels it and excludes the date for an occurrence-scope delete" do
        delete :destroy, params: { id: item.id, scope: :occurrence }

        expect(response).to be_successful
        expect(item.reload).to be_cancelled
        expect(item.cancelled_at).to be_present
        expect(garbage.reload.excluded?(item.occurrence_date)).to be true
      end

      it "soft-cancels it and ends the schedule for a series-scope delete" do
        delete :destroy, params: { id: item.id, scope: :series }

        expect(response).to be_successful
        expect(item.reload).to be_cancelled
        expect(garbage.reload.until_on).to be <= Date.current
      end
    end

    it "series-scope delete on a future phantom ends the schedule just before that date" do
      target_date = Date.current + 30.days
      delete :destroy, params: { id: phantom_id, scope: :series }
      expect(sched.reload.until_on).to eq(target_date - 1)
    end
  end

  describe "future-scope (this and following) edit on a recurring item" do
    # Uses an event schedule because that's the drag-and-drop entry point
    # on /agenda/grid; the FE only opens the recurring-scope modal for
    # events with a time + duration.
    let!(:event_sched) {
      create(
        :agenda_schedule, agenda: agenda, name: "Standup", kind: :event,
        start_time: "09:00", duration_minutes: 30,
        recurrence: { "freq" => "daily" }, starts_on: Date.current
      )
    }
    let(:zone) { ActiveSupport::TimeZone[user.timezone] || Time.zone }
    let(:cutoff_date) { Date.current + 10.days }
    let(:cutoff_phantom) { "p-#{event_sched.id}-#{cutoff_date.iso8601}" }

    it "truncates the old schedule at cutoff-1 and starts a tail schedule at the new wall-clock" do
      pre_cutoff_row = event_sched.agenda_items.order(:start_at).first
      expect(pre_cutoff_row).to be_present
      new_start = zone.local(cutoff_date.year, cutoff_date.month, cutoff_date.day, 11, 0)
      new_end   = new_start + 30.minutes

      expect {
        patch :update, params: {
          id:          cutoff_phantom,
          scope:       :future,
          agenda_item: {
            start_at: new_start.to_i,
            end_at:   new_end.to_i,
          },
        }, format: :json
      }.to change { agenda.agenda_schedules.count }.by(1)

      event_sched.reload
      expect(event_sched.until_on).to eq(cutoff_date - 1)

      tail = agenda.agenda_schedules.where.not(id: event_sched.id).order(:created_at).last
      expect(tail.name).to eq("Standup")
      expect(tail.starts_on).to eq(cutoff_date)
      expect(tail.start_time.strftime("%H:%M")).to eq("11:00")
      expect(tail.duration_minutes).to eq(30)
      expect(tail.recurrence_data[:freq].to_s).to eq("daily")

      # Rows before the cutoff stay as they were; the old schedule keeps none past it.
      expect(pre_cutoff_row.reload.cancelled_at).to be_nil
      expect(event_sched.agenda_items.where(start_at: new_start.beginning_of_day..)).to be_empty
    end

    it "shifts a weekly+by_day rule to the new weekday when the drop crosses days" do
      weekly = create(
        :agenda_schedule, agenda: agenda, name: "Game Night", kind: :event,
        start_time: "20:00", duration_minutes: 180,
        recurrence: { "freq" => "weekly", "by_day" => ["fri"] },
        starts_on: Date.current.beginning_of_week(:sunday) + 5 # Friday
      )
      original_fri = weekly.starts_on + 14 # two weeks out, still a Friday
      target_thu = original_fri - 1
      phantom_id = "p-#{weekly.id}-#{original_fri.iso8601}"
      new_start = zone.local(target_thu.year, target_thu.month, target_thu.day, 17, 30)

      patch :update, params: {
        id:          phantom_id,
        scope:       :future,
        agenda_item: { start_at: new_start.to_i, end_at: (new_start + 180.minutes).to_i },
      }, format: :json

      weekly.reload
      expect(weekly.until_on).to eq(original_fri - 1)

      tail = agenda.agenda_schedules.where.not(id: weekly.id).order(:created_at).last
      expect(tail.starts_on).to eq(target_thu)
      expect(tail.recurrence_data[:freq].to_s).to eq("weekly")
      expect(tail.recurrence_data[:by_day]).to eq(["thu"])
    end

    it "shifts a monthly by_month_day rule to the new day-of-month" do
      monthly = create(
        :agenda_schedule, agenda: agenda, name: "Rent", kind: :event,
        start_time: "09:00", duration_minutes: 30,
        recurrence: { "freq" => "monthly", "by_month_day" => [21] },
        starts_on: Date.new(Date.current.year, Date.current.month, 21)
      )
      original_21st = monthly.starts_on >> 1 # next month's 21st
      target_22nd = original_21st + 1
      phantom_id = "p-#{monthly.id}-#{original_21st.iso8601}"
      new_start = zone.local(target_22nd.year, target_22nd.month, target_22nd.day, 10, 0)

      patch :update, params: {
        id:          phantom_id,
        scope:       :future,
        agenda_item: { start_at: new_start.to_i, end_at: (new_start + 30.minutes).to_i },
      }, format: :json

      tail = agenda.agenda_schedules.where.not(id: monthly.id).order(:id).last
      expect(tail.starts_on).to eq(target_22nd)
      expect(tail.recurrence_data[:by_month_day].map(&:to_i)).to eq([22])
    end

    it "reparents detached rows past the cutoff to the tail schedule and excludes their dates so the new pattern doesn't duplicate" do
      # User previously moved one Standup (Day +14, 9am → 2pm) — that
      # detached row is now standalone but still linked to the old
      # schedule's history. The :future drop happens on Day +10 (the new
      # tail starts there). The detached row at Day +14 must:
      #   (a) survive,
      #   (b) get reparented to the new tail,
      #   (c) NOT trigger a duplicate phantom from the new tail on its date.
      detached_date = cutoff_date + 4
      detached_row = event_sched.agenda_items.create!(
        agenda: agenda, kind: :event, name: "Standup",
        start_at: zone.local(detached_date.year, detached_date.month, detached_date.day, 14, 0),
        end_at:   zone.local(detached_date.year, detached_date.month, detached_date.day, 14, 30),
        detached_at: Time.current,
        original_start_at: zone.local(detached_date.year, detached_date.month, detached_date.day, 9, 0)
      )

      new_start = zone.local(cutoff_date.year, cutoff_date.month, cutoff_date.day, 11, 0)
      patch :update, params: {
        id:          cutoff_phantom,
        scope:       :future,
        agenda_item: { start_at: new_start.to_i, end_at: (new_start + 30.minutes).to_i },
      }, format: :json

      tail = agenda.agenda_schedules.where.not(id: event_sched.id).order(:created_at).last
      detached_row.reload
      expect(detached_row.agenda_schedule_id).to eq(tail.id)
      expect(detached_row.detached_at).to be_present
      expect(tail.excluded_dates).to include(detached_date)
      # No phantom should be generated for the detached row's date.
      expect(tail.matches?(detached_date)).to be false
    end

    it "shifts a monthly by_set_pos + by_day rule (Nth weekday of month)" do
      nth = create(
        :agenda_schedule, agenda: agenda, name: "Board Meeting", kind: :event,
        start_time: "09:00", duration_minutes: 60,
        recurrence: { "freq" => "monthly", "by_set_pos" => 2, "by_day" => ["tue"] },
        starts_on: Date.current.beginning_of_month # find next 2nd Tue below
      )
      # Pick an occurrence date that IS a second-Tuesday-of-month.
      second_tue = (Date.new(Date.current.year, Date.current.month, 1)..Date.new(Date.current.year, Date.current.month, 14)).find { |d| d.wday == 2 && ((d.day - 1) / 7) + 1 == 2 } || (Date.current + 7)
      # Move it to the second Wednesday of the SAME month.
      second_wed = second_tue + 1
      phantom_id = "p-#{nth.id}-#{second_tue.iso8601}"
      new_start = zone.local(second_wed.year, second_wed.month, second_wed.day, 10, 0)

      patch :update, params: {
        id:          phantom_id,
        scope:       :future,
        agenda_item: { start_at: new_start.to_i, end_at: (new_start + 60.minutes).to_i },
      }, format: :json

      tail = agenda.agenda_schedules.where.not(id: nth.id).order(:created_at).last
      expect(tail.recurrence_data[:by_day]).to eq(["wed"])
      expect(tail.recurrence_data[:by_set_pos].to_i).to eq(((second_wed.day - 1) / 7) + 1)
    end

    # The dragged row was already moved from 9am to 2pm on its own, so its original_start_at
    # points at the parent's slot. The parent is cut at that slot, the tail starts at the new
    # wall-clock, and the detached row gives way to the tail's own first occurrence, telling the
    # page to prune it.
    it "splits the series using ORIGINAL_START_AT when the dragged item is a detached row" do
      original_at = zone.local(cutoff_date.year, cutoff_date.month, cutoff_date.day, 9, 0)
      current_at  = zone.local(cutoff_date.year, cutoff_date.month, cutoff_date.day, 14, 0)
      detached = event_sched.agenda_items.create!(
        agenda: agenda, kind: :event, name: "Standup",
        start_at: current_at, end_at: current_at + 30.minutes,
        detached_at: Time.current, original_start_at: original_at
      )
      new_start = zone.local(cutoff_date.year, cutoff_date.month, cutoff_date.day, 17, 0)
      allow(MonitorChannel).to receive(:broadcast_to)

      expect {
        patch :update, params: {
          id:          detached.id,
          scope:       :future,
          agenda_item: { start_at: new_start.to_i, end_at: (new_start + 30.minutes).to_i },
        }, format: :json
      }.to change { agenda.agenda_schedules.count }.by(1)

      expect(event_sched.reload.until_on).to eq(cutoff_date - 1)
      tail = agenda.agenda_schedules.where.not(id: event_sched.id).order(:created_at).last
      expect(tail.start_time.strftime("%H:%M")).to eq("17:00")
      expect(tail.starts_on).to eq(cutoff_date)
      expect(detached.reload).to have_attributes(
        agenda_schedule_id: tail.id, start_at: new_start, detached_at: nil, original_start_at: nil,
      )
      expect(MonitorChannel).to have_received(:broadcast_to).at_least(:once)
    end

    it "splits a monthly Nth-weekday series via a detached row drag" do
      # Pinned to a month whose next first Friday isn't the 1st, so the Thursday
      # before it is still that month's first Thursday.
      travel_to(Time.zone.local(2026, 11, 2, 12)) do
        # "The first Friday of every month at 9:30pm": one occurrence is detached Fri → Sat, then
        # that row is dragged Sat → Thu for this and following, so future first Fridays stop and
        # first Thursdays start.
        first_friday_of_month = (Date.current.beginning_of_month..Date.current.end_of_month).find { |d| d.wday == 5 } || Date.current.next_occurring(:friday)
        monthly = create(
          :agenda_schedule, agenda: agenda, name: "Game Night", kind: :event,
          start_time: "21:30", duration_minutes: 180,
          recurrence: { "freq" => "monthly", "by_set_pos" => 1, "by_day" => ["fri"] },
          starts_on: first_friday_of_month
        )

        # Detach next month's first Friday → next-day Saturday.
        target_friday = (first_friday_of_month >> 1).beginning_of_month
        target_friday += ((5 - target_friday.wday) % 7) # roll to that month's first Friday
        target_saturday = target_friday + 1
        detached = monthly.agenda_items.create!(
          agenda: agenda, kind: :event, name: "Game Night",
          start_at: zone.local(target_saturday.year, target_saturday.month, target_saturday.day, 21, 30),
          end_at:   zone.local(target_saturday.year, target_saturday.month, target_saturday.day, 21, 30) + 180.minutes,
          detached_at: Time.current,
          original_start_at: zone.local(target_friday.year, target_friday.month, target_friday.day, 21, 30)
        )
        monthly.add_excluded_date!(target_friday)

        # Drag detached Sat → Thu (= target_friday - 1, which is in the SAME
        # week so still the first Thursday of that month).
        target_thursday = target_friday - 1
        thu_start = zone.local(target_thursday.year, target_thursday.month, target_thursday.day, 16, 15)
        patch :update, params: {
          id:          detached.id,
          scope:       :future,
          agenda_item: { start_at: thu_start.to_i, end_at: (thu_start + 180.minutes).to_i },
        }, format: :json

        # Parent truncated, the dragged row now the new series' first.
        monthly.reload
        expect(monthly.until_on).to eq(target_friday - 1)
        expect(detached.reload).to have_attributes(start_at: thu_start, detached_at: nil)

        # Tail is "first Thursday of every month" at the new wall-clock.
        tail = agenda.agenda_schedules.where.not(id: monthly.id).order(:id).last
        expect(tail.recurrence_data[:freq].to_s).to eq("monthly")
        expect(tail.recurrence_data[:by_day]).to eq(["thu"])
        expect(tail.recurrence_data[:by_set_pos].to_i).to eq(1)
        expect(tail.starts_on).to eq(target_thursday)
        expect(tail.start_time.strftime("%H:%M")).to eq("16:15")

        # Sanity: tail matches the NEXT first Thursday, not first Friday.
        next_month_first = (target_friday >> 1).beginning_of_month
        next_first_thu = next_month_first + ((4 - next_month_first.wday) % 7)
        next_first_fri = next_month_first + ((5 - next_month_first.wday) % 7)
        expect(tail.matches?(next_first_thu)).to be true
        expect(tail.matches?(next_first_fri)).to be false
        # Parent does NOT match anything future.
        expect(monthly.matches?(next_first_fri)).to be false
      end
    end

    it "supports a second future-scope split after an earlier detach and future-split" do
      # Step 1: weekly Friday Game Night.
      friday = Date.current.beginning_of_week(:sunday) + 5
      weekly = create(
        :agenda_schedule, agenda: agenda, name: "Game Night", kind: :event,
        start_time: "21:30", duration_minutes: 180,
        recurrence: { "freq" => "weekly", "by_day" => ["fri"] },
        starts_on: friday
      )
      target_friday = friday + 14
      target_saturday = target_friday + 1

      # Step 2: "Just this event" moves target Friday → Saturday → detached row.
      detached = weekly.agenda_items.create!(
        agenda: agenda, kind: :event, name: "Game Night",
        start_at: zone.local(target_saturday.year, target_saturday.month, target_saturday.day, 21, 30),
        end_at:   zone.local(target_saturday.year, target_saturday.month, target_saturday.day, 21, 30) + 180.minutes,
        detached_at: Time.current,
        original_start_at: zone.local(target_friday.year, target_friday.month, target_friday.day, 21, 30)
      )
      weekly.add_excluded_date!(target_friday)

      # Step 3: "This and following" from the detached row → Thursday at new time.
      target_thursday = target_friday - 1
      thu_start = zone.local(target_thursday.year, target_thursday.month, target_thursday.day, 16, 15)
      patch :update, params: {
        id:          detached.id,
        scope:       :future,
        agenda_item: { start_at: thu_start.to_i, end_at: (thu_start + 180.minutes).to_i },
      }, format: :json

      # Verify: parent truncated, tail on Thursdays.
      weekly.reload
      expect(weekly.until_on).to eq(target_friday - 1)
      expect(detached.reload).to have_attributes(start_at: thu_start, detached_at: nil)
      tail = agenda.agenda_schedules.where.not(id: weekly.id).order(:created_at).last
      expect(tail.recurrence_data[:by_day]).to eq(["thu"])
      expect(tail.starts_on).to eq(target_thursday)
      expect(tail.start_time.strftime("%H:%M")).to eq("16:15")

      # Step 4: drag a FURTHER tail row to a different day, "this and following" again.
      next_thu = target_thursday + 7
      next_phantom = "p-#{tail.id}-#{next_thu.iso8601}"
      target_monday = next_thu + 4 # Mon (skipping Fri/Sat/Sun ahead)
      mon_start = zone.local(target_monday.year, target_monday.month, target_monday.day, 14, 0)

      patch :update, params: {
        id:          next_phantom,
        scope:       :future,
        agenda_item: { start_at: mon_start.to_i, end_at: (mon_start + 180.minutes).to_i },
      }, format: :json

      # Verify: tail truncated, tail2 on Mondays.
      tail.reload
      expect(tail.until_on).to eq(next_thu - 1)
      tail2 = agenda.agenda_schedules.where.not(id: [weekly.id, tail.id]).order(:created_at).last
      expect(tail2.recurrence_data[:by_day]).to eq(["mon"])
      expect(tail2.starts_on).to eq(target_monday)
      expect(tail2.start_time.strftime("%H:%M")).to eq("14:00")
    end

    it "still falls back to occurrence-only when the parent is already truncated past the detached row's original date" do
      # The parent series was already split previously — until_on is
      # BEFORE this detached row's original slot. "And following"
      # against a dead series has no future to walk forward, so we
      # gracefully degrade to a plain occurrence update.
      original_at = zone.local(cutoff_date.year, cutoff_date.month, cutoff_date.day, 9, 0)
      detached = event_sched.agenda_items.create!(
        agenda: agenda, kind: :event, name: "Standup",
        start_at: original_at + 5.hours, end_at: original_at + 5.hours + 30.minutes,
        detached_at: Time.current, original_start_at: original_at
      )
      event_sched.update!(until_on: cutoff_date - 5)
      new_start = original_at + 10.hours

      expect {
        patch :update, params: {
          id:          detached.id,
          scope:       :future,
          agenda_item: { start_at: new_start.to_i, end_at: (new_start + 30.minutes).to_i },
        }, format: :json
      }.not_to(change { agenda.agenda_schedules.count })

      # Detached row moved to the new time (occurrence-only behavior).
      detached.reload
      expect(detached.start_at.to_i).to eq(new_start.to_i)
    end
  end

  describe "GET #search" do
    def search_ids(**params)
      get :search, params: params, format: :json
      expect(response).to be_successful
      JSON.parse(response.body)["items"].map { |i| i["id"] }
    end

    it "returns matches scoped to the user's accessible agendas, never another user's" do
      match = create(:agenda_item, agenda: agenda, name: "Dentist visit", kind: :task, start_at: 2.months.ago)
      other = create(:agenda_item, agenda: agenda, name: "Grocery run", kind: :task, start_at: 2.months.ago)
      theirs = create(
        :agenda_item,
        agenda:   create(:agenda, user: create(:user)),
        name:     "Dentist visit",
        kind:     :task,
        start_at: 2.months.ago,
      )

      ids = search_ids(q: "dentist")
      expect(ids).to include(match.id.to_s)
      expect(ids).not_to include(other.id.to_s, theirs.id.to_s)
      expect(search_ids(q: "")).to eq([])
    end

    it "filters to items before the `before` parameter" do
      past = create(:agenda_item, agenda: agenda, name: "Dentist old", kind: :task, start_at: 60.days.ago)
      recent = create(:agenda_item, agenda: agenda, name: "Dentist recent", kind: :task, start_at: 5.days.ago)

      ids = search_ids(q: "dentist", before: 30.days.ago.iso8601)
      expect(ids).to include(past.id.to_s)
      expect(ids).not_to include(recent.id.to_s)
    end

    it "supports is: tokens" do
      completed = create(
        :agenda_item,
        agenda:       agenda,
        name:         "Refi paperwork",
        kind:         :task,
        start_at:     10.days.ago,
        completed_at: 9.days.ago,
      )
      create(:agenda_item, agenda: agenda, name: "Refi followup", kind: :task, start_at: 10.days.ago)

      expect(search_ids(q: "refi is:completed")).to eq([completed.id.to_s])
    end

    # The search modal reads `editable` off each hit to decide whether the details modal offers
    # Edit / Follow up, the same as hits taken from the aggregate payload.
    it "stamps editable on each hit" do
      own = create(:agenda_item, agenda: agenda, name: "Dentist mine", kind: :task, start_at: 2.months.ago)
      viewer_agenda = create(:agenda, user: create(:user))
      AgendaShare.create!(agenda: viewer_agenda, user: user, permission: :viewer)
      readonly = create(
        :agenda_item,
        agenda:   viewer_agenda,
        name:     "Dentist theirs",
        kind:     :task,
        start_at: 2.months.ago,
      )

      get :search, params: { q: "dentist" }, format: :json

      flags = JSON.parse(response.body)["items"].to_h { |i| [i["id"], i["editable"]] }
      expect(flags).to include(own.id.to_s => true, readonly.id.to_s => false)
    end
  end

  # An invite that arrived as a .ics on a calendar of his own. No API has this event, so the
  # answer is only kept on the row.
  describe "responding to an invite that came as mail" do
    let!(:item) {
      agenda.agenda_items.create!(
        kind:     :event,
        name:     "Interview: Acme",
        start_at: 1.hour.from_now,
        end_at:   2.hours.from_now,
        metadata: {
          "attendees"     => [
            { "email" => "rocco@ardesian.com", "self" => true, "response_status" => "needsAction" },
            { "email" => "erin@acme.test", "response_status" => "accepted" },
          ],
          "organizer"     => { "email" => "erin@acme.test" },
          "self_response" => "needsAction",
          "invite"        => {
            "uid"         => "booking-9f2",
            "sequence"    => 1,
            "replying_as" => "rocco@ardesian.com",
          },
        },
      )
    }

    it "marks the row answered and keeps the guest list, without emailing anyone", :aggregate_failures do
      expect {
        post :respond, params: { id: item.id, response: "declined" }, format: :json
      }.not_to(change { [ActionMailer::Base.deliveries.size, user.emails.count] })

      expect(response).to have_http_status(:ok)
      item.reload
      expect(item.self_response).to eq("declined")
      expect(item.attendees.find { |a| a["self"] }["response_status"]).to eq("declined")
      expect(item.attendees.pluck("email")).to eq(["rocco@ardesian.com", "erin@acme.test"])
      expect(item.name).to eq("Interview: Acme")
    end

    # `external_uid` is the calendar sync's own handle, and a row wearing one is a row a job note
    # refuses to write into.
    it "claims no upstream id for it" do
      post :respond, params: { id: item.id, response: "tentative" }, format: :json

      expect(item.reload.external_uid).to be_nil
      expect(item.status).to eq("tentative")
    end

    describe "one date of a weekly one" do
      let(:series) {
        agenda.agenda_schedules.create!(
          name: "Regroup", kind: :event, start_time: "13:00", duration_minutes: 30,
          starts_on: Date.new(2027, 1, 7), recurrence: { freq: :weekly, by_day: [:thu] },
          metadata: item.metadata
        )
      }
      let(:rows) { series.agenda_items.not_cancelled.reload }

      around { |example| travel_to(Time.utc(2027, 1, 6, 18)) { example.run } }

      def showing(on)
        agenda.reload.items_for_range(on, on).select { |each| each.name == "Regroup" }
      end

      it "stays one event once answered, whether or not it had a row yet", :aggregate_failures do
        near = series.agenda_items.sole
        post :respond, params: { id: near.id, response: "accepted" }, format: :json
        post :respond, params: { id: "p-#{series.id}-2027-01-21", response: "declined" }, format: :json
        series.reload.materialize_upcoming!

        expect(rows.map { |row| [row.occurrence_date.to_s, row.self_response] }).to contain_exactly(
          ["2027-01-07", "accepted"], ["2027-01-21", "declined"]
        )
        expect(showing(Date.new(2027, 1, 7)).size).to eq(1)
        expect(showing(Date.new(2027, 1, 21)).size).to eq(1)
      end

      it "still moves with its series, and goes when that date is called off", :aggregate_failures do
        post :respond, params: { id: series.agenda_items.sole.id, response: "accepted" }, format: :json

        series.reload.update!(start_time: "15:00")
        expect(rows.sole).to have_attributes(start_at: series.occurrence_start_at(Date.new(2027, 1, 7)))
        expect(rows.sole.self_response).to eq("accepted")

        series.add_excluded_date!(Date.new(2027, 1, 7))
        expect(series.agenda_items.not_cancelled.reload).to be_empty
      end
    end
  end

  describe "on a Google-synced agenda" do
    let(:google_account) {
      GoogleAccount.create!(user: user, email: "me@example.com", access_token: "t", refresh_token: "r")
    }
    let(:gcal_agenda) {
      create(:agenda, user: user, source: :google, external_id: "cal-1", google_account: google_account)
    }
    let(:local_agenda) { create(:agenda, user: user) }
    let(:api) { instance_double(Oauth::GoogleApi) }

    before { allow(Oauth::GoogleApi).to receive(:for_account).and_return(api) }

    def google_error(code)
      response = instance_double(RestClient::Response, code: code, body: "{}", request: nil)
      klass = {
        403 => RestClient::Forbidden,
        404 => RestClient::NotFound,
        429 => RestClient::TooManyRequests,
      }[code] || RestClient::BadRequest
      klass.new(response)
    end

    def synced_event(**attrs)
      gcal_agenda.agenda_items.create!(
        kind:     :event,
        name:     "Synced",
        start_at: 1.hour.from_now,
        end_at:   2.hours.from_now,
        **attrs,
      )
    end

    # POST /agenda_items/:id/respond mirrors the account's responseStatus to Google, then writes
    # self_response and the updated attendees back to the row.
    describe "responding to an invite" do
      let!(:item) {
        synced_event(
          external_uid: "uid-rsvp-1",
          metadata:     {
            "attendees"     => [
              { "email" => "me@example.com", "self" => true, "response_status" => "needsAction" },
              { "email" => "boss@example.com", "response_status" => "accepted" },
            ],
            "organizer"     => { "email" => "boss@example.com" },
            "self_response" => "needsAction",
          },
        )
      }

      it "mirrors an accept to Google with the updated attendees list" do
        expect(api).to receive(:patch_event) { |cal_id, evt_id, body|
          expect([cal_id, evt_id]).to eq(["cal-1", "uid-rsvp-1"])
          self_attendee = body[:attendees].find { |a| a[:email] == "me@example.com" }
          expect(self_attendee[:responseStatus]).to eq("accepted")
          { etag: %("e1") }
        }

        post :respond, params: { id: item.id, response: "accepted" }, format: :json

        expect(response).to have_http_status(:ok)
        expect(item.reload.self_response).to eq("accepted")
        expect(item.status).to eq("confirmed")
      end

      it "flips status to tentative, and keeps a declined row confirmed so it stays visible" do
        allow(api).to receive(:patch_event).and_return({})

        post :respond, params: { id: item.id, response: "tentative" }, format: :json
        expect(item.reload.status).to eq("tentative")
        expect(item.self_response).to eq("tentative")

        post :respond, params: { id: item.id, response: "declined" }, format: :json
        expect(item.reload).to be_declined
        expect(item.status).to eq("confirmed")
      end

      it "takes the date off its series, so no second copy of it is made", :aggregate_failures do
        allow(api).to receive(:patch_event).and_return({})
        date = Time.current.in_time_zone(user.timezone).to_date + 1
        series = gcal_agenda.agenda_schedules.create!(
          name: "Standup", kind: :event, start_time: "09:00", duration_minutes: 15, starts_on: date,
          recurrence: { freq: :daily }, external_uid: "uid-series", metadata: item.metadata
        )
        allow(GoogleCalendar::ItemMirror).to receive(:instance_id).and_return("uid-series_1")
        row = series.agenda_items.order(:start_at).first

        post :respond, params: { id: row.id, response: "accepted" }, format: :json
        series.reload.materialize_upcoming!

        expect(row.reload).to have_attributes(external_uid: "uid-series_1", self_response: "accepted")
        expect(row).to be_detached
        expect(series.agenda_items.not_cancelled.where(start_at: row.start_at)).to eq([row])
      end

      it "rejects unknown response values, and RSVPs on a local agenda" do
        post :respond, params: { id: item.id, response: "snoozed" }, format: :json
        expect(response).to have_http_status(:unprocessable_entity)

        local_item = local_agenda.agenda_items.create!(
          kind:     :event,
          name:     "Local",
          start_at: 1.hour.from_now,
          end_at:   2.hours.from_now,
        )
        post :respond, params: { id: local_item.id, response: "accepted" }, format: :json
        expect(response).to have_http_status(:unprocessable_entity)
      end
    end

    describe "mirroring an edit to Google first" do
      let!(:item) { synced_event(external_uid: "uid-mf-1", external_etag: %("e0")) }

      it "leaves the local row untouched when Google PATCH is rejected, and returns 422 with the reason" do
        allow(api).to receive(:patch_event).and_raise(google_error(403))

        patch :update, params: { id: item.id, agenda_item: { name: "Renamed" } }, format: :json

        expect(response).to have_http_status(:unprocessable_entity)
        expect(JSON.parse(response.body)["errors"]).to be_present
        expect(item.reload.name).to eq("Synced")
      end

      it "captures the response etag when Google accepts the PATCH" do
        allow(api).to receive(:patch_event).and_return({ etag: %("etag-new"), updated: "2026-05-23T12:00:00Z" })

        patch :update, params: { id: item.id, agenda_item: { name: "Renamed" } }, format: :json

        expect(response).to be_successful
        expect(item.reload.name).to eq("Renamed")
        expect(item.external_etag).to eq(%("etag-new"))
      end

      it "refuses to change an event's kind" do
        patch :update, params: { id: item.id, agenda_item: { kind: "task", name: "Synced" } }, format: :json

        expect(response).to have_http_status(:unprocessable_entity)
        expect(item.reload.kind).to eq("event")
      end

      it "renders 503 when the advisory lock can't be acquired" do
        allow(Agenda).to receive(:with_advisory_lock_result).and_return(WithAdvisoryLock::Result.new(false))

        patch :update, params: { id: item.id, agenda_item: { name: "Renamed" } }, format: :json

        expect(response).to have_http_status(:service_unavailable)
        expect(item.reload.name).to eq("Synced")
      end
    end

    # The app's queue sends a 5xx again, and drops a 4xx with a message.
    it "answers 502 when Google might take the same edit later" do
      item = synced_event(external_uid: "uid-later")
      allow(api).to receive(:patch_event).and_raise(google_error(429))

      patch :update, params: { id: item.id, agenda_item: { name: "Renamed" } }, format: :json

      expect(response).to have_http_status(:bad_gateway)
    end

    describe "moving one event to another Google calendar" do
      let(:zone) { ActiveSupport::TimeZone[user.timezone] }
      let(:target) {
        create(:agenda, user: user, source: :google, external_id: "cal-2", google_account: google_account)
      }

      def move(id, **attrs)
        patch :update, params: {
          id: id, scope: :occurrence, agenda_item: { agenda_id: target.id, **attrs },
        }, as: :json
      end

      it "moves it on Google too, with the edits made to it", :aggregate_failures do
        item = synced_event(external_uid: "uid-move")
        expect(api).to receive(:patch_event).with("cal-1", "uid-move", { summary: "Renamed" }).and_return({})
        expect(api).to receive(:move_event).with("cal-1", "uid-move", "cal-2").and_return({ etag: "moved" })

        move(item.id, name: "Renamed")

        expect(response).to be_successful
        expect(item.reload).to have_attributes(
          agenda_id: target.id, name: "Renamed", external_uid: "uid-move", external_etag: "moved",
        )
      end

      it "leaves it where it was when Google won't move it", :aggregate_failures do
        item = synced_event(external_uid: "uid-move")
        allow(api).to receive(:move_event).and_raise(google_error(403))

        move(item.id)

        expect(response).to have_http_status(:unprocessable_entity)
        expect(item.reload.agenda_id).to eq(gcal_agenda.id)
      end

      describe "from a series" do
        let(:day) { zone.today + 3 }
        let(:sched) {
          gcal_agenda.agenda_schedules.create!(
            kind: :event, name: "Standup", start_time: "09:00", starts_on: zone.today,
            duration_minutes: 30, recurrence: { freq: :daily }, external_uid: "evt-series"
          )
        }

        before do
          allow(api).to receive(:list_event_instances).and_return(
            {
              items: [
                {
                  id:                "evt-series_1",
                  originalStartTime: { dateTime: sched.occurrence_start_at(day).iso8601 },
                },
              ],
            },
          )
          allow(api).to receive(:insert_event).and_return({ id: "copy", etag: "new" })
        end

        it "makes the one date again there and takes it off the series", :aggregate_failures do
          expect(api).to receive(:patch_event).with("cal-1", "evt-series_1", { status: "cancelled" })

          move("p-#{sched.id}-#{day.iso8601}")

          expect(response).to be_successful
          expect(target.agenda_items.sole).to have_attributes(
            name: "Standup", external_uid: "copy", agenda_schedule_id: nil,
            start_at: sched.occurrence_start_at(day),
          )
          expect(sched.reload).to be_excluded(day)
        end

        it "takes the copy back when the date can't come off the series", :aggregate_failures do
          allow(api).to receive(:patch_event).and_raise(google_error(403))
          expect(api).to receive(:delete_event).with("cal-2", "copy")

          move("p-#{sched.id}-#{day.iso8601}")

          expect(response).to have_http_status(:unprocessable_entity)
          expect(target.agenda_items).to be_empty
          expect(sched.reload).not_to be_excluded(day)
        end

        it "won't drop the people Google has on it", :aggregate_failures do
          sched.update!(metadata: { attendees: [{ email: "boss@example.com" }] })

          move("p-#{sched.id}-#{day.iso8601}")

          expect(response).to have_http_status(:unprocessable_entity)
          expect(api).not_to have_received(:insert_event)
        end
      end
    end

    describe "restoring one date of a series" do
      let(:zone) { ActiveSupport::TimeZone[user.timezone] }
      let(:day) { zone.today + 3 }
      let(:sched) {
        gcal_agenda.agenda_schedules.create!(
          kind: :event, name: "Standup", start_time: "09:00", starts_on: zone.today,
          duration_minutes: 30, recurrence: { freq: :daily, excluded_dates: [day.iso8601] },
          external_uid: "evt-series"
        )
      }
      let!(:item) {
        synced_event(
          name: "Moved", agenda_schedule: sched, external_uid: "evt-series_1",
          start_at: sched.occurrence_start_at(day) + 4.hours,
          end_at: sched.occurrence_end_at(day) + 4.hours,
          detached_at: Time.current, original_start_at: sched.occurrence_start_at(day),
        )
      }

      it "puts the series' name and time back on Google rather than cancelling the date", :aggregate_failures do
        body = nil
        allow(api).to receive(:patch_event) { |_calendar, _id, sent|
          body = sent
          {}
        }

        post :restore, params: { id: item.id }, format: :json

        expect(response).to have_http_status(:no_content)
        expect(body).to include(summary: "Standup")
        expect(body[:start]).to include(dateTime: sched.occurrence_start_at(day).iso8601)
        expect(sched.reload).not_to be_excluded(day)
        expect(AgendaItem.exists?(item.id)).to be(false)
      end

      it "keeps the changed date when Google refuses", :aggregate_failures do
        allow(api).to receive(:patch_event).and_raise(google_error(403))

        post :restore, params: { id: item.id }, format: :json

        expect(response).to have_http_status(:unprocessable_entity)
        expect(sched.reload).to be_excluded(day)
        expect(AgendaItem.exists?(item.id)).to be(true)
      end
    end

    describe "changing this and the following dates" do
      let(:zone) { ActiveSupport::TimeZone[user.timezone] }
      let(:day) { zone.today + 3 }

      def change_following(sched, start_at, end_at)
        sent = nil
        allow(api).to receive(:patch_event).and_return({})
        allow(api).to receive(:insert_event) { |_calendar, body|
          sent = body
          { id: "tail", etag: "t" }
        }
        patch :update, params: {
          id: "p-#{sched.id}-#{day.iso8601}", scope: :future,
          agenda_item: { start_at: start_at.to_i, end_at: end_at.to_i },
        }, as: :json
        expect(response).to be_successful
        sent
      end

      def google_series(**attrs)
        gcal_agenda.agenda_schedules.create!(
          kind: :event, name: "Standup", start_time: "09:00", starts_on: zone.today,
          duration_minutes: 30, recurrence: { freq: :daily }, external_uid: "evt-series", **attrs
        )
      end

      it "gives Google the zone of the new series, which it won't take without" do
        at = zone.local(day.year, day.month, day.day, 11)
        sent = change_following(google_series, at, at + 30.minutes)

        expect(sent[:start]).to eq({ dateTime: at.iso8601, timeZone: zone.tzinfo.name })
      end

      it "leaves the series whole when Google won't end the old one", :aggregate_failures do
        sched = google_series
        at = zone.local(day.year, day.month, day.day, 11)
        allow(api).to receive_messages(insert_event: { id: "tail", etag: "t" }, delete_event: nil)
        allow(api).to receive(:patch_event).and_raise(google_error(403))

        patch :update, params: {
          id: "p-#{sched.id}-#{day.iso8601}", scope: :future,
          agenda_item: { start_at: at.to_i, end_at: (at + 30.minutes).to_i },
        }, as: :json

        expect(response).to have_http_status(:unprocessable_entity)
        expect(api).to have_received(:delete_event).with("cal-1", "tail")
        expect(gcal_agenda.agenda_schedules.reload).to eq([sched])
        expect(sched.reload.until_on).to be_nil
      end

      it "gives an all-day one as dates", :aggregate_failures do
        sched = google_series(all_day: true, start_time: "00:00", duration_minutes: 1440)
        sent = change_following(sched, day.in_time_zone(zone), (day + 1).in_time_zone(zone))

        expect(sent[:start]).to eq({ date: day.iso8601 })
        expect(sent[:end]).to eq({ date: (day + 1).iso8601 })
      end
    end

    describe "deleting a non-recurring event" do
      let!(:item) { synced_event(external_uid: "uid-d-1") }

      it "keeps the local row when Google refuses the delete" do
        allow(api).to receive(:delete_event).and_raise(google_error(403))

        delete :destroy, params: { id: item.id }, format: :json

        expect(response).to have_http_status(:unprocessable_entity)
        expect(AgendaItem.exists?(item.id)).to be(true)
      end

      it "treats 404 from Google as success, since it is already gone upstream" do
        allow(api).to receive(:delete_event).and_raise(google_error(404))

        delete :destroy, params: { id: item.id }, format: :json

        expect(response).to have_http_status(:no_content)
        expect(AgendaItem.exists?(item.id)).to be(false)
      end
    end

    describe "moving a recurring occurrence to a local agenda" do
      let(:sched) {
        gcal_agenda.agenda_schedules.create!(
          kind:             :event,
          name:             "Standup",
          start_time:       "09:00",
          starts_on:        Date.current - 7,
          duration_minutes: 30,
          recurrence:       { freq: "daily" },
          external_uid:     "evt-series-1",
        )
      }
      let!(:item) {
        synced_event(name: "Standup", agenda_schedule: sched, external_uid: "evt-series-1_inst-1")
      }

      def move_occurrence(id)
        patch :update, params: {
          id:          id,
          scope:       "occurrence",
          agenda_item: { agenda_id: local_agenda.id, name: "Standup" },
        }, format: :json
      end

      it "cancels that occurrence upstream and decouples the row, excluding its date from the series" do
        occurrence_date = item.occurrence_date
        expect(api).to receive(:patch_event).with("cal-1", "evt-series-1_inst-1", { status: "cancelled" })

        move_occurrence(item.id)

        expect(response).to be_successful
        expect(item.reload.agenda_id).to eq(local_agenda.id)
        expect(item.agenda_schedule_id).to be_nil
        expect(item.external_uid).to be_nil
        expect(sched.reload.excluded_dates.map(&:to_s)).to include(occurrence_date.to_s)
      end

      it "doesn't move the row when Google rejects the cancel" do
        allow(api).to receive(:patch_event).and_raise(google_error(403))

        move_occurrence(item.id)

        expect(response).to have_http_status(:unprocessable_entity)
        expect(item.reload.agenda_id).to eq(gcal_agenda.id)
        expect(item.external_uid).to eq("evt-series-1_inst-1")
        expect(sched.reload.excluded_dates).to be_empty
      end

      it "uses list_event_instances to resolve a phantom occurrence id" do
        item.destroy
        allow(api).to receive(:list_event_instances).and_return({
          items: [{ id: "evt-series-1_RESOLVED", originalStartTime: { dateTime: "#{Date.current.iso8601}T09:00:00Z" } }],
        })
        expect(api).to receive(:patch_event).with("cal-1", "evt-series-1_RESOLVED", { status: "cancelled" })

        move_occurrence("p-#{sched.id}-#{Date.current.iso8601}")

        expect(response).to be_successful
      end
    end

    describe "editing or moving a whole series" do
      let(:sched) {
        gcal_agenda.agenda_schedules.create!(
          kind:             :event,
          name:             "Weekly",
          start_time:       "09:00",
          starts_on:        Date.current,
          duration_minutes: 30,
          recurrence:       { freq: "weekly", by_day: %w[mon wed fri] },
          external_uid:     "evt-series",
        )
      }
      let!(:item) { synced_event(name: "Weekly", agenda_schedule: sched, external_uid: "evt-series_inst-1") }

      def move_series_to(target)
        patch :update, params: {
          id:          item.id,
          scope:       "series",
          agenda_item: { agenda_id: target.id, name: "Weekly" },
        }, format: :json
      end

      it "pushes a serialized RRULE upstream when the recurrence changes" do
        received_body = nil
        allow(api).to receive(:patch_event) { |_cal, _id, body|
          received_body = body
          { etag: %("e-new"), updated: "2026-05-23T12:00:00Z" }
        }

        patch :update, params: {
          id:              item.id,
          scope:           "series",
          agenda_item:     { name: "Weekly" },
          agenda_schedule: {
            name:       "Weekly",
            kind:       :event,
            start_time: "09:00",
            starts_on:  sched.starts_on.iso8601,
            recurrence: { freq: "weekly", by_day: %w[mon tue wed] },
          },
        }, format: :json

        expect(response).to be_successful
        expect(received_body[:recurrence].first).to match(/FREQ=WEEKLY/)
      end

      it "calls events.move and re-parents locally for a same-account Google move" do
        same_account = create(
          :agenda,
          user:           user,
          source:         :google,
          external_id:    "cal-2",
          google_account: google_account,
        )
        allow(api).to receive(:patch_event).and_return({})
        expect(api).to receive(:move_event).with("cal-1", "evt-series", "cal-2").and_return(
          { etag: %("e-moved"), updated: "2026-05-23T12:00:00Z" },
        )

        move_series_to(same_account)

        expect(response.status).to be_in([200, 204])
        expect(sched.reload.agenda_id).to eq(same_account.id)
        expect(sched.external_etag).to eq(%("e-moved"))
      end

      it "refuses a cross-source move with 422 and a cross-account one too" do
        other_account = GoogleAccount.create!(
          user:          user,
          email:         "other@example.com",
          access_token:  "t2",
          refresh_token: "r2",
        )
        other_calendar = create(
          :agenda,
          user:           user,
          source:         :google,
          external_id:    "cal-other",
          google_account: other_account,
        )
        allow(api).to receive(:patch_event).and_return({})

        move_series_to(local_agenda)
        expect(response).to have_http_status(:unprocessable_entity)

        move_series_to(other_calendar)
        expect(response).to have_http_status(:unprocessable_entity)

        expect(sched.reload.agenda_id).to eq(gcal_agenda.id)
      end
    end

    describe "moving a local task in" do
      let(:task) { local_agenda.agenda_items.create!(kind: :task, name: "Buy milk", start_at: 1.hour.from_now) }

      it "refuses it while it is still a task" do
        patch :update, params: {
          id:          task.id,
          agenda_item: { agenda_id: gcal_agenda.id, kind: "task", name: "Buy milk" },
        }, format: :json

        expect(response).to have_http_status(:unprocessable_entity)
        expect(task.reload.agenda_id).to eq(local_agenda.id)
      end

      # With no kind sent, the task's own kind would otherwise carry into the Google agenda.
      it "makes it an event on an occurrence move" do
        allow(api).to receive(:insert_event).and_return({ id: "new-uid", etag: %("e1") })

        patch :update, params: {
          id:          task.id,
          scope:       "occurrence",
          agenda_item: { agenda_id: gcal_agenda.id, name: "Buy milk" },
        }, format: :json

        expect(response).to be_successful
        expect(task.reload.kind).to eq("event")
        expect(task.agenda_id).to eq(gcal_agenda.id)
      end
    end
  end

  describe "turning repeating on and off" do
    let(:zone) { ActiveSupport::TimeZone[user.timezone] }
    let(:day) { zone.today + 1 }
    let(:start) { zone.local(day.year, day.month, day.day, 16) }
    let(:item) {
      create(:agenda_item, agenda: agenda, name: "Swim", kind: :event, start_at: start, end_at: start + 1.hour)
    }

    def schedule_body(**changes)
      {
        name: "Swim", kind: :event, start_time: "16:00", duration_minutes: 60,
        starts_on: day.iso8601, recurrence: { freq: :daily }, **changes
      }
    end

    def item_body(**changes)
      { name: "Swim", start_at: start.to_i, end_at: (start + 1.hour).to_i, **changes }
    end

    it "makes a one-time event the first date of a series, on the row it had", :aggregate_failures do
      patch :update, params: { id: item.id, agenda_item: item_body, agenda_schedule: schedule_body }, format: :json

      expect(response).to be_successful
      schedule = agenda.agenda_schedules.sole
      expect(item.reload.agenda_schedule).to eq(schedule)
      expect(agenda.agenda_items.where(start_at: start).count).to eq(1)
      expect(schedule).to be_matches(day + 3)
    end

    it "leaves the event as it was when the rule can't be saved", :aggregate_failures do
      body = schedule_body(recurrence: { freq: :never })
      patch :update, params: { id: item.id, agenda_item: item_body(name: "Dive"), agenda_schedule: body }, format: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(item.reload).to have_attributes(name: "Swim", agenda_schedule_id: nil)
      expect(agenda.agenda_schedules).to be_empty
    end

    it "drops the row when its day isn't one the rule lands on" do
      other_day = Date::ABBR_DAYNAMES[(day.wday + 2) % 7].downcase
      body = schedule_body(recurrence: { freq: :weekly, by_day: [other_day] })
      patch :update, params: { id: item.id, agenda_item: item_body, agenda_schedule: body }, format: :json

      expect(response).to be_successful
      expect(agenda.agenda_items.where(start_at: start)).to be_empty
    end

    it "stops a series at one of its dates and keeps that date", :aggregate_failures do
      schedule = create(:agenda_schedule, agenda: agenda, **schedule_body, starts_on: day)
      third = day + 2
      at = zone.local(third.year, third.month, third.day, 16)
      patch :update, params: {
        id: "p-#{schedule.id}-#{third.iso8601}", scope: :series,
        agenda_item:     { name: "Last swim", start_at: at.to_i, end_at: (at + 1.hour).to_i },
        agenda_schedule: schedule_body(recurrence: { freq: :never }),
      }, format: :json

      expect(response).to be_successful
      expect(agenda.agenda_items.find_by(start_at: at)).to have_attributes(name: "Last swim", agenda_schedule_id: nil)
      expect(schedule.reload).to be_matches(day + 1)
      expect([third, third + 1].map { |date| schedule.matches?(date) }).to eq([false, false])
    end

    it "turns down either on a Google calendar", :aggregate_failures do
      google = create(:agenda, user: user, source: :google, external_id: "g-1")
      event = create(:agenda_item, agenda: google, name: "Swim", kind: :event, start_at: start, end_at: start + 1.hour)
      patch :update, params: { id: event.id, agenda_item: item_body, agenda_schedule: schedule_body }, format: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(event.reload.agenda_schedule_id).to be_nil
    end
  end
end

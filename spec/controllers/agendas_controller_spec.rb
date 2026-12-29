require "rails_helper"

RSpec.describe AgendasController, type: :controller do
  # `perceived_today` rolls at 3am, so between midnight and 3am an item built for "today" lands
  # on the previous day. Pin an unambiguous hour (a Wednesday).
  around { |example| travel_to(Time.zone.parse("2026-07-15 16:00 UTC")) { example.run } }

  let(:user) { create(:user) }
  let!(:agenda) { create(:agenda, user: user) }

  before { sign_in user }

  describe "the JSON payloads" do
    it "aggregates the day across own and shared agendas", :aggregate_failures do
      local_today = ActiveSupport::TimeZone[user.timezone].now.beginning_of_day
      other = create(:agenda, user: user)
      shared = create(:agenda, user: create(:user), name: "Team")
      AgendaShare.create!(agenda: shared, user: user, permission: :viewer)
      items = [agenda, other, shared].map.with_index { |a, i|
        create(:agenda_item, agenda: a, kind: :task, start_at: local_today + (9 + i).hours)
      }

      get :day, params: { date: Date.current.to_s }, format: :json

      expect(response).to be_successful
      body = JSON.parse(response.body)
      expect(body["date"]).to eq(Date.current.to_s)
      expect(body["days"].length).to eq(2)
      expect(body["carry_over"]).to be_an(Array)
      expect(body["days"][0]["items"].map { |i| i["id"] }).to include(*items.map { |i| i.id.to_s })
      expect(body["agendas"].map { |a| a["id"] }).to include(shared.id)
    end

    it "respects ?days=N to extend the lookahead, and /week returns 8 days" do
      get :day, params: { date: Date.current.to_s, days: 7 }, format: :json
      expect(JSON.parse(response.body)["days"].length).to eq(8)

      get :week, format: :json
      body = JSON.parse(response.body)
      expect(body["days"].length).to eq(8)
      expect(body["carry_over"]).to be_an(Array)
    end

    it "answers a date 100 years out with phantoms, persisting no rows" do
      schedule = create(
        :agenda_schedule,
        agenda:     agenda,
        starts_on:  Date.current,
        recurrence: { "freq" => "daily" },
      )

      expect {
        get :day, params: { date: (Date.current + 100.years).to_s }, format: :json
      }.not_to change(AgendaItem, :count)

      ids = JSON.parse(response.body)["days"][0]["items"].map { |i| i["id"] }
      expect(ids).to include(start_with("p-#{schedule.id}-"))
    end
  end

  describe "the pages" do
    render_views

    # The selectors are what the page scripts (search.js, the filter panel, the add modal) query.
    it "renders the day page with the hooks its scripts read", :aggregate_failures do
      create(:agenda_schedule, agenda: agenda, starts_on: Date.current, recurrence: { "freq" => "daily" })

      get :day

      expect(response).to be_successful
      body = response.body
      %w[task event].each { |kind| expect(body).to include(%(data-completed-kind="#{kind}")) }
      expect(body).not_to include(%(data-completed-kind="invocation"))
      expect(body).to match(/class="kind-btn active"\s+data-kind="event"/)
      expect(body).to include('id="agenda-search"')
      expect(body).to match(%r{data-search-url="[^"]*/agenda_items/search"})
      expect(body).to match(/class="agenda-search-btn"[^>]*data-modal="#agenda-search"/)
      %w[data-search-input data-search-results data-search-status].each do |attr|
        expect(body).to include(attr), "missing selector: #{attr}"
      end
      %w[future past].each do |section|
        expect(body).to include(
          %(data-search-section="#{section}"),
          %(data-search-items="#{section}"),
        )
      end
    end

    # The month and week pages are data-free shells: AgendaStore hydrates items client-side from
    # /agenda/sync/bootstrap, so no item name may appear in the server render.
    it "renders a data-free month shell for the current or the requested month", :aggregate_failures do
      create(
        :agenda_schedule,
        agenda:     agenda,
        name:       "Kumquat Review",
        recurrence: { "freq" => "daily" },
        starts_on:  Date.current,
      )
      create(
        :agenda_item,
        agenda:   agenda,
        name:     "Conference",
        kind:     :event,
        all_day:  true,
        start_at: Date.current.beginning_of_day,
        end_at:   Date.current.end_of_day,
      )

      get :cal_month
      expect(response.body).to include(Date.current.strftime("%B %Y"))

      get :cal_month, params: { month: "2026-07" }

      body = response.body
      expect(body).to include("July 2026", "cal-month-grid")
      expect(body).not_to match(%r{<h1[^>]*>Calendar</h1>})
      # Monday of the week holding Jul 1 to Sunday of the week holding Jul 31.
      expect(body).to include('data-month-start="2026-06-29"', 'data-month-end="2026-08-02"')

      # The mobile infinite-scroll scaffold: one block, only a down loader.
      expect(body).to include("data-month-stack", "data-month-block", 'data-month-iso="2026-07"')
      expect(body).to include("data-block-header", 'data-month-loader="down"')
      expect(body).not_to include('data-month-loader="up"')

      # Distinct from the iOS day PWA's manifest, so both can be installed.
      expect(body).to include("/agenda_calendar.webmanifest", "/agenda/grid")
      expect(body).not_to match(%r{rel="manifest"\s+href="/agenda\.webmanifest"})

      expect(body).to include('class="cal-month-cell-items"', "data-items-container", "data-month-allday-seeds")
      expect(body).not_to include("Kumquat Review", "Conference")
    end

    it "renders a data-free week grid, Monday-anchored, with today marked", :aggregate_failures do
      now = ActiveSupport::TimeZone[user.timezone].now.beginning_of_day
      create(:agenda_item, agenda: agenda, kind: :task, start_at: now + 10.hours, name: "INSIDE WINDOW")
      create(
        :agenda_item,
        agenda:   agenda,
        kind:     :event,
        start_at: now + 11.hours,
        end_at:   now + 12.hours,
        name:     "SOLID EVENT",
      )

      get :cal_week, params: { date: "2026-07-15" }

      expect(response).to be_successful
      body = response.body
      expect(body).to include("cal-week-grid", 'data-week-start="2026-07-13"', 'data-week-end="2026-07-19"')
      expect(body).to include('data-day-start-hour="3"', "cal-week-header-day is-today")
      expect(body).to include('class="cal-week-seeds hidden"')
      expect(body).not_to match(/cal-week-seed\s+agenda-item-data/)
      expect(body).not_to include("INSIDE WINDOW", "SOLID EVENT", "data-cold-start")
    end

    it "marks the day before as today until 3am, in Month and Week alike" do
      travel_to(ActiveSupport::TimeZone[user.timezone].local(2026, 7, 16, 1, 15))
      get :cal_month
      marked = Nokogiri::HTML(response.body).css(".cal-month-cell.is-today, .cal-week-column.is-today")
      expect(marked.pluck("data-date")).to eq(["2026-07-15", "2026-07-15"])
    end

    it "renders the management list and the new and edit forms" do
      get :index
      expect(response).to be_successful
      get :new
      expect(response).to be_successful
      get :edit, params: { id: agenda.id }
      expect(response).to be_successful
    end

    # `register` in agenda.js runs on every /agenda page load, and a redirect to the login would
    # make it reject.
    it "serves the service worker before login, as uncached javascript" do
      session.delete(:current_user_id)
      cookies.delete(:current_user_id)

      get :service_worker

      expect(response).to be_successful
      expect(response.media_type).to eq("application/javascript")
      expect(response.headers["Cache-Control"]).to include("max-age=0", "must-revalidate")
    end
  end

  it "creates a default agenda for a user with zero when they hit /agenda or /agenda/month" do
    [:day, :cal_month].each do |action|
      user.agendas.destroy_all
      get action
      expect(response).to be_successful
      expect(user.agendas.reload.pluck(:name)).to eq([user.username]), action.to_s
    end
  end

  # Legacy /agenda/calendar and /agenda/cal/* redirect at the routing layer, so deep links
  # survive without an action hop.
  it "resolves the canonical agenda routes" do
    expect(day_path).to eq("/agenda")
    expect(week_path).to eq("/agenda/week")
    expect(cal_month_path).to eq("/agenda/month")
    expect(cal_week_path).to eq("/agenda/grid")
    expect(manage_agenda_path).to eq("/agenda/manage")
    expect(Rails.application.routes.recognize_path("/agenda/grid")).to eq(
      controller: "agendas",
      action:     "cal_week",
    )
  end

  describe "POST #test_push" do
    it "fires a single push to the user's :agenda subscription" do
      expect(WebPushNotifications).to receive(:send_to).with(user, kind_of(Hash), channel: :agenda)
      post :test_push
      expect(response).to have_http_status(:no_content)
    end
  end

  describe "POST #create" do
    it "creates a new agenda, persisting notification toggles" do
      expect {
        post :create, params: {
          agenda: {
            name:                 "Work",
            notification_setting: {
              notify_task_oneoff:       "0",
              notify_task_recurring:    "1",
              notify_event_oneoff:      "0",
              notify_invocation_oneoff: "1",
            },
          },
        }, format: :json
      }.to change(Agenda, :count).by(1)
      expect(response).to be_successful

      setting = AgendaNotificationSetting.find_by(user: user, agenda: Agenda.find_by(name: "Work"))
      expect(setting).to have_attributes(
        notify_task_oneoff:       false,
        notify_task_recurring:    true,
        notify_event_oneoff:      false,
        notify_invocation_oneoff: true,
      )
    end
  end

  describe "PATCH #update" do
    it "updates, upserts notification toggles and broadcasts" do
      expect(MonitorChannel).to receive(:broadcast_to).with(user, hash_including(id: :agenda))
      patch :update, params: {
        id:     agenda.id,
        agenda: {
          name:                 "Renamed",
          notification_setting: { notify_task_oneoff: "0", notify_event_recurring: "0" },
        },
      }, format: :json

      expect(agenda.reload.name).to eq("Renamed")
      setting = AgendaNotificationSetting.find_by(user: user, agenda: agenda)
      expect(setting).to have_attributes(notify_task_oneoff: false, notify_event_recurring: false)
    end

    it "refuses to change an agenda's source after creation" do
      account = GoogleAccount.create!(
        user:          user,
        email:         "x@example.com",
        access_token:  "t",
        refresh_token: "r",
      )
      google = create(:agenda, user: user, source: :google, external_id: "cal-x", google_account: account)

      patch :update, params: { id: google.id, agenda: { source: "user" } }, format: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(google.reload.source).to eq("google")
    end
  end

  describe "for a co-owner" do
    let(:shared) { create(:agenda, name: "Ours") }

    before { AgendaShare.create!(agenda: shared, user: user, permission: :owner) }

    it "renames it but can't delete it" do
      patch :update, params: { id: shared.id, agenda: { name: "Family" } }, format: :json
      expect(shared.reload.name).to eq("Family")
      expect { delete :destroy, params: { id: shared.id }, format: :json }.to raise_error(ActionController::RoutingError)
    end

    it "refuses an editor" do
      shared.agenda_shares.sole.update!(permission: :editor)
      patch :update, params: { id: shared.id, agenda: { name: "Family" } }, format: :json
      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "DELETE #destroy" do
    it "tells the people on it" do
      friend = create(:user)
      AgendaShare.create!(agenda: agenda, user: friend, permission: :viewer)
      allow(Agenda).to receive(:signal!)
      delete :destroy, params: { id: agenda.id }, format: :json
      expect(Agenda).to have_received(:signal!).with(contain_exactly(user.id, friend.id))
    end

    it "removes the agenda" do
      expect { delete :destroy, params: { id: agenda.id } }.to change(Agenda, :count).by(-1)
    end
  end

  describe "POST #resync" do
    it "clears watch_failed_at and enqueues a sync for a Google agenda" do
      account = GoogleAccount.create!(
        user:          user,
        email:         "r@example.com",
        access_token:  "t",
        refresh_token: "r",
      )
      google = create(
        :agenda,
        user:            user,
        source:          :google,
        external_id:     "cal-r",
        google_account:  account,
        watch_failed_at: 1.hour.ago,
      )
      allow(GoogleCalendarSyncWorker).to receive(:perform_async)

      post :resync, params: { id: google.id }

      expect(response).to have_http_status(:accepted)
      expect(google.reload.watch_failed_at).to be_nil
      expect(GoogleCalendarSyncWorker).to have_received(:perform_async).with(google.id, "manual")
    end

    it "refuses to resync a local agenda" do
      post :resync, params: { id: agenda.id }
      expect(response).to have_http_status(:unprocessable_entity)
    end
  end
end

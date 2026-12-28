require "rails_helper"

RSpec.describe "The Agenda app's pages", type: :request do
  let(:in_app) { { "User-Agent" => "Mozilla/5.0 (iPhone) AppleWebKit/605.1.15 AgendaiOS/1.0" } }
  let(:device) {
    {
      name:       "Jamie's iPhone",
      platform:   "ios",
      model:      "iPhone18,1",
      os_version: "27.2",
      timezone:   "America/New_York",
    }
  }
  let(:owner) { create(:user) }
  let(:agenda) { create(:agenda, user: owner, name: "Lopez") }

  before { allow(CalendarWelcomeWorker).to receive(:perform_async) }

  def sign_up!(username: "jamie", email: nil, password: "password123")
    post app_signup_path, params: { user: { username:, email:, password: }, device: device }, headers: in_app
  end

  describe "signing up" do
    it "makes the account and signs the app in on it", :aggregate_failures do
      sign_up!(email: "Jamie@Example.com")

      expect(response).to have_http_status(:ok)
      user = User.by_username("jamie").first
      expect(user).to have_attributes(email: "jamie@example.com", role: "standard")
      expect(AppDevice.last).to have_attributes(user_id: user.id, app: "agenda", name: "Jamie's iPhone")
      expect(response.body).to include("data-familiar-signed-in")
    end

    it "puts the account on the phone's time zone, and Denver's when the phone's isn't one" do
      sign_up!(username: "jamie")
      device[:timezone] = "Mars/Olympus"
      sign_up!(username: "pat")

      zones = User.where(username: %w[jamie pat]).order(:username).map(&:timezone)
      expect(zones).to eq(%w[America/New_York America/Denver])
    end

    it "is linked from the app's login page, which keeps what the phone is" do
      get app_login_path, params: { device: device }, headers: in_app

      expect(response.body).to include("Create an account", "/app/signup?device", "/support/agenda")
      expect(response.body).to include("prefers-color-scheme: dark")
    end

    it "says what's wrong and makes nothing when the username is taken", :aggregate_failures do
      create(:user, username: "jamie")

      expect { sign_up! }.not_to change(AppDevice, :count)
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("already been taken")
    end

    it "refuses an email someone already has", :aggregate_failures do
      create(:user, email: "jamie@example.com")

      expect { sign_up!(email: "jamie@example.com") }.not_to change(User, :count)
      expect(response.body).to include("That email already has an account")
    end

    it "sends a waiting invite again rather than letting anyone claim it", :aggregate_failures do
      invited = AgendaMembers.new(agenda, by: owner).add!("jamie@example.com").user

      expect { sign_up!(email: "jamie@example.com") }.not_to change(User, :count)
      expect(invited.reload).to be_invited
      expect(CalendarWelcomeWorker).to have_received(:perform_async).twice
      expect(response.body).to include("has a calendar invite waiting")
    end

    it "sends a browser to the site's login" do
      post app_signup_path, params: { user: { username: "jamie", password: "password123" } }

      expect(response).to redirect_to(login_path)
    end
  end

  describe "an invite's link opened in the app" do
    it "signs the app straight in on the account it finishes", :aggregate_failures do
      invited = AgendaMembers.new(agenda, by: owner).add!("jamie@example.com").user

      post calendar_join_path(token: invited.invitation_token),
        params:  { user: { username: "jamie", password: "password123" }, device: device },
        headers: in_app

      expect(invited.reload).not_to be_invited
      expect(AppDevice.last).to have_attributes(user_id: invited.id, app: "agenda")
      expect(response.body).to include("data-familiar-signed-in")
    end
  end

  describe "an invite's link opened in a browser" do
    it "puts the account on the browser's time zone" do
      invited = AgendaMembers.new(agenda, by: owner).add!("jamie@example.com").user

      post calendar_join_path(token: invited.invitation_token),
        params: { user: { username: "jamie", password: "password123", timezone: "Europe/London" } }

      expect(invited.reload.timezone).to eq("Europe/London")
    end
  end

  describe "opening" do
    it "goes to the day from the week's address, which stays the wall's", :aggregate_failures do
      sign_in(owner)

      get calendar_path
      expect(response).to have_http_status(:ok)

      get calendar_path(date: "2026-12-21", add: 1), headers: in_app
      expect(response).to redirect_to(day_path(date: "2026-12-21", add: 1))
    end

    it "goes to the app's month from the wall's month" do
      sign_in(owner)
      get calendar_month_path(month: "2027-01"), headers: in_app

      expect(response).to redirect_to(cal_month_path(month: "2027-01"))
    end
  end

  describe "settings" do
    it "leave out what can't work in the app and link the account", :aggregate_failures do
      sign_in(owner)
      get manage_agenda_path, headers: in_app

      expect(response.body).not_to include("Connect Google Calendar", "class=\"agenda-push-status", "Service worker")
      expect(response.body).to include(agenda_account_path, agenda_support_path)
    end

    it "show each calendar closed, saying what it notifies about, which follows its switches", :aggregate_failures do
      agenda
      sign_in(owner)
      get manage_agenda_path, headers: in_app
      card = Nokogiri::HTML(response.body).at("#agenda-card-#{agenda.id}")
      expect(card["open"]).to be_nil
      expect(card.at("summary [data-notify-summary]").text).to eq("All")

      patch(
        agenda_notification_setting_path(agenda),
        params: { agenda_notification_setting: { notify_event_recurring: false } },
        as:     :json,
      )
      expect(response.parsed_body["summary"]).to eq("All but repeating events")
    end

    it "open a calendar's people, with the way back to them", :aggregate_failures do
      agenda
      sign_in(owner)
      get manage_agenda_path, headers: in_app
      expect(response.body).to include(agenda_people_path(agenda, from: :calendars))

      get agenda_people_path(agenda, from: :calendars), headers: in_app
      expect(Nokogiri::HTML(response.body).at(".panel-topbar a")["href"]).to eq(manage_agenda_path)
    end

    it "keep invocations to those who have them" do
      sign_in(owner)
      get manage_agenda_path

      expect(response.body).not_to include("Invocations")
    end
  end

  describe "a calendar's settings" do
    it "make a calendar from a name and color, and say why one isn't made", :aggregate_failures do
      sign_in(owner)

      post agendas_path, params: { agenda: { name: "Soccer", color: "#FF0000" } }
      expect(response).to redirect_to(manage_agenda_path)
      expect(owner.agendas.find_by(name: "Soccer").color).to eq("#FF0000")

      post agendas_path, params: { agenda: { name: "" } }
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("Create calendar", "panel-errors")
    end

    it "save a name as it changes, and deleting goes back to settings", :aggregate_failures do
      sign_in(owner)

      get edit_agenda_path(agenda)
      expect(response.body).to include("name=\"agenda[name]\"", "Delete Lopez")
      expect(response.body).not_to include("type=\"submit\" value=\"Save\"")

      patch agenda_path(agenda), params: { agenda: { name: "Lopez Family" } }, as: :json
      expect(agenda.reload.name).to eq("Lopez Family")

      patch agenda_path(agenda), params: { agenda: { name: "" } }, as: :json
      expect(response.parsed_body["message"]).to be_present

      delete agenda_path(agenda)
      expect(response).to redirect_to(manage_agenda_path)
      expect(Agenda.exists?(agenda.id)).to be(false)
    end

    it "mark one as the Household calendar and color its chores, for someone in a household", :aggregate_failures do
      allow(ChoreAgendaSyncWorker).to receive(:perform_async)
      household = create(:chore_household, owner_user: owner)
      sign_in(owner)

      get edit_agenda_path(agenda)
      expect(response.body).to include("name=\"agenda[household]\"")

      patch agenda_path(agenda), params: { agenda: { household: true } }, as: :json
      expect(response.parsed_body["household"]).to be(true)
      expect(household.reload.agenda).to eq(agenda)
      expect(ChoreAgendaSyncWorker).to have_received(:perform_async).with(household.id)

      patch agenda_path(agenda), params: { agenda: { household: false } }, as: :json
      expect(response.parsed_body["household"]).to be(false)
      expect(household.reload.agenda).to be_nil

      get edit_agenda_path(agenda)
      expect(response.body).to include("name=\"agenda[chore_color]\"")
      patch agenda_path(agenda), params: { agenda: { chore_color: "#22aa44" } }, as: :json
      expect(agenda.reload.chore_color).to eq("#22aa44")
    end

    it "offer no Household calendar to someone in no household" do
      sign_in(owner)

      get edit_agenda_path(agenda)
      expect(response.body).not_to include("agenda[household]")

      patch agenda_path(agenda), params: { agenda: { household: true } }, as: :json
      expect(response).to have_http_status(:unprocessable_entity)
    end
  end

  describe "the account page" do
    let(:user) { create(:user, email: "old@example.com", dark_mode: nil) }

    before { sign_in(user) }

    it "saves an email, and refuses one that isn't or that someone has", :aggregate_failures do
      create(:user, email: "taken@example.com")

      patch agenda_account_path, params: { user: { email: "New@Example.com" } }, as: :json
      expect(response.parsed_body["email"]).to eq("new@example.com")

      patch agenda_account_path, params: { user: { email: "taken@example.com" } }, as: :json
      expect(response).to have_http_status(:unprocessable_entity)

      patch agenda_account_path, params: { user: { email: "nope" } }, as: :json
      expect(response.parsed_body["message"]).to eq("That isn't an email address")
      expect(user.reload.email).to eq("new@example.com")
    end

    it "saves a time zone, which the calendar's syncs then carry, and refuses one that isn't", :aggregate_failures do
      get agenda_account_path
      expect(response.body).to include("(GMT-07:00) Mountain Time (US &amp; Canada)")

      patch agenda_account_path, params: { user: { timezone: "America/Chicago" } }, as: :json
      expect(response.parsed_body["timezone"]).to eq("America/Chicago")
      get agenda_sync_delta_path, params: { since: 1.hour.ago.iso8601 }
      expect(response.parsed_body["timezone"]).to eq("America/Chicago")

      patch agenda_account_path, params: { user: { timezone: "Mars/Olympus" } }, as: :json
      expect(response).to have_http_status(:unprocessable_entity)
      expect(user.reload.timezone).to eq("America/Chicago")
    end

    it "follows the device until Light or Dark is picked, and goes back to it", :aggregate_failures do
      get day_path, headers: in_app
      expect(response.body).to include("prefers-color-scheme: dark")
      expect(response.body).not_to match(/<html[^>]*dark-mode/)

      patch agenda_account_path, params: { user: { dark_mode: "true" } }, as: :json
      expect(response.parsed_body["dark_mode"]).to eq("true")
      get day_path, headers: in_app
      expect(response.body).to match(/<html[^>]*dark-mode/)
      expect(response.body).not_to include("prefers-color-scheme: dark")

      patch agenda_account_path, params: { user: { dark_mode: "" } }, as: :json
      expect(user.reload.dark_mode).to be_nil
      expect(user.email).to eq("old@example.com")
    end

    it "deletes the account and signs it out", :aggregate_failures do
      get agenda_account_path, headers: in_app
      expect(response.body).to include("Delete account")

      delete agenda_account_path, headers: in_app

      expect(User.exists?(user.id)).to be(false)
      expect(response.body).to include("data-agenda-account-deleted")
      get day_path
      expect(response.body).not_to include(user.username)
    end

    it "keeps an admin account" do
      user.update!(role: :admin)
      delete agenda_account_path

      expect(User.exists?(user.id)).to be(true)
    end
  end

  describe "support and privacy" do
    it "are Agenda's own, readable signed out", :aggregate_failures do
      get agenda_support_path
      expect(response.body).to include("Agenda Support", "from Ardesian")

      get agenda_privacy_policy_path
      expect(response.body).to include("Agenda Privacy Policy", "Delete account")
    end

    it "open in the app as a screen with a way back", :aggregate_failures do
      get agenda_privacy_policy_path, headers: in_app
      page = Nokogiri::HTML(response.body)
      expect(page.at_css(".panel-topbar h1").text).to eq("Agenda Privacy Policy")
      expect(page.at_css(".panel-topbar a[data-back]")["href"]).to eq(app_login_path)
      expect(page.css(".wide-container")).to be_empty
    end
  end

  describe "on a wall tablet" do
    let(:tablet) { { "User-Agent" => "Mozilla/5.0 (Linux; Android 15) Chrome/126 ArcanaAgenda/1.0.9" } }

    before { sign_in(owner) }

    it "opens the app's own Week and Month from the wall's addresses", :aggregate_failures do
      get calendar_path(date: "2026-12-21"), headers: tablet
      expect(response).to redirect_to(cal_week_path(date: "2026-12-21"))

      get calendar_month_path(month: "2027-01"), headers: tablet
      expect(response).to redirect_to(cal_month_path(month: "2027-01"))
    end

    it "is the Agenda app, so Settings leaves out what only a browser can do" do
      get manage_agenda_path, headers: tablet

      expect(response.body).not_to include("Connect Google Calendar")
    end

    it "stays the app's page for the service worker, which sends its cookies but not its name" do
      get cal_month_path, headers: tablet
      get manage_agenda_path, headers: { "User-Agent" => "Mozilla/5.0 (Linux; Android 15) Chrome/126" }

      expect(response.body).not_to include("Connect Google Calendar")
    end
  end

  describe "every page the app keeps" do
    before { sign_in(owner) }

    it "is one screen the service worker will keep", :aggregate_failures do
      pages = [
        day_path,
        week_path,
        cal_week_path,
        cal_month_path,
        manage_agenda_path,
        agenda_account_path,
        new_agenda_path,
        edit_agenda_path(agenda),
        agenda_people_path(agenda),
      ]
      pages.each { |path|
        get path

        expect(Nokogiri::HTML(response.body).css("[data-agenda-screen]").size).to eq(1), path
        expect(response.body).to include('<meta name="agenda-shell" content="ok">'), path
      }
    end

    it "is fetched by the service worker, each calendar's from Settings' links", :aggregate_failures do
      agenda
      get agenda_service_worker_path
      expect(response.body).to include(
        %("#{manage_agenda_path}"),
        %("#{agenda_account_path}"),
        %("#{new_agenda_path}"),
      )

      get manage_agenda_path
      expect(response.body).to include(%(href="#{edit_agenda_path(agenda)}"))

      get edit_agenda_path(agenda)
      expect(response.body).to include(%(href="#{agenda_people_path(agenda)}"))
    end
  end
end

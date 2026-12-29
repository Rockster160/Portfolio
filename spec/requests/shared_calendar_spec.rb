require "rails_helper"

RSpec.describe "A shared family calendar" do
  let(:owner) { create(:user) }
  let(:steve) { create(:user) }
  let(:jake) { create(:user) }
  let(:agenda) { create(:agenda, user: owner, name: "Lopez") }
  let(:item) { create(:agenda_item, agenda: agenda, kind: :event, name: "Dinner", end_at: 2.hours.from_now) }

  before do
    agenda.agenda_shares.create!(user: steve, permission: :editor)
    agenda.agenda_shares.create!(user: jake, permission: :viewer)
    allow(WebPushNotifications).to receive(:send_to)
    allow(CalendarWelcomeWorker).to receive(:perform_async)
    allow(AgendaTestflightWorker).to receive(:perform_async)
  end

  it "tells the open pages of someone taken off it" do
    allow(Agenda).to receive(:signal!)
    sign_in(owner)

    delete agenda_person_path(agenda, agenda.agenda_shares.find_by!(user: jake)), as: :json

    expect(Agenda).to have_received(:signal!).with([jake.id])
  end

  describe "asking people to an event" do
    it "asks the people picked, and anyone who can see the calendar answers it", :aggregate_failures do
      sign_in(steve)
      post agenda_item_invitations_path(item), params: { user_ids: [jake.id] }, as: :json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["attendees"].pluck("display_name")).to eq([jake.username])
      expect(response.parsed_body["self_response"]).to be_nil

      delete logout_path
      sign_in(jake)
      post respond_agenda_item_path(item), params: { response: "tentative" }, as: :json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["self_response"]).to eq("tentative")
      expect(item.invitations.first.reload).to be_tentative
    end

    it "asks everyone on the calendar but the asker, and takes one back off" do
      sign_in(owner)
      post agenda_item_invitations_path(item), params: { everyone: true }, as: :json
      expect(item.invitations.pluck(:user_id)).to contain_exactly(steve.id, jake.id)

      delete agenda_item_invitation_path(item, jake.id), as: :json
      expect(item.invitations.reload.pluck(:user_id)).to eq([steve.id])
    end

    it "gives each person the event as it stands for them" do
      item.invite!([jake], by: owner)
      sign_in(jake)

      get agenda_sync_bootstrap_path, as: :json

      seen = response.parsed_body["items"].find { |found| found["name"] == "Dinner" }
      expect(seen["self_response"]).to eq("needsAction")
      lopez = response.parsed_body["agendas"].find { |found| found["name"] == "Lopez" }
      expect(lopez["members"].pluck("name")).to contain_exactly(owner.username, steve.username)
    end
  end

  describe "syncing" do
    it "says where the oldest event on any shared calendar starts, and nothing when there's none" do
      sign_in(jake)
      get agenda_sync_bootstrap_path, as: :json
      expect(response.parsed_body["history_from"]).to be_nil

      create(:agenda_item, agenda: agenda, name: "Old", start_at: Time.utc(2024, 7, 30, 18), end_at: nil)
      get agenda_sync_bootstrap_path, as: :json
      expect(response.parsed_body["history_from"]).to eq("2024-07-30")
    end
  end

  describe "notifications" do
    it "reach the Agenda app on an iPhone, for calendar things only" do
      phone = AppDevice.issue!(jake, app: :agenda, name: "iPhone", apns_token: "cafe", features: [:push]).first

      expect(AppPush.devices(jake, :agenda)).to eq([phone])
      expect(AppPush.devices(jake, :whisper)).to be_empty
    end

    it "takes an answered invitation off the person's other devices" do
      item.invite!([jake], by: owner)

      item.invitations.first.respond!("accepted")

      expect(WebPushNotifications).to have_received(:send_to).with(
        jake, { dismiss: true, tag: "agenda-invite-#{item.id}" }, channel: :agenda
      )
    end
  end

  describe "/calendar" do
    it "is the week grid, with its arrows staying on /calendar" do
      sign_in(steve)
      get calendar_path(date: "2026-12-21")

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('href="/calendar?date=2026-12-28"', 'name="calendar-shell"')
    end

    it "sends someone signed out to sign in instead of making them a guest" do
      get calendar_path

      expect(response).to redirect_to(login_path)
      expect(User.guest.count).to eq(0)
    end

    it "switches to the wall's own month, not the app's" do
      sign_in(steve)
      get calendar_path(date: "2026-12-21")

      expect(response.body).to include('href="/calendar/month"')
      expect(response.body).not_to include('href="/agenda/month"')
    end
  end

  describe "/calendar/month" do
    it "is the month on its own, its arrows staying on /calendar/month", :aggregate_failures do
      sign_in(steve)
      get calendar_month_path(month: "2026-12")

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(
        'href="/calendar/month?month=2027-01"',
        'href="/calendar/month?month=2026-11"',
        'href="/calendar"',
        'name="calendar-shell"',
        "data-version-url=",
      )
      expect(response.body).not_to include('href="/agenda/month', 'href="/agenda/grid"')
    end

    it "sends someone signed out to sign in instead of making them a guest" do
      get calendar_month_path

      expect(response).to redirect_to(login_path)
      expect(User.guest.count).to eq(0)
    end
  end

  describe "the People page" do
    it "adds someone new by email, already on the calendar, and sends their invites", :aggregate_failures do
      sign_in(owner)
      post agenda_people_path(agenda), params: { address: "Lisa@Example.com", permission: :editor }, as: :json

      expect(response).to have_http_status(:ok)
      lisa = User.find_by!(email: "lisa@example.com")
      expect(lisa).to be_invited
      expect(agenda.agenda_shares.find_by(user: lisa)).to be_editor
      expect(response.body).to include("lisa@example.com", "made their account yet")
      expect(response.body).to include("Added lisa@example.com and emailed them")
      expect(CalendarWelcomeWorker).to have_received(:perform_async).with(anything, owner.id)
    end

    it "starts TestFlight only for someone an admin adds, and says where it stands", :aggregate_failures do
      sign_in(owner)
      post agenda_people_path(agenda), params: { address: "jess@example.com" }, as: :json
      expect(AgendaTestflightWorker).not_to have_received(:perform_async)
      expect(response.body).not_to include("TestFlight")

      admin = create(:user, role: :admin)
      agenda.agenda_shares.create!(user: admin, permission: :editor)
      delete logout_path
      sign_in(admin)
      post agenda_people_path(agenda), params: { address: "lisa@example.com" }, as: :json

      share = agenda.agenda_shares.joins(:user).find_by!(users: { email: "lisa@example.com" })
      expect(AgendaTestflightWorker).to have_received(:perform_async).with(share.id)
      expect(response.body).to include("Added lisa@example.com", "Adding them to the iPhone app")

      share.update!(testflight_state: :failed, testflight_note: "couldn't reach the laptop")
      post testflight_agenda_person_path(agenda, share), as: :json
      expect(share.reload.testflight_state).to eq("sending")
      expect(AgendaTestflightWorker).to have_received(:perform_async).with(share.id).twice
    end

    it "leaves TestFlight out once the site hands out the App Store's link" do
      allow(AppDevice).to receive(:install_url).and_call_original
      allow(AppDevice).to receive(:install_url).with(:agenda).and_return("https://apps.apple.com/app/id1")
      admin = create(:user, role: :admin)
      sign_in(admin)
      AgendaMembers.new(agenda, by: admin).add!("lisa@example.com")

      expect(AgendaTestflightWorker).not_to have_received(:perform_async)
    end

    it "says why an address was refused" do
      sign_in(owner)
      post agenda_people_path(agenda), params: { address: "nobody-by-this-name" }, as: :json

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("Nobody goes by nobody-by-this-name")
    end

    it "hands the calendar over, keeping the old owner on it" do
      sign_in(owner)
      share = agenda.agenda_shares.find_by!(user: steve)

      post transfer_agenda_person_path(agenda, share), as: :json

      expect(agenda.reload.user).to eq(steve)
      expect(agenda.agenda_shares.find_by(user: owner)).to be_editor
      expect(agenda.agenda_shares.exists?(user: steve)).to be(false)
    end

    it "hands it to someone still to make their account once they do", :aggregate_failures do
      https!
      sign_in(owner)
      lisa = AgendaMembers.new(agenda, by: owner).add!("lisa@example.com").user
      share = agenda.agenda_shares.find_by!(user: lisa)

      post transfer_agenda_person_path(agenda, share), as: :json
      expect(response.body).to include("Lopez becomes lisa@example.com", "once they join")
      expect(agenda.reload.user).to eq(owner)

      delete logout_path
      post calendar_join_path(token: lisa.invitation_token), params: {
        user: { username: "lisa", password: "password123" },
      }

      expect(agenda.reload.user).to eq(lisa)
      expect(agenda.agenda_shares.find_by(user: owner)).to be_editor
    end

    it "takes someone off" do
      sign_in(owner)
      delete agenda_person_path(agenda, agenda.agenda_shares.find_by!(user: jake)), as: :json

      expect(agenda.visible_to?(jake)).to be(false)
    end

    it "keeps removing people and choosing the owner to the owner, not co-owners or admins", :aggregate_failures do
      jakes = agenda.agenda_shares.find_by!(user: jake)
      co_owner = create(:user)
      agenda.agenda_shares.create!(user: co_owner, permission: :owner)
      admin = create(:user, role: :admin)
      agenda.agenda_shares.create!(user: admin, permission: :editor)

      [co_owner, admin].each do |person|
        sign_in(person)
        get agenda_people_path(agenda)
        expect(response.body).not_to match(/data-people-action="(remove|transfer)"/)

        delete agenda_person_path(agenda, jakes), as: :json
        expect(response).to have_http_status(:unprocessable_entity)
        post transfer_agenda_person_path(agenda, jakes), as: :json
        patch agenda_person_path(agenda, jakes), params: { permission: :owner }, as: :json
        expect(response.body).to include("Only #{owner.username} can make someone a co-owner")
        delete logout_path
      end
      expect(agenda.reload.user).to eq(owner)
      expect(jakes.reload).to be_viewer
    end

    it "lets anyone leave, whatever they can do on it", :aggregate_failures do
      sign_in(jake)
      get agenda_people_path(agenda)
      expect(response.body).to include(%(data-people-action="leave"))

      delete agenda_person_path(agenda, agenda.agenda_shares.find_by!(user: steve)), as: :json
      expect(response).to have_http_status(:forbidden)
      delete agenda_person_path(agenda, agenda.agenda_shares.find_by!(user: jake)), as: :json
      expect(response).to have_http_status(:no_content)
      expect(agenda.visible_to?(jake)).to be(false)
      expect(agenda.visible_to?(steve)).to be(true)
    end

    it "lets people on it see the list but not change it" do
      sign_in(steve)

      get agenda_people_path(agenda)
      expect(response.body).to include(jake.username)
      expect(response.body).not_to include("data-people-add")

      post agenda_people_path(agenda), params: { address: "x@example.com" }, as: :json
      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "asking someone who already has an account" do
    let(:chelsea) { create(:user, username: "Alchemibluum", email: "chelsea@example.com") }

    before { allow(AgendaShareInviteNotifyWorker).to receive(:perform_async) }

    it "asks them instead of adding them, notifying them and emailing no one", :aggregate_failures do
      sign_in(owner)
      post agenda_people_path(agenda), params: { address: chelsea.username }, as: :json

      invite = agenda.agenda_share_invites.find_by!(user: chelsea)
      expect(agenda.visible_to?(chelsea)).to be(false)
      expect(CalendarWelcomeWorker).not_to have_received(:perform_async)
      expect(AgendaShareInviteNotifyWorker).to have_received(:perform_async).with(invite.id)
      expect(response.body).to include("Invited Alchemibluum", "Invited, hasn't answered yet")

      delete agenda_withdraw_invite_path(agenda, invite_id: invite.id), as: :json
      expect(agenda.agenda_share_invites).to be_empty
    end

    it "waits on their settings with a badge count, and accepting puts the calendar in", :aggregate_failures do
      invite = AgendaMembers.new(agenda, by: owner).add!(chelsea.username)
      sign_in(chelsea)

      get agenda_preference_path, as: :json
      expect(response.parsed_body["share_invites"]).to eq(1)
      get manage_agenda_path
      expect(response.body).to include("Invited by #{owner.username}", "Accept", "Ignore")

      post accept_agenda_share_invite_path(invite)
      expect(response).to redirect_to(manage_agenda_path)
      expect(agenda.agenda_shares.find_by(user: chelsea)).to be_editor
      expect(AgendaShareInvite.exists?(invite.id)).to be(false)
    end

    it "leaves nothing behind when ignored, and only they can answer it", :aggregate_failures do
      invite = AgendaMembers.new(agenda, by: owner).add!(chelsea.username)

      sign_in(steve)
      post ignore_agenda_share_invite_path(invite)
      expect(AgendaShareInvite.exists?(invite.id)).to be(true)

      delete logout_path
      sign_in(chelsea)
      post ignore_agenda_share_invite_path(invite)
      expect(AgendaShareInvite.exists?(invite.id)).to be(false)
      expect(agenda.visible_to?(chelsea)).to be(false)
    end

    it "takes a contact picked from the search: their account, or else their email", :aggregate_failures do
      sign_in(owner)
      linked = Contact.create!(user: owner, name: "Chelsea", friend: chelsea)
      emailed = Contact.create!(user: owner, name: "Lisa", last_name: "Lopez", email: "Lisa@Example.com")
      unreachable = Contact.create!(user: owner, name: "Tia")

      post agenda_people_path(agenda), params: { contact_id: linked.id }, as: :json
      expect(agenda.agenda_share_invites.find_by(user: chelsea)).to be_present

      post agenda_people_path(agenda), params: { contact_id: emailed.id }, as: :json
      expect(agenda.agenda_shares.joins(:user).find_by(users: { email: "lisa@example.com" })).to be_present
      expect(response.body).to include("Added lisa@example.com and emailed them")

      post agenda_people_path(agenda), params: { contact_id: unreachable.id }, as: :json
      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("Tia has no account or email to invite")
    end

    it "tells them who asked and where to answer" do
      allow(WebPushNotifications).to receive(:send_to)
      invite = AgendaMembers.new(agenda, by: owner).add!(chelsea.username)

      AgendaShareInviteNotifyWorker.new.perform(invite.id)

      expect(WebPushNotifications).to have_received(:send_to).with(
        chelsea,
        hash_including(title: "#{owner.username} invited you to the Lopez calendar", url: "/agenda/manage"),
        channel: :agenda,
      )
    end
  end

  describe "joining from the email" do
    it "asks for a username and password, then makes a real account on the calendar with no other" do
      https!
      lisa = AgendaMembers.new(agenda, by: owner).add!("lisa@example.com").user

      get calendar_join_path(token: lisa.invitation_token)
      expect(response.body).to include("Join Lopez", "lisa@example.com")

      post calendar_join_path(token: lisa.invitation_token), params: {
        user: { username: "lisa", password: "password123" },
      }

      expect(response).to redirect_to(calendar_welcome_url(protocol: "https"))
      expect(lisa.reload).not_to be_invited
      expect(lisa.accessible_agendas).to eq([agenda])
    end

    it "names the calendar on sign-up and offers no guest account", :aggregate_failures do
      lisa = AgendaMembers.new(agenda, by: owner).add!("lisa@example.com").user

      get register_path(invitation_token: lisa.invitation_token)

      expect(response.body).to include("Join Lopez")
      expect(response.body).not_to include("Continue as Guest")
    end

    it "brings the calendar along when they sign in to an account they already have" do
      https!
      lisa = AgendaMembers.new(agenda, by: owner).add!("lisa@example.com").user
      existing = create(:user, password: "password123", password_confirmation: "password123")

      post login_path, params: {
        user: {
          invitation_token: lisa.invitation_token,
          username:         existing.username,
          password:         "password123",
        },
      }

      expect(agenda.agenda_shares.find_by(user: existing)).to be_editor
    end

    it "hands the calendar over when they sign in to an account they already have" do
      https!
      lisa = AgendaMembers.new(agenda, by: owner).add!("lisa@example.com").user
      AgendaMembers.new(agenda, by: owner).transfer!(agenda.agenda_shares.find_by!(user: lisa))
      existing = create(:user, password: "password123", password_confirmation: "password123")

      post login_path, params: {
        user: {
          invitation_token: lisa.invitation_token,
          username:         existing.username,
          password:         "password123",
        },
      }

      expect(agenda.reload.user).to eq(existing)
    end
  end

  describe "joining from the sign-up link" do
    it "is made, swapped and turned off on the People page, only by whoever runs it", :aggregate_failures do
      sign_in(owner)
      post link_agenda_people_path(agenda), as: :json

      first = agenda.reload.join_token
      expect(first).to be_present
      expect(response.body).to include(calendar_link_url(token: first, host: "www.example.com"))

      post link_agenda_people_path(agenda), as: :json
      expect(agenda.reload.join_token).not_to eq(first)
      expect(response.body).to include("Made a new sign-up link")

      delete link_agenda_people_path(agenda), as: :json
      expect(agenda.reload.join_token).to be_nil

      delete logout_path
      sign_in(steve)
      post link_agenda_people_path(agenda), as: :json
      expect(response).to have_http_status(:forbidden)
      expect(agenda.reload.join_token).to be_nil
    end

    it "makes an account on the calendar, able to add and change, and emails no one", :aggregate_failures do
      https!
      token = agenda.join_link!

      get calendar_link_path(token: token)
      expect(response.body).to include("Join Lopez", "Create account")

      post calendar_link_path(token: token), params: {
        user: { username: "cousin_amy", password: "password123" },
      }

      expect(response).to redirect_to(calendar_welcome_url(protocol: "https"))
      amy = User.find_by!(username: "cousin_amy")
      expect(amy).to be_standard
      expect(agenda.agenda_shares.find_by(user: amy)).to be_editor
      expect(CalendarWelcomeWorker).not_to have_received(:perform_async)
    end

    it "puts someone signed in on it with one tap, taking the place of an invite waiting", :aggregate_failures do
      https!
      token = agenda.join_link!
      cousin = create(:user)
      agenda.agenda_share_invites.create!(user: cousin, invited_by: owner)
      sign_in(cousin)

      get calendar_link_path(token: token)
      expect(response.body).to include("Join as #{cousin.username}")
      expect(agenda.agenda_shares.exists?(user: cousin)).to be(false)

      post join_calendar_link_path(token: token)

      expect(response).to redirect_to(calendar_welcome_url(protocol: "https"))
      expect(agenda.agenda_shares.find_by(user: cousin)).to be_editor
      expect(agenda.agenda_share_invites.exists?(user: cousin)).to be(false)
    end

    it "sends someone already on it to the calendar, and keeps an owner's place as it is" do
      token = agenda.join_link!
      sign_in(owner)

      get calendar_link_path(token: token)
      expect(response).to redirect_to(day_path)

      post join_calendar_link_path(token: token)
      expect(agenda.agenda_shares.exists?(user: owner)).to be(false)
    end

    it "comes back to the link after logging in" do
      https!
      token = agenda.join_link!
      cousin = create(:user, password: "password123", password_confirmation: "password123")

      get calendar_link_path(token: token)
      post login_path, params: { user: { username: cousin.username, password: "password123" } }

      expect(response).to redirect_to(calendar_link_url(token: token, protocol: "https"))
    end

    it "does nothing once it's been swapped or turned off", :aggregate_failures do
      old = agenda.join_link!
      agenda.renew_join_token!

      get calendar_link_path(token: old)
      expect(response).to have_http_status(:not_found)
      expect(response.body).to include("Ask whoever sent it for a new one")

      post calendar_link_path(token: old), params: {
        user: { username: "stranger", password: "password123" },
      }
      expect(User.exists?(username: "stranger")).to be(false)
    end
  end
end

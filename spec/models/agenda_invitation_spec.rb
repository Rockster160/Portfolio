require "rails_helper"

RSpec.describe AgendaInvitation do
  let(:owner) { create(:user) }
  let(:steve) { create(:user) }
  let(:jake) { create(:user) }
  let(:stranger) { create(:user) }
  let(:agenda) { create(:agenda, user: owner, name: "Lopez") }
  let(:item) { create(:agenda_item, agenda: agenda, kind: :event, name: "Dinner", end_at: 2.hours.from_now) }

  before do
    agenda.agenda_shares.create!(user: steve, permission: :editor)
    agenda.agenda_shares.create!(user: jake, permission: :viewer)
    allow(WebPushNotifications).to receive(:send_to)
  end

  it "shows as waiting on each person asked, and only to them", :aggregate_failures do
    item.invite!([steve, jake], by: owner)

    expect(item.serialize(viewer: steve)).to include(self_response: "needsAction", needs_response: true, member_invite: true)
    expect(item.serialize(viewer: steve)[:presentation_attrs]["self-response"]).to eq("needsAction")
    expect(item.serialize(viewer: owner)[:self_response]).to be_nil
    expect(item.serialize(viewer: owner)[:organizer]).to include("user_id" => owner.id, "self" => true)
    names = item.serialize(viewer: steve)[:attendees].map { |a| [a["display_name"], a["self"]] }
    expect(names).to contain_exactly([steve.username, true], [jake.username, false])
  end

  it "tells each person asked once, with answer buttons, and not the one who asked" do
    item.invite!([steve, owner], by: owner)
    item.invite!([steve], by: owner)

    expect(WebPushNotifications).to have_received(:send_to).once.with(
      steve,
      hash_including(
        title:    "#{owner.username} asked you to Dinner",
        category: "agenda.invite",
        answer:   { agenda_invitation_id: item.invitations.first.id },
        actions:  array_including(hash_including(id: :accepted, title: "Going")),
      ),
      channel: :agenda,
    )
  end

  it "tells whoever asked when the answer comes, and not again for the same answer" do
    item.invite!([steve], by: owner)
    invitation = item.invitations.first

    expect(invitation.respond!("accepted")).to be(true)
    expect(invitation.respond!("accepted")).to be(false)

    expect(WebPushNotifications).to have_received(:send_to).once.with(
      owner, hash_including(title: "#{steve.username} is going to Dinner"), channel: :agenda
    )
    expect(item.reload.serialize(viewer: steve)[:self_response]).to eq("accepted")
  end

  it "tells the calendar's owner and everyone else asked, but not who can't go or who answered", :aggregate_failures do
    asker = create(:user)
    agenda.agenda_shares.create!(user: asker, permission: :editor)
    item.invite!([owner, steve, jake, stranger], by: asker)
    item.invitations.find_by(user: jake).update!(status: :declined)
    told = []
    allow(WebPushNotifications).to receive(:send_to) { |person, payload, **| told << person if payload[:title] }

    item.invitations.find_by(user: steve).respond!("accepted")

    expect(told).to match_array([owner, stranger, asker])
  end

  it "doesn't tell whoever asked once they've left the calendar" do
    asker = create(:user)
    share = agenda.agenda_shares.create!(user: asker, permission: :editor)
    item.invite!([steve], by: asker)
    share.destroy!
    item.invitations.first.respond!("accepted")

    expect(WebPushNotifications).not_to have_received(:send_to).with(asker, anything, anything)
  end

  it "names an all-day event's own day to someone in another zone" do
    zone = ActiveSupport::TimeZone[owner.timezone]
    item.update!(all_day: true, start_at: zone.local(2027, 1, 6), end_at: zone.local(2027, 1, 7))
    allow(steve).to receive(:timezone).and_return("America/Los_Angeles")

    expect(AgendaInvitationNotifyWorker.new.send(:when_and_where, item, steve)).to start_with("Wed Jan 6")
  end

  it "asks someone who isn't on the calendar, who sees the event and can't change it", :aggregate_failures do
    item.invite!([stranger], by: owner)

    expect(stranger.accessible_agenda_items).to include(item)
    expect(stranger.editable_agenda_items).not_to include(item)
    expect(item.guest_viewer?(stranger)).to be(true)
  end

  it "doesn't tell whoever asked when they've turned answers off for that calendar" do
    owner.agenda_notification_settings.create!(agenda: agenda, notify_answers: false)
    item.invite!([steve], by: owner)
    item.invitations.first.respond!("accepted")

    expect(WebPushNotifications).not_to have_received(:send_to).with(owner, anything, anything)
  end

  it "answers from a notification button" do
    item.invite!([jake], by: owner)
    invitation = item.invitations.first

    reply = AppDevices::Answer.call(user: jake, data: { agenda_invitation_id: invitation.id, value: "declined" })

    expect(reply).to eq("Can't go")
    expect(invitation.reload).to be_declined
  end

  it "leaves out of the reminder whoever said they can't go" do
    item.invite!([jake], by: owner)
    item.invitations.first.respond!("declined")
    RSpec::Mocks.space.proxy_for(WebPushNotifications).reset
    allow(WebPushNotifications).to receive(:send_to)

    SendDueAgendaNotificationsWorker.new.send(:notify_for, item)

    expect(WebPushNotifications).not_to have_received(:send_to).with(jake, anything, anything)
    expect(WebPushNotifications).to have_received(:send_to).with(steve, anything, channel: :agenda)
  end
end

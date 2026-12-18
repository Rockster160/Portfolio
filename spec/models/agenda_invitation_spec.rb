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
        category: "calendar.invite",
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

  it "refuses anyone who can't see the calendar" do
    expect { item.invite!([stranger], by: owner) }.to raise_error(ActiveRecord::RecordInvalid)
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

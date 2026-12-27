# Tells someone they've been asked onto a shared calendar. The notification
# only says so: the invite waits on the Agenda's settings page, where it's
# accepted or ignored.
class AgendaShareInviteNotifyWorker
  include Sidekiq::Worker

  sidekiq_options queue: :default, retry: 2

  def perform(invite_id)
    invite = AgendaShareInvite.includes(:agenda, :invited_by, :user).find_by(id: invite_id)
    return if invite.nil?

    asker = PersonNames.for(invite.invited_by || invite.agenda.user, viewer: invite.user)
    payload = {
      title: "#{asker} invited you to the #{invite.agenda.name} calendar",
      body:  "Accept or ignore it in the Agenda's settings.",
      icon:  AgendaInvitationNotifyWorker::ICON,
      tag:   "agenda-share-invite-#{invite.id}",
      url:   "/agenda/manage",
      data:  { url: "/agenda/manage" },
    }
    ::WebPushNotifications.send_to(invite.user, payload, channel: :agenda)
  end
end

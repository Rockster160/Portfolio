# Tells someone they've been asked to an event, with Going / Maybe / Can't go
# buttons on the notification, and tells whoever asked when the answer comes
# back, unless they've turned that off for the calendar. Tapping either opens
# the event.
#
# kind: "invited" (to the person asked) or "answered" (to the one who asked)
class AgendaInvitationNotifyWorker
  include Sidekiq::Worker

  sidekiq_options queue: :default, retry: 2

  ICON = "/agenda_favicon/android-chrome-192x192.png".freeze
  # Answers a tap can give from the notification, as the phone's buttons show them.
  ACTIONS = AgendaInvitation::ANSWER_LABELS.map { |status, label|
    { id: status, title: label, value: status, destructive: status == :declined }
  }.freeze
  # The Agenda app has no notification extension to build buttons from
  # `actions`, so it registers this category with the same three itself.
  CATEGORY = "agenda.invite".freeze

  def perform(invitation_id, kind)
    invitation = AgendaInvitation.includes(:user, :invited_by, agenda_item: :agenda).find_by(id: invitation_id)
    return if invitation.nil?

    case kind.to_s.to_sym
    when :invited then invited(invitation)
    when :answered then answered(invitation)
    end
  end

  private

  def invited(invitation)
    return unless invitation.needs_action?

    item = invitation.agenda_item
    asker = invitation.invited_by
    name = asker ? PersonNames.for(asker, viewer: invitation.user) : "Someone"
    ::WebPushNotifications.send_to(invitation.user, {
      title:    "#{name} asked you to #{item.name}",
      body:     when_and_where(item, invitation.user),
      icon:     ICON,
      tag:      tag(item),
      url:      AgendaItemUrl.for(item, invitation.user),
      actions:  ACTIONS,
      answer:   { agenda_invitation_id: invitation.id },
      category: CATEGORY,
      data:     { url: AgendaItemUrl.for(item, invitation.user) },
    }, channel: :agenda)
  end

  def answered(invitation)
    return if invitation.needs_action?

    # Answered on one device, the question comes off the others.
    ::WebPushNotifications.send_to(
      invitation.user,
      { dismiss: true, tag: tag(invitation.agenda_item) },
      channel: :agenda,
    )
    asker = invitation.invited_by
    return if asker.nil?
    return unless AgendaNotificationSetting.for(asker, invitation.agenda_item.agenda).notify_answers

    words = AgendaInvitation::ANSWER_WORDS.fetch(invitation.status.to_sym)
    item = invitation.agenda_item
    ::WebPushNotifications.send_to(asker, {
      title: "#{invitation.display_name(asker)} #{words} #{item.name}",
      body:  when_and_where(item, asker),
      icon:  ICON,
      tag:   "#{tag(item)}-#{invitation.user_id}",
      url:   AgendaItemUrl.for(item, asker),
      data:  { url: AgendaItemUrl.for(item, asker) },
    }, channel: :agenda)
  end

  def when_and_where(item, user)
    start = item.start_at.in_time_zone(user.timezone)
    time = item.all_day? ? start.strftime("%a %b %-d") : start.strftime("%a %b %-d, %-l:%M%P")
    [time, item.location.presence].compact.join(" @ ")
  end

  def tag(item) = "agenda-invite-#{item.id}"
end

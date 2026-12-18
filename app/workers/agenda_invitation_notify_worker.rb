# Tells someone they've been asked to an event on a shared calendar, with
# Going / Maybe / Can't go buttons on the notification, and tells whoever asked
# when the answer comes back.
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
  # The Calendar app has no notification extension to build buttons from
  # `actions`, so it registers this category with the same three itself.
  CATEGORY = "calendar.invite".freeze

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
    asker = invitation.invited_by&.username || item.agenda.name
    ::WebPushNotifications.send_to(invitation.user, {
      title:    "#{asker} asked you to #{item.name}",
      body:     when_and_where(item, invitation.user),
      icon:     ICON,
      tag:      tag(item),
      url:      day_url(item, invitation.user),
      actions:  ACTIONS,
      answer:   { agenda_invitation_id: invitation.id },
      category: CATEGORY,
      data:     { url: day_url(item, invitation.user) },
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

    words = AgendaInvitation::ANSWER_WORDS.fetch(invitation.status.to_sym)
    item = invitation.agenda_item
    ::WebPushNotifications.send_to(asker, {
      title: "#{invitation.display_name} #{words} #{item.name}",
      body:  when_and_where(item, asker),
      icon:  ICON,
      tag:   "#{tag(item)}-#{invitation.user_id}",
      url:   day_url(item, asker),
      data:  { url: day_url(item, asker) },
    }, channel: :agenda)
  end

  def when_and_where(item, user)
    start = item.start_at.in_time_zone(user.timezone)
    time = item.all_day? ? start.strftime("%a %b %-d") : start.strftime("%a %b %-d, %-l:%M%P")
    [time, item.location.presence].compact.join(" @ ")
  end

  def tag(item) = "agenda-invite-#{item.id}"

  def day_url(item, user)
    "/calendar?date=#{item.start_at.in_time_zone(user.timezone).to_date.iso8601}"
  end
end

# Tells everyone else on a shared calendar about an event the actor added or
# changed with "Notify others" checked, as an Agenda notification.
class AgendaNotifyOthersWorker
  include Sidekiq::Worker

  sidekiq_options queue: :default, retry: false

  ICON = "/agenda_favicon/android-chrome-192x192.png".freeze
  SOURCES = { AgendaItem: AgendaItem, AgendaSchedule: AgendaSchedule }.freeze

  # source_type: "AgendaItem" | "AgendaSchedule"
  # action:      "created" | "updated"
  def perform(source_type, source_id, actor_id, action)
    source = SOURCES[source_type.to_s.to_sym]&.find_by(id: source_id)
    actor = User.find_by(id: actor_id)
    return if source.nil? || actor.nil?

    verb = action.to_s.to_sym == :created ? "added" : "changed"
    source.agenda.access_users.where.not(id: actor.id).find_each { |recipient|
      url = day_url(source, recipient)
      payload = {
        title: "#{actor.username} #{verb} #{source.name}",
        body:  when_and_where(source, recipient),
        icon:  ICON,
        tag:   "agenda-change-#{source_type}-#{source.id}",
        url:   url,
        data:  { url: url },
      }
      ::WebPushNotifications.send_to(recipient, payload, channel: :agenda)
    }
  end

  private

  def when_and_where(source, recipient)
    [timing(source, recipient), source.location.presence].compact.join(" @ ")
  end

  def timing(source, recipient)
    return repeats(source) if source.is_a?(AgendaSchedule)

    start = source.start_at.in_time_zone(recipient.timezone)
    source.all_day? ? start.strftime("%a %b %-d") : start.strftime("%a %b %-d, %-l:%M%P")
  end

  # A schedule's start_time is a wall-clock time with no zone, so it reads the
  # same for everyone.
  def repeats(schedule)
    days = Array(schedule.recurrence_data[:by_day]).map { |day| day.to_s[0, 3].capitalize }
    often = (
      case schedule.freq.to_sym
      when :daily then "Every day"
      when :weekdays then "Every weekday"
      when :weekly then days.any? ? "Every #{days.join(", ")}" : "Every week"
      when :monthly then "Every month"
      when :yearly then "Every year"
      else "Repeats"
      end
    )
    time = schedule.all_day? ? nil : schedule.start_time&.strftime("%-l:%M%P")
    [often, time].compact.join(", ")
  end

  def day_url(source, recipient)
    date = (
      if source.is_a?(AgendaSchedule)
        source.starts_on
      else
        source.start_at.in_time_zone(recipient.timezone).to_date
      end
    )
    date ? "/agenda?date=#{date.iso8601}" : "/agenda"
  end
end

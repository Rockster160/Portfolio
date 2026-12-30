# Pushes due tasks/events (and opted-in invocations) to everyone they're in front of, and
# the reminders that come before or after a start (AgendaReminders).
# Pairs with FireDueAgendaInvocationsWorker which fires the invocation Arcana/Incantation
# actions; this also invokes :agenda_event lifecycle scopes (action::started
# at start_at, action::ended at end_at) so spells can react to events
# crossing their start / end times — the Agenda-native replacement for the
# legacy `calendar:action:started` / `:ended` invocations that used to be
# emitted by Schedule records created from MacBook webhook ingest.
class SendDueAgendaNotificationsWorker
  include Sidekiq::Worker

  sidekiq_options retry: false

  # Cap on how far back we'll fire — prevents a long-offline user from
  # waking up to a wall of buzzes for events long past.
  CATCHUP_WINDOW = 30.minutes

  def perform
    now = Time.current
    cutoff = now - CATCHUP_WINDOW

    # A cancelled row is a tombstone kept for sync, not something happening.
    # Stamping it here would also be an update, which re-fires :agenda_item
    # and lets a spell re-arm the vows the cancel just purged.
    # A chore's entry is the chore's own reminder, which the chore's notifier
    # already sends to whoever wants it.
    AgendaItem
      .not_cancelled
      .where(kind: [:task, :event], chore_id: nil)
      .incomplete
      .where(notified_at: nil)
      .where(start_at: cutoff..now)
      .find_each { |item| notify_for(item) }

    # Invocations skip `incomplete` because FireDueAgendaInvocationsWorker
    # auto-completes them after firing; `notified_at` is still the dedup.
    AgendaItem
      .not_cancelled
      .invocation
      .where(notified_at: nil)
      .where(start_at: cutoff..now)
      .find_each { |item| notify_for(item) }

    # Event-end firing: only events have a meaningful end_at and the
    # `:agenda_event action::ended` semantics that downstream spells
    # care about. Dedup via the dedicated `ended_fired_at` column so this
    # doesn't fight with `notified_at` (which already represents start-time).
    AgendaItem
      .not_cancelled
      .event
      .where(ended_fired_at: nil, chore_id: nil)
      .where(end_at: cutoff..now)
      .find_each { |item| fire_ended!(item) }

    materialize_due_phantoms!(now: now, cutoff: cutoff)
    remind_early!(now: now)
  end

  def remind_early!(now:)
    AgendaReminders.new(now: now).claim_due.each { |reminder|
      push(reminder.item, reminder.user, due: reminder.due)
    }
    AgendaReminderDelivery.prune!
  rescue StandardError => e
    Rails.logger.error("[SendDueAgendaNotificationsWorker] early reminders #{e.class}: #{e.message}")
    raise unless Rails.env.production?
  end

  def notify_for(item)
    item.viewers.find_each do |user|
      next unless AgendaReminders.at_start?(user, item)

      push(item, user)
    end
    item.mark_notified!
    fire_started!(item) if item.event?
  rescue StandardError => e
    Rails.logger.error("[SendDueAgendaNotificationsWorker] item=#{item.id} #{e.class}: #{e.message}")
    raise unless Rails.env.production?
  end

  # On its own, so one person's failing neither keeps it from the others nor has
  # the next run send it to them again.
  def push(item, user, due: [])
    ::WebPushNotifications.send_to(user, build_payload(item, user, due: due), channel: :agenda)
  rescue StandardError => e
    Rails.logger.error(
      "[SendDueAgendaNotificationsWorker] push item=#{item.id} user=#{user.id} " \
      "#{e.class}: #{e.message}",
    )
    raise unless Rails.env.production?
  end

  def fire_started!(item)
    ::Arcana.invoke(
      item.user, :agenda_event,
      item.with_arcana_attrs(action: :started, agenda_name: item.agenda.name)
    )
  end

  def fire_ended!(item)
    ::Arcana.invoke(
      item.user, :agenda_event,
      item.with_arcana_attrs(action: :ended, agenda_name: item.agenda.name)
    )
    item.update_columns(ended_fired_at: Time.current)
  rescue StandardError => e
    Rails.logger.error("[SendDueAgendaNotificationsWorker] item=#{item.id} fire_ended #{e.class}: #{e.message}")
    raise unless Rails.env.production?
  end

  # Recurring task/event occurrences stay phantom until interacted with,
  # so the find_each above wouldn't see them — materialize any phantom
  # whose start_at just landed in the catchup window, then notify.
  def materialize_due_phantoms!(now:, cutoff:)
    AgendaSchedule.where(kind: [:task, :event]).find_each do |schedule|
      agenda = schedule.agenda
      tz_today = agenda.user.perceived_today
      [tz_today, tz_today - 1].each do |date|
        next unless schedule.matches?(date)

        occ_start = schedule.occurrence_start_at(date)
        next if occ_start > now || occ_start < cutoff
        next if schedule.agenda_items.exists?(start_at: agenda.send(:day_range, date))

        item = schedule.agenda_items.create!(
          agenda:   agenda,
          kind:     schedule.kind,
          name:     schedule.name,
          start_at: occ_start,
          end_at:   schedule.occurrence_end_at(date),
          all_day:  schedule.all_day,
          color:    schedule.color,
          notes:    schedule.notes,
          location: schedule.location,
        )
        notify_for(item)
      end
    rescue StandardError => e
      Rails.logger.error(
        "[SendDueAgendaNotificationsWorker] series=#{schedule.id} #{e.class}: #{e.message}",
      )
      raise unless Rails.env.production?
    end
  end

  def build_payload(item, user, due: [])
    start = item.start_at.in_time_zone(user.timezone)
    today = Time.current.in_time_zone(user.timezone).to_date
    day = item.all_day? ? item.occurrence_date : start.to_date
    day_name = (
      case (day - today).to_i
      when 0 then nil
      when 1 then "Tomorrow"
      else day.strftime("%a %b %-d")
      end
    )
    time = item.all_day? ? nil : start.strftime("%-l:%M%P")
    body_parts = [[(day_name if due.any?), time].compact.join(", ").presence || "Today"]
    body_parts << "@ #{item.location}" if item.location.present?
    anchors = due.map { |lead| AgendaReminder.split(lead).first }
    if anchors.include?(:leave)
      body_parts.unshift("Leave at #{item.leave_at(user).in_time_zone(user.timezone).strftime("%-l:%M%P")} ·")
    elsif anchors.uniq == [:end]
      body_parts = ["Ends at #{item.end_at.in_time_zone(user.timezone).strftime("%-l:%M%P")}"]
    end
    {
      title: item.name.presence || item.kind.to_s.capitalize,
      body:  body_parts.join(" "),
      icon:  "/agenda_favicon/android-chrome-192x192.png",
      tag:   "agenda-item-#{item.display_id}",
      url:   AgendaItemUrl.for(item, user),
      data:  { url: AgendaItemUrl.for(item, user) },
    }
  end
end

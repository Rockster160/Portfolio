# When each person is reminded of what's on their agenda.
#
# Someone's reminders for an event are the ones they set on it, else the ones
# they set on its series, else their default. Each is so long before the start,
# before they have to leave, or before the end (AgendaReminder), and an empty
# list is none. The default is for timed events; tasks and all-day events come
# when they start unless they've set their own.
#
# SendDueAgendaNotificationsWorker sends the ones for when something starts.
# This finds the rest, a repeating event's dates included whether or not they
# have a row yet, and keeps the two from both going out.
class AgendaReminders
  # How late one can still go out, for a worker that was down when it was due.
  CATCHUP_WINDOW = 30.minutes

  # One person and one event, with when they want to hear about it. `due` is which of those
  # `claim_due` handed over.
  Reminder = Struct.new(:user, :item, :minutes, :own, :due, keyword_init: true) {
    # Every one but the start's own, which the worker sends as the event starts.
    def timed = minutes - [0]
    # The ones that come before it starts.
    def early = timed.reject { |lead| AgendaReminder.split(lead).first == :end }

    # Nil when there's nothing to time it from: no drive worked out, or no end.
    # The drive is from the calendar owner's home, so it says nothing to a guest.
    def due_at(lead)
      anchor, ahead = AgendaReminder.split(lead)
      return if anchor == :leave && item.guest_viewer?(user)

      from = { start: item.start_at, leave: item.leave_at, end: item.end_at }.fetch(anchor)
      from && (from - ahead.minutes)
    end
  }

  def self.for(user, item)
    own = own_for(user, item)
    return Reminder.new(user: user, item: item, minutes: AgendaReminder.list(own.minutes), own: true) if own

    minutes = [0]
    if item.event? && !item.all_day?
      minutes = AgendaReminder.list(AgendaPreference.for(user).default_reminder_minutes)
    end
    Reminder.new(user: user, item: item, minutes: minutes, own: false)
  end

  def self.own_for(user, item)
    found = user.agenda_reminders.find_by(agenda_item_id: item.id) if item.persisted?
    return found if found || item.agenda_schedule_id.blank?

    user.agenda_reminders.find_by(agenda_schedule_id: item.agenda_schedule_id)
  end

  # Whether this person hears about it at all: not once they've said they
  # can't go, nor when they've turned off that calendar's notifications, except
  # for an event they set a reminder on themselves.
  def self.wanted?(reminder)
    user = reminder.user
    item = reminder.item
    return false if reminder.minutes.empty? || item.declined_for?(user)

    reminder.own || AgendaNotificationSetting.for(user, item.agenda).notify_for?(item)
  end

  # Whether to tell them as it starts: when that's one of their reminders, or
  # when none of the earlier ones could come. It was made or moved too late for
  # them, or they're timed from leaving and there's no drive.
  def self.at_start?(user, item)
    reminder = self.for(user, item)
    return false unless wanted?(reminder)

    return true if reminder.minutes.include?(0)

    reminder.early.any? && !AgendaReminderDelivery.delivered?(user, item, reminder.early)
  end

  def initialize(now: Time.current)
    @now = now
  end

  # The reminders due by now that haven't gone out, each claimed as it's handed
  # over, so a second worker can't send it too. Two due at once for the same
  # event, after a gap, are one notification.
  def claim_due
    people.flat_map { |user, leads| due_for(user, leads) }.select { |reminder|
      due = reminder.timed.select { |lead| due?(reminder, lead) }
      reminder.due = due.select { |lead| AgendaReminderDelivery.claim!(reminder.user, reminder.item, lead) }
      reminder.due.any?
    }
  end

  private

  # Everyone with a reminder to come before or after a start, and which ones.
  def people
    leads = Hash.new { |all, user_id| all[user_id] = Set.new }
    lists = AgendaReminder.distinct.pluck(:user_id, :minutes)
    lists += AgendaPreference.pluck(:user_id, :default_reminder_minutes)
    lists += undecided_ids.map { |user_id| [user_id, standard] }
    lists.each { |user_id, minutes|
      timed = AgendaReminder.list(minutes) - [0]
      leads[user_id].merge(timed) if timed.any?
    }
    User.where(id: leads.keys).map { |user| [user, leads[user.id]] }
  end

  # The default of someone who has never chosen one.
  def standard
    @standard ||= AgendaReminder.list(AgendaPreference.new.default_reminder_minutes)
  end

  # People who have saved no preferences, so nothing names them, narrowed to those with a
  # calendar or an invite that has something on it soon: most accounts have an empty one.
  def undecided_ids
    soon = AgendaItem.not_cancelled.event.where(start_at: @now..(@now + standard.map { |lead|
      AgendaReminder.split(lead).last
    }.max.to_i.minutes))
    calendars = Agenda.where(id: soon.select(:agenda_id)).or(
      Agenda.where(id: AgendaSchedule.event.active_between(@now.to_date - 1, @now.to_date + 1).select(:agenda_id)),
    )
    ids = calendars.pluck(:user_id)
    ids |= AgendaShare.where(agenda_id: calendars.select(:id)).pluck(:user_id)
    ids |= AgendaInvitation.where(agenda_item_id: soon.select(:id)).pluck(:user_id)
    ids - AgendaPreference.where(user_id: ids).pluck(:user_id)
  end

  def due_for(user, leads)
    items = leads.flat_map { |lead| items_near(user, lead) }
    items.uniq(&:display_id).filter_map { |item|
      next if item.chore_id.present? || item.completed?

      reminder = self.class.for(user, item)
      reminder if self.class.wanted?(reminder)
    }
  end

  # What one reminder could be due for: on the days it would be timed from, and for a drive, the
  # days it could end on.
  def items_near(user, lead)
    zone = ActiveSupport::TimeZone[user.timezone] || Time.zone
    anchor, ahead = AgendaReminder.split(lead)
    latest = @now + ahead.minutes
    until_time = anchor == :leave ? latest + AgendaItem::MAX_TRAVEL_LEAD : latest
    user.agenda_items_for_range(
      (latest - CATCHUP_WINDOW).in_time_zone(zone).to_date,
      until_time.in_time_zone(zone).to_date,
    )
  end

  # One already past when the event was made waits for the start instead, and nothing comes
  # "before" an event that has begun.
  def due?(reminder, lead)
    due_at = reminder.due_at(lead)
    return false if due_at.nil? || !((@now - CATCHUP_WINDOW)..@now).cover?(due_at)
    return false if reminder.item.start_at <= @now && AgendaReminder.split(lead).first != :end

    made = reminder.item.created_at
    made.nil? || reminder.item.recurring? || made <= due_at
  end
end

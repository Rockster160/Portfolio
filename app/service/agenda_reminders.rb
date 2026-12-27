# When each person is reminded of what's on their agenda.
#
# Someone's reminders for an event are the ones they set on it, else the ones
# they set on its series, else their default. Each comes that many minutes
# before the start, 0 being when it starts, and an empty list is none. The
# default is for timed events; tasks and all-day events come when they start
# unless they've set their own.
#
# SendDueAgendaNotificationsWorker sends the ones for when something starts.
# This finds the earlier ones, a repeating event's dates included whether or
# not they have a row yet, and keeps the two from both going out.
class AgendaReminders
  # How late one can still go out, for a worker that was down when it was due.
  CATCHUP_WINDOW = 30.minutes

  # One person and one event, with how long before the start they want to hear, each time.
  Reminder = Struct.new(:user, :item, :minutes, :own, keyword_init: true) {
    def early = minutes.select(&:positive?)
    def due_at(ahead) = item.start_at - ahead.minutes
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
  # when it was made or moved too late for any of the earlier ones.
  def self.at_start?(user, item)
    reminder = self.for(user, item)
    return false unless wanted?(reminder)

    reminder.minutes.include?(0) || !AgendaReminderDelivery.delivered?(user, item, reminder.early)
  end

  def initialize(now: Time.current)
    @now = now
  end

  # The early reminders due by now that haven't gone out, each claimed as it's
  # handed over, so a second worker can't send it too. Two due at once for the
  # same event, after a gap, are one notification.
  def claim_due
    people.flat_map { |user, leads| due_for(user, leads) }.select { |reminder|
      due = reminder.early.select { |ahead| due?(reminder, ahead) }
      claimed = due.select { |ahead| AgendaReminderDelivery.claim!(reminder.user, reminder.item, ahead) }
      claimed.any?
    }
  end

  private

  # Everyone with an early reminder anywhere, and the lengths of theirs.
  def people
    leads = Hash.new { |all, user_id| all[user_id] = Set.new }
    lists = AgendaReminder.distinct.pluck(:user_id, :minutes)
    lists += AgendaPreference.pluck(:user_id, :default_reminder_minutes)
    lists.each { |user_id, minutes|
      early = AgendaReminder.list(minutes).select(&:positive?)
      leads[user_id].merge(early) if early.any?
    }
    User.where(id: leads.keys).map { |user| [user, leads[user.id]] }
  end

  def due_for(user, leads)
    zone = ActiveSupport::TimeZone[user.timezone] || Time.zone
    items = leads.flat_map { |minutes|
      latest = @now + minutes.minutes
      starts = (latest - CATCHUP_WINDOW)..latest
      user.agenda_items_for_range(
        starts.first.in_time_zone(zone).to_date,
        starts.last.in_time_zone(zone).to_date,
      ).select { |item| starts.cover?(item.start_at) }
    }
    items.uniq(&:display_id).filter_map { |item|
      next if item.chore_id.present? || item.completed? || item.start_at <= @now

      reminder = self.class.for(user, item)
      reminder if self.class.wanted?(reminder)
    }
  end

  # One already past when the event was made waits for the start instead.
  def due?(reminder, ahead)
    due_at = reminder.due_at(ahead)
    return false unless ((@now - CATCHUP_WINDOW)..@now).cover?(due_at)

    made = reminder.item.created_at
    made.nil? || reminder.item.recurring? || made <= due_at
  end
end

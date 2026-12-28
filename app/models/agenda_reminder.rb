# == Schema Information
#
# Table name: agenda_reminders
#
#  id                 :bigint           not null, primary key
#  minutes            :string           default([]), not null, is an Array
#  created_at         :datetime         not null
#  updated_at         :datetime         not null
#  agenda_item_id     :bigint
#  agenda_schedule_id :bigint
#  user_id            :bigint           not null
#

# One person's own reminders for one event, or for every date of a repeating
# one, in place of their default (AgendaPreference#default_reminder_minutes).
# `minutes` lists when each comes. A plain number is that long before the start, 0
# being when it starts. "leave-10" is before they have to leave, and "end-10"
# before it ends. An empty list is no reminder. Nobody else on the calendar sees them.
class AgendaReminder < ApplicationRecord
  include Dispellable

  MAX_MINUTES = 4.weeks.in_minutes.to_i
  MOST = 5
  # What a reminder can be timed from, and how it reads after "10 minutes".
  ANCHORS = {
    start: "before",
    leave: "before leaving",
    end:   "before it ends",
  }.freeze
  ON_TIME = {
    start: "When it starts",
    leave: "When it's time to leave",
    end:   "When it ends",
  }.freeze
  LEAD = /\A(?:(?<anchor>leave|end)-)?(?<minutes>\d+)\z/
  # The ones offered without typing.
  CHOICES = {
    0          => "When it starts",
    5          => "5 minutes before",
    10         => "10 minutes before",
    15         => "15 minutes before",
    30         => "30 minutes before",
    60         => "1 hour before",
    120        => "2 hours before",
    1440       => "1 day before",
    2880       => "2 days before",
    "leave-0"  => "When it's time to leave",
    "leave-2"  => "2 minutes before leaving",
    "leave-10" => "10 minutes before leaving",
    "leave-30" => "30 minutes before leaving",
  }.freeze

  dispellable label: ->(reminder) { "Reminder for #{reminder.subject&.name}" }

  belongs_to :user
  belongs_to :agenda_item, optional: true
  belongs_to :agenda_schedule, optional: true

  validate { self.class.check(self, :minutes) }
  validate :one_subject

  after_commit :broadcast_preferences

  # Sets, changes or drops the person's own reminders. `minutes: :default` goes back to their
  # default. `series` covers every date of a repeating event, replacing any set on one of them.
  # One date on its own is written down first when it has no row yet to hang the reminder off.
  def self.set!(user, item, minutes:, series: false)
    if series && item.agenda_schedule_id.present?
      where(user: user, agenda_item_id: item.agenda_schedule.agenda_items.select(:id)).destroy_all
      return save_for!(user, { agenda_schedule_id: item.agenda_schedule_id }, minutes)
    end

    item = item.materialize! if item.phantom?
    save_for!(user, { agenda_item_id: item.id }, minutes)
  end

  # Whatever came in (one, a list, nothing) as a list: those from the start as numbers, the
  # nearest first, then the rest. Anything that isn't a reminder is kept for `check` to refuse.
  def self.list(minutes)
    leads = Array(minutes).compact_blank.map { |lead|
      anchor, ahead = split(lead)
      next lead.to_s if anchor.nil?

      anchor == :start ? ahead : "#{anchor}-#{ahead}"
    }
    leads.uniq.sort_by { |lead|
      anchor, ahead = split(lead)
      [ANCHORS.keys.index(anchor) || ANCHORS.size, ahead.to_i]
    }
  end

  # What it's timed from and how many minutes ahead of that, or nil when it isn't a reminder.
  def self.split(lead)
    found = LEAD.match(lead.to_s)
    found && [(found[:anchor] || :start).to_sym, found[:minutes].to_i]
  end

  # For anything keeping such a list: this, and AgendaPreference's default.
  def self.check(record, column)
    given = list(record.public_send(column))
    record.errors.add(column, "can be at most #{MOST} reminders") if given.size > MOST
    leads = given.map { |lead| split(lead) }
    return record.errors.add(column, "has one that isn't a reminder") if leads.any?(&:nil?)

    record.errors.add(column, "can be up to 4 weeks ahead") if leads.any? { |_anchor, ahead| ahead > MAX_MINUTES }
  end

  # "10 minutes before and 1 day before", as a reply or a card would say it.
  def self.words(minutes)
    list(minutes).map { |lead| words_for(lead) }.to_sentence.presence || "none"
  end

  def self.words_for(lead)
    anchor, minutes = split(lead)
    return ON_TIME.fetch(anchor).downcase_first if minutes.zero?

    "#{length_words(minutes)} #{ANCHORS.fetch(anchor)}"
  end

  def self.length_words(minutes)
    { day: 1440, hour: 60 }.each { |unit, size|
      return "#{minutes / size} #{unit.to_s.pluralize(minutes / size)}" if (minutes % size).zero?
    }
    return "#{minutes} #{"minute".pluralize(minutes)}" if minutes < 60

    "#{minutes / 60}h #{minutes % 60}m"
  end

  private_class_method :words_for, :length_words

  def self.save_for!(user, subject, minutes)
    reminder = find_or_initialize_by(user: user, **subject)
    if minutes == :default
      reminder.destroy! if reminder.persisted?
      return nil
    end

    reminder.update!(minutes: minutes)
    reminder
  end
  private_class_method :save_for!

  def minutes=(value)
    super(self.class.list(value))
  end

  def subject = agenda_item || agenda_schedule

  private

  def one_subject
    return if [agenda_item_id, agenda_schedule_id].compact.one?

    errors.add(:base, "A reminder is for one event or one series")
  end

  # The page reads a person's reminders from their preferences.
  def broadcast_preferences
    AgendaPreference.for(user).broadcast!
  end
end

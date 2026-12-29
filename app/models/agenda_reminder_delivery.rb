# == Schema Information
#
# Table name: agenda_reminder_deliveries
#
#  id             :bigint           not null, primary key
#  occurrence_key :string           not null
#  created_at     :datetime         not null
#  user_id        :bigint           not null
#

# A reminder that has gone to someone, so it never goes twice. The key names
# the event, the time it was for and which reminder it was, so each of
# someone's reminders goes once, and moving the event sends them again.
class AgendaReminderDelivery < ApplicationRecord
  KEPT_FOR = 5.weeks

  belongs_to :user

  # A date of a series is keyed by the series: it has no row of its own until
  # something writes one, which can happen between the reminder and the start. One
  # changed without being moved is still that date.
  def self.key_for(item, ahead)
    in_place = !item.detached? || item.start_at == item.original_start_at
    series = item.agenda_schedule_id.present? && in_place
    "#{series ? "series-#{item.agenda_schedule_id}" : "item-#{item.id}"}@#{item.start_at.to_i}-#{ahead}"
  end

  # True the first time only, whichever process asks.
  def self.claim!(user, item, ahead)
    attrs = { user_id: user.id, occurrence_key: key_for(item, ahead), created_at: Time.current }
    insert(attrs, unique_by: [:user_id, :occurrence_key]).rows.any? # rubocop:disable Rails/SkipsModelValidations
  end

  def self.delivered?(user, item, aheads)
    exists?(user_id: user.id, occurrence_key: aheads.map { |ahead| key_for(item, ahead) })
  end

  def self.prune!
    where(created_at: ...KEPT_FOR.ago).delete_all
  end
end

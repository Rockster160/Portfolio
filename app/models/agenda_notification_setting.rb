# == Schema Information
#
# Table name: agenda_notification_settings
#
#  id                          :bigint           not null, primary key
#  notify_answers              :boolean          default(TRUE), not null
#  notify_event_oneoff         :boolean          default(TRUE), not null
#  notify_event_recurring      :boolean          default(TRUE), not null
#  notify_invocation_oneoff    :boolean          default(FALSE), not null
#  notify_invocation_recurring :boolean          default(FALSE), not null
#  notify_task_oneoff          :boolean          default(TRUE), not null
#  notify_task_recurring       :boolean          default(TRUE), not null
#  created_at                  :datetime         not null
#  updated_at                  :datetime         not null
#  agenda_id                   :bigint           not null
#  user_id                     :bigint           not null
#
class AgendaNotificationSetting < ApplicationRecord
  belongs_to :user
  belongs_to :agenda

  validates :user_id, uniqueness: { scope: :agenda_id }

  # Invocations default off — the invocation worker already fires its own
  # Arcana/Incantation action, so a push is opt-in.
  DEFAULTS = {
    task_oneoff:          true,
    task_recurring:       true,
    event_oneoff:         true,
    event_recurring:      true,
    invocation_oneoff:    false,
    invocation_recurring: false,
  }.freeze

  # Each kind's switches, and whether they hear the answers of people they ask to its events.
  ATTRIBUTES = [*DEFAULTS.keys.map { |key| :"notify_#{key}" }, :notify_answers].freeze

  PERMITTED_KINDS = %w[task event invocation].freeze

  # Returns the persisted row or an unsaved defaults instance so callers
  # can `.notify_for?` uniformly without checking presence.
  def self.for(user, agenda)
    return new(user: user, agenda: agenda) if user.blank? || agenda.blank?

    find_by(user_id: user.id, agenda_id: agenda.id) ||
      new(user: user, agenda: agenda)
  end

  def serialize_for_client
    { agenda_id: agenda_id }.merge(ATTRIBUTES.index_with { |attribute| public_send(attribute) })
  end

  def notify_for?(item)
    return false unless PERMITTED_KINDS.include?(item.kind.to_s)

    attr = "notify_#{item.kind}_#{item.recurring? ? 'recurring' : 'oneoff'}"
    public_send(attr)
  end

  after_initialize do
    DEFAULTS.each do |key, default|
      attr = "notify_#{key}"
      self[attr] = default if self[attr].nil?
    end
  end
end

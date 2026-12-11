class RenameStoredInvocationKeys < ActiveRecord::Migration[8.0]
  # Each is read the moment the new code runs: an armed vow when it comes due, an agenda item's
  # invocation when its time passes, the notification grid on its next page load.
  COLUMNS = {
    vows:                         { trigger: :invoke },
    agenda_items:                 { trigger_expression: :invocation_expression },
    agenda_schedules:             { trigger_expression: :invocation_expression },
    agenda_notification_settings: {
      notify_trigger_oneoff:    :notify_invocation_oneoff,
      notify_trigger_recurring: :notify_invocation_recurring,
    },
  }.freeze

  def up
    COLUMNS.each { |table, columns| columns.each { |old, new| rename_column(table, old, new) } }
  end

  def down
    COLUMNS.each { |table, columns| columns.each { |old, new| rename_column(table, new, old) } }
  end
end

# How long before an event its reminder comes: 0 is when it starts, and none is no reminder.
class AddDefaultReminderMinutesToAgendaPreferences < ActiveRecord::Migration[8.0]
  def change
    add_column :agenda_preferences, :default_reminder_minutes, :integer, default: 0
  end
end

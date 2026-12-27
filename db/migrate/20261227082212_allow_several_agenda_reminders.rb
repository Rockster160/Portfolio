# Each reminder is minutes before the start, so an event can have several. An empty list is none.
class AllowSeveralAgendaReminders < ActiveRecord::Migration[8.0]
  def up
    change_column_default :agenda_preferences, :default_reminder_minutes, from: 0, to: nil
    to_list(:agenda_preferences, :default_reminder_minutes)
    to_list(:agenda_reminders, :minutes)
    change_column_default :agenda_preferences, :default_reminder_minutes, from: nil, to: [0]
    change_column_default :agenda_reminders, :minutes, from: nil, to: []
  end

  def down
    change_column_default :agenda_preferences, :default_reminder_minutes, from: [0], to: nil
    change_column_default :agenda_reminders, :minutes, from: [], to: nil
    to_single(:agenda_preferences, :default_reminder_minutes)
    to_single(:agenda_reminders, :minutes)
    change_column_default :agenda_preferences, :default_reminder_minutes, from: nil, to: 0
  end

  private

  def to_list(table, column)
    change_column(
      table, column, :integer,
      array: true,
      using: "CASE WHEN #{column} IS NULL THEN '{}'::integer[] ELSE ARRAY[#{column}] END"
    )
    change_column_null table, column, false
  end

  def to_single(table, column)
    change_column_null table, column, true
    change_column table, column, :integer, array: false, using: "#{column}[1]"
  end
end

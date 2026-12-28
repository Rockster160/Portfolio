# A reminder can be timed from when to leave or from the end as well as from the start
# (AgendaReminder), which takes a word beside the number. The default becomes an hour before,
# for anyone still on the old one too.
class DefaultAgendaRemindersToAnHour < ActiveRecord::Migration[8.0]
  LISTS = { agenda_preferences: :default_reminder_minutes, agenda_reminders: :minutes }.freeze

  def up
    retype(:string)
    change_column_default :agenda_preferences, :default_reminder_minutes, ["60"]
    change_column_default :agenda_reminders, :minutes, []
    execute(
      <<~SQL.squish,
        UPDATE agenda_preferences SET default_reminder_minutes = '{60}', updated_at = NOW()
        WHERE default_reminder_minutes = '{0}'
      SQL
    )
  end

  # Only the ones from the start fit the old column.
  def down
    LISTS.each { |table, column|
      execute(
        <<~SQL.squish,
          UPDATE #{table} SET #{column} = ARRAY(
            SELECT entry FROM unnest(#{column}) AS entry WHERE entry ~ '^[0-9]+$'
          )
        SQL
      )
    }
    retype(:integer)
    change_column_default :agenda_preferences, :default_reminder_minutes, [0]
    change_column_default :agenda_reminders, :minutes, []
  end

  private

  def retype(type)
    LISTS.each { |table, column|
      change_column_default table, column, nil
      change_column table, column, type, array: true, using: "#{column}::#{type == :string ? "varchar" : type}[]"
    }
  end
end

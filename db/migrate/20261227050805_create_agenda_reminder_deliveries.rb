class CreateAgendaReminderDeliveries < ActiveRecord::Migration[8.0]
  def change
    create_table :agenda_reminder_deliveries do |t|
      t.belongs_to :user, null: false, foreign_key: true, index: false
      t.string :occurrence_key, null: false

      t.datetime :created_at, null: false
    end

    add_index :agenda_reminder_deliveries, [:user_id, :occurrence_key], unique: true
    add_index :agenda_reminder_deliveries, :created_at
  end
end

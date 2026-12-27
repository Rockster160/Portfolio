class CreateAgendaReminders < ActiveRecord::Migration[8.0]
  def change
    create_table :agenda_reminders do |t|
      t.belongs_to :user, null: false, foreign_key: true, index: false
      t.belongs_to :agenda_item, foreign_key: { on_delete: :cascade }
      t.belongs_to :agenda_schedule, foreign_key: { on_delete: :cascade }
      # None is no reminder at all.
      t.integer :minutes

      t.timestamps
    end

    add_index :agenda_reminders, [:user_id, :agenda_item_id], unique: true
    add_index :agenda_reminders, [:user_id, :agenda_schedule_id], unique: true
  end
end

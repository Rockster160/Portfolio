class CreateAgendaGuests < ActiveRecord::Migration[8.0]
  def change
    create_table(:agenda_guests) { |t|
      t.references :agenda_item, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :contact, null: false, foreign_key: { on_delete: :cascade }
      t.integer :status, default: 0, null: false
      t.timestamps
    }
    add_index :agenda_guests, [:agenda_item_id, :contact_id], unique: true
  end
end

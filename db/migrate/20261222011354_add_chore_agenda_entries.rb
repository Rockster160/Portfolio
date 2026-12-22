class AddChoreAgendaEntries < ActiveRecord::Migration[8.0]
  def change
    add_column :chores, :show_on_agenda, :boolean, default: false, null: false
    add_reference :chore_households, :agenda, foreign_key: { on_delete: :nullify }
    add_reference :agenda_items, :chore, index: false, foreign_key: { on_delete: :cascade }
    add_index :agenda_items, [:chore_id, :agenda_id], unique: true
  end
end

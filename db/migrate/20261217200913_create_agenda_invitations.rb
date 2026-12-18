class CreateAgendaInvitations < ActiveRecord::Migration[8.0]
  def change
    create_table(:agenda_invitations) { |t|
      t.references :agenda_item, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.references :invited_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.integer :status, default: 0, null: false
      t.datetime :responded_at
      t.timestamps
    }
    add_index :agenda_invitations, [:agenda_item_id, :user_id], unique: true
  end
end

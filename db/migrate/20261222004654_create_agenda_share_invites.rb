class CreateAgendaShareInvites < ActiveRecord::Migration[8.0]
  def change
    create_table :agenda_share_invites do |t|
      t.references :agenda, null: false, foreign_key: { on_delete: :cascade }
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.references :invited_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.integer :permission, null: false, default: 1

      t.timestamps
    end
    add_index :agenda_share_invites, [:agenda_id, :user_id], unique: true
  end
end

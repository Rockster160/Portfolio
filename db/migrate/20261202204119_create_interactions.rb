class CreateInteractions < ActiveRecord::Migration[7.1]
  def change
    create_table :interactions do |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :parent, foreign_key: { to_table: :interactions, on_delete: :nullify }
      t.references :reverts, foreign_key: { to_table: :interactions, on_delete: :nullify }
      t.references :undo, foreign_key: { to_table: :interactions, on_delete: :nullify }, index: false
      t.integer :source, null: false
      t.integer :kind, null: false
      t.text :label
      t.datetime :undone_at
      t.timestamps
    end
    add_index :interactions, [:user_id, :kind, :created_at]
    add_index :interactions, :created_at

    create_table :interaction_effects do |t|
      t.references :interaction, null: false, foreign_key: { on_delete: :cascade }
      t.integer :kind, null: false
      t.text :target_type, null: false
      t.text :target_id
      t.integer :op, null: false
      t.jsonb :before
      t.jsonb :after
      t.text :label
      t.datetime :created_at, null: false
    end
    add_index :interaction_effects, :created_at
    add_index :interaction_effects, [:target_type, :target_id]

    add_reference :scheduled_triggers, :interaction, foreign_key: { on_delete: :nullify }
    add_reference :buddy_activities, :interaction, foreign_key: { on_delete: :nullify }
  end
end

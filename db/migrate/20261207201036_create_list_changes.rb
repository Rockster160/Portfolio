class CreateListChanges < ActiveRecord::Migration[8.0]
  def change
    create_table :list_changes do |t|
      t.uuid :uuid, null: false
      t.references :user, null: false, foreign_key: true
      t.references :list, null: false, foreign_key: true, type: :integer
      t.references :list_item, foreign_key: true, type: :integer
      t.text :kind, null: false
      t.jsonb :payload, null: false, default: {}
      t.datetime :pressed_at
      t.text :result, null: false
      t.timestamps
    end
    add_index :list_changes, :uuid, unique: true
  end
end

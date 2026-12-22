class CreateBoxShares < ActiveRecord::Migration[8.0]
  def change
    create_table :box_shares do |t|
      t.text :box_key, null: false
      t.references :user, foreign_key: { on_delete: :cascade }
      t.references :chore_household, foreign_key: { on_delete: :cascade }
      t.integer :permission, null: false, default: 1

      t.timestamps
    end
    add_index :box_shares, [:box_key, :user_id], unique: true, where: "user_id IS NOT NULL"
    add_index :box_shares, [:box_key, :chore_household_id], unique: true, where: "chore_household_id IS NOT NULL"
    add_check_constraint :box_shares, "num_nonnulls(user_id, chore_household_id) = 1", name: "box_shares_one_target"

    add_column :boxes, :own_sharing, :boolean, null: false, default: false
    add_column :boxes, :viewer_ids, :bigint, array: true, null: false, default: []
    add_column :boxes, :editor_ids, :bigint, array: true, null: false, default: []
    add_index :boxes, :viewer_ids, using: :gin
  end
end

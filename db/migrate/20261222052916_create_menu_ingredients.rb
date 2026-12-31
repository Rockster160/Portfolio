class CreateMenuIngredients < ActiveRecord::Migration[8.0]
  def change
    create_table(:menu_ingredients) { |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.text :name, null: false
      t.string :assume, null: false
      t.timestamps
    }
    add_index :menu_ingredients, "user_id, LOWER(name)", unique: true
  end
end

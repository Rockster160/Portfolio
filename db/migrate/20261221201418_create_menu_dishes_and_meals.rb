class CreateMenuDishesAndMeals < ActiveRecord::Migration[8.0]
  def change
    create_table(:menu_dishes) { |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.text :name, null: false
      t.string :course, null: false, default: "entree"
      t.text :meals, array: true, null: false, default: []
      t.integer :effort, null: false, default: 2
      t.jsonb :side_groups, null: false, default: []
      t.references :recipe, type: :integer, foreign_key: { on_delete: :nullify }
      t.references :meal_builder, foreign_key: { on_delete: :nullify }
      t.text :meal_item
      t.text :ingredients
      t.integer :sort_order, null: false, default: 0
      t.timestamps
    }

    create_table(:menu_meals) { |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.date :date, null: false
      t.string :meal, null: false
      t.references :dish, foreign_key: { to_table: :menu_dishes, on_delete: :cascade }
      t.integer :side_ids, array: true, null: false, default: []
      t.integer :energy
      t.timestamps
    }
    add_index :menu_meals, [:user_id, :date, :meal], unique: true
  end
end

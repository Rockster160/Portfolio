class AddTimersToRecipes < ActiveRecord::Migration[8.0]
  def change
    add_column :recipes, :timers, :text
  end
end

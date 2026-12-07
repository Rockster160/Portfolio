class AddShowCountToUserLists < ActiveRecord::Migration[8.0]
  def change
    add_column :user_lists, :show_count, :boolean, null: false, default: true
  end
end

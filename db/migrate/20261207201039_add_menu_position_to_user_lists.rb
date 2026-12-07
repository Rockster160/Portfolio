class AddMenuPositionToUserLists < ActiveRecord::Migration[8.0]
  def change
    add_column :user_lists, :menu_position, :integer
  end
end

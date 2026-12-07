class RemoveShowCountFromUserLists < ActiveRecord::Migration[8.0]
  def change
    remove_column :user_lists, :show_count, :boolean, null: false, default: true
  end
end

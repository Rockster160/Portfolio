class AddVersionToLists < ActiveRecord::Migration[8.0]
  def change
    add_column :lists, :version, :bigint, null: false, default: 0
  end
end

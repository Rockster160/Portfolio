class AddHotLinkPlacesToUsers < ActiveRecord::Migration[8.0]
  def change
    add_column :users, :hot_link_places, :jsonb, null: false, default: {}
  end
end

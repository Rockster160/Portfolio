class AddHotLinkPagesToUsers < ActiveRecord::Migration[8.0]
  def change
    add_column :users, :hot_link_pages, :jsonb, default: [], null: false
  end
end

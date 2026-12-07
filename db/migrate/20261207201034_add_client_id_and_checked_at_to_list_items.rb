class AddClientIdAndCheckedAtToListItems < ActiveRecord::Migration[8.0]
  def change
    add_column :list_items, :client_id, :uuid
    add_column :list_items, :checked_at, :datetime
    add_index :list_items, [:list_id, :client_id], unique: true, where: "client_id IS NOT NULL"
  end
end

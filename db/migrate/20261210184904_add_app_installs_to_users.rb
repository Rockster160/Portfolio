class AddAppInstallsToUsers < ActiveRecord::Migration[7.1]
  def change
    add_column :users, :app_installs, :jsonb, default: [], null: false
  end
end

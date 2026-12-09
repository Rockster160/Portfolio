class AddWaitingOnToAppDevices < ActiveRecord::Migration[8.0]
  def change
    add_column :app_devices, :waiting_on, :jsonb, default: [], null: false
  end
end

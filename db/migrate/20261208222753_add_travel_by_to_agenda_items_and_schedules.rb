class AddTravelByToAgendaItemsAndSchedules < ActiveRecord::Migration[7.1]
  def change
    add_column :agenda_items, :travel_by, :string, default: "car", null: false
    add_column :agenda_schedules, :travel_by, :string, default: "car", null: false
  end
end

class AllowNamesOnAgendaGuests < ActiveRecord::Migration[8.0]
  def change
    add_column :agenda_guests, :name, :text
    change_column_null :agenda_guests, :contact_id, true
  end
end

class AddCastNoteToSpells < ActiveRecord::Migration[8.0]
  def change
    add_column :spells, :cast_note, :text
  end
end

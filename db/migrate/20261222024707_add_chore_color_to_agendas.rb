class AddChoreColorToAgendas < ActiveRecord::Migration[8.0]
  def change
    add_column :agendas, :chore_color, :string
  end
end

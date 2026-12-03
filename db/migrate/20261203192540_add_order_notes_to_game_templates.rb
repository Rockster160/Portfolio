class AddOrderNotesToGameTemplates < ActiveRecord::Migration[8.0]
  def change
    add_column :game_templates, :order_notes, :text
  end
end

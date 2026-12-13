class AddTagsToGameTemplates < ActiveRecord::Migration[8.0]
  def change
    add_column :game_templates, :tags, :text, array: true, default: [], null: false
  end
end

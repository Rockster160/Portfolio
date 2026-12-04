class AddShortKeyToGameTemplates < ActiveRecord::Migration[7.1]
  def up
    add_column :game_templates, :short_key, :text
    add_index :game_templates, :short_key, unique: true

    # Oldest first, so the games played longest get the plainest keys.
    GameTemplate.reset_column_information
    GameTemplate.where(short_key: nil).order(:id).each { |template|
      template.update_column(:short_key, GameTemplate.short_key_for(template.name))
    }

    change_column_null :game_templates, :short_key, false
  end

  def down
    remove_index :game_templates, :short_key
    remove_column :game_templates, :short_key
  end
end

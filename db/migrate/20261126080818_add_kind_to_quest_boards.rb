class AddKindToQuestBoards < ActiveRecord::Migration[8.0]
  def change
    add_column :quest_boards, :kind, :string, null: false, default: "quests"
  end
end

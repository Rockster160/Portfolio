class AddJoinTokenToAgendas < ActiveRecord::Migration[8.0]
  def change
    add_column :agendas, :join_token, :string
    add_index :agendas, :join_token, unique: true, where: "join_token IS NOT NULL"
  end
end

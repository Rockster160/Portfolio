class CreateOnceKeys < ActiveRecord::Migration[8.0]
  def change
    create_table :once_keys do |t|
      t.text :key, null: false
      t.datetime :created_at, null: false
    end
    add_index :once_keys, :key, unique: true
  end
end

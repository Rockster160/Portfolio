class CreateReadings < ActiveRecord::Migration[7.1]
  def change
    create_table :reading_keys do |t|
      t.references :user, null: false, foreign_key: true, index: false
      t.text :key, null: false
      t.integer :kind, null: false
      t.text :name
      t.text :unit
      t.bigint :open_reading_id
      t.references :writer, polymorphic: true, index: false
      t.datetime :written_at
      t.timestamps
    end
    add_index :reading_keys, [:user_id, :key], unique: true
    add_index :reading_keys, [:user_id, :key], opclass: { key: :text_pattern_ops },
      name: "index_reading_keys_on_user_id_and_key_prefix"

    create_table :readings do |t|
      t.references :reading_key, null: false, foreign_key: true, index: false
      t.decimal :number
      t.text :text
      t.decimal :lat
      t.decimal :lng
      t.datetime :recorded_at, null: false
      t.datetime :last_seen_at, null: false
      t.integer :count, null: false, default: 1
      t.datetime :created_at, null: false
    end
    add_index :readings, [:reading_key_id, :recorded_at]

    create_table :reading_rules do |t|
      t.references :user, null: false, foreign_key: true, index: false
      t.text :pattern, null: false
      t.integer :mode, null: false, default: 0
      t.decimal :threshold
      t.timestamps
    end
    add_index :reading_rules, [:user_id, :pattern], unique: true
  end
end

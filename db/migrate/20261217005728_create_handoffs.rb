class CreateHandoffs < ActiveRecord::Migration[8.0]
  def change
    create_table(:handoffs) { |t|
      t.references :user, null: false, foreign_key: true
      t.references :feature_build, foreign_key: true
      t.string :name, null: false
      t.string :title, null: false
      t.string :sha, null: false
      t.string :host
      t.jsonb :paths, default: [], null: false
      t.datetime :taken_at
      t.datetime :shipped_at
      t.text :error
      t.timestamps
    }
    add_index :handoffs, :name, unique: true
  end
end

class CreateProgressBars < ActiveRecord::Migration[8.0]
  def change
    create_table(:progress_bars) { |t|
      t.references :user, null: false, foreign_key: true
      t.text :key, null: false
      t.text :title, null: false
      t.text :icon
      t.text :color
      t.datetime :starts_at
      t.datetime :ends_at
      t.timestamps
    }
    add_index :progress_bars, [:user_id, :key], unique: true
  end
end

class CreateModelPrints < ActiveRecord::Migration[8.0]
  def change
    create_table :model_prints do |t|
      t.references :user, null: false, foreign_key: true
      t.references :conversation, foreign_key: { on_delete: :nullify }
      t.string :name, null: false
      t.integer :timing, null: false, default: 0
      t.integer :copies, null: false, default: 1
      t.jsonb :settings, null: false, default: {}
      t.integer :status, null: false, default: 0
      t.string :path
      t.integer :seconds
      t.string :queue_item
      t.string :error
      t.datetime :started_at
      t.datetime :finished_at
      t.timestamps
    end
    add_index :model_prints, :status
  end
end

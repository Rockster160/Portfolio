class CreateJilDrafts < ActiveRecord::Migration[7.1]
  def change
    create_table :jil_drafts do |t|
      t.references :user, null: false, foreign_key: true
      t.references :byte_conversation, foreign_key: true
      t.references :task, foreign_key: true
      t.integer :status, null: false, default: 0
      t.integer :action
      t.text :request, null: false
      t.uuid :session_id, null: false
      t.jsonb :proposal, null: false, default: {}
      t.jsonb :before, null: false, default: {}
      t.text :summary
      t.text :question
      t.text :error
      t.bigint :activity_id
      t.datetime :proposed_at
      t.datetime :decided_at
      t.datetime :close_at
      t.datetime :closed_at

      t.timestamps
    end
    add_index :jil_drafts, [:user_id, :status]
  end
end

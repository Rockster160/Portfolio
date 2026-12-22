class CreateMailDeliveries < ActiveRecord::Migration[7.1]
  def change
    create_table(:mail_deliveries) { |t|
      t.references :user, foreign_key: true
      t.references :record, polymorphic: true
      t.string :kind, null: false
      t.integer :state, null: false, default: 0
      t.string :from_address
      t.string :to_addresses, array: true, null: false, default: []
      t.string :cc_addresses, array: true, null: false, default: []
      t.string :bcc_addresses, array: true, null: false, default: []
      t.string :subject
      t.string :message_id
      t.string :ses_message_id
      t.text :smtp_reply
      t.string :error_class
      t.text :error_message
      t.jsonb :recipients, null: false, default: {}
      t.jsonb :events, null: false, default: []
      t.boolean :body_kept, null: false, default: true
      t.datetime :sent_at
      t.datetime :delivered_at
      t.datetime :failed_at

      t.timestamps
    }

    add_index :mail_deliveries, [:state, :created_at]
    add_index :mail_deliveries, :created_at
    add_index :mail_deliveries, :message_id
    add_index :mail_deliveries, :ses_message_id, unique: true
  end
end

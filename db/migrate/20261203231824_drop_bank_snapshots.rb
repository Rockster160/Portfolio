class DropBankSnapshots < ActiveRecord::Migration[7.1]
  def change
    drop_table :bank_balance_snapshots do |t|
      t.references :bank_account, null: false, foreign_key: true, index: false
      t.date :captured_on, null: false
      t.bigint :balance_cents, null: false
      t.bigint :available_balance_cents
      t.datetime :balance_date
      t.timestamps
      t.index [:bank_account_id, :captured_on], unique: true
      t.index :captured_on
    end

    drop_table :bank_total_snapshots do |t|
      t.date :captured_on, null: false
      t.bigint :total_cents, null: false
      t.boolean :estimated, default: false, null: false
      t.timestamps
      t.index :captured_on, unique: true
    end
  end
end

class AddInteractionToExecutions < ActiveRecord::Migration[7.1]
  # The hot executions table takes writes all day, so its index is built
  # without locking it.
  disable_ddl_transaction!

  def change
    add_reference :executions, :interaction, index: { algorithm: :concurrently }
    add_foreign_key :executions, :interactions, on_delete: :nullify, validate: false
  end
end

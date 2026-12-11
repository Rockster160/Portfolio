class RenameExecutionsToCastLogs < ActiveRecord::Migration[8.0]
  TABLES = {
    executions:         :cast_logs,
    execution_payloads: :cast_log_payloads,
    execution_archives: :cast_log_archives,
  }.freeze

  # rename_table carries a sequenced primary key and every index named by Rails' own convention.
  # These are the rest: one named by hand, and the archive's key, which has no sequence because it
  # keeps the ids of the rows it was handed.
  INDEXES = {
    cast_logs:         {
      index_executions_on_compaction_candidates: :index_cast_logs_on_compaction_candidates,
    },
    cast_log_archives: { execution_archives_pkey: :cast_log_archives_pkey },
  }.freeze

  def up
    TABLES.each { |old, new| rename_table(old, new) }
    INDEXES.each { |table, names| names.each { |old, new| rename_index(table, old, new) } }
  end

  def down
    INDEXES.each { |table, names| names.each { |old, new| rename_index(table, new, old) } }
    TABLES.each { |old, new| rename_table(new, old) }
  end
end

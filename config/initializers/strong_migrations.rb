# A deploy migrates while the previous release is still serving, and that release keeps going
# until the new one answers. So a migration can't take away anything the old code still reads:
# stop using it in one deploy, then drop it in the next, inside `safety_assured { ... }`.
StrongMigrations.start_after = 20261229061028

# Only what breaks the old release. The gem's other checks are about locking tables far bigger
# than these.
StrongMigrations.enabled_checks = [
  :remove_column,
  :rename_column,
  :rename_table,
  :change_column,
  :change_column_null_postgresql,
].index_with { {} }

StrongMigrations.add_check { |method, (table, *)|
  if method == :drop_table
    stop!(
      "The previous release may still read #{table}. Deploy the code that stops using it " \
      "first, then drop it inside safety_assured { ... }.",
    )
  end
}

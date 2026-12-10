class AddRangeAndSpikeToReadingRules < ActiveRecord::Migration[7.1]
  def change
    add_column :reading_rules, :minimum, :decimal
    add_column :reading_rules, :maximum, :decimal
    add_column :reading_rules, :spike, :decimal
    add_column :reading_keys, :pending, :jsonb
  end
end

class AddPriorityBumpAndSkipRuleToChores < ActiveRecord::Migration[7.1]
  def change
    add_column :chores, :priority_bump, :integer
    add_column :chores, :priority_bumped_at, :datetime
    add_column :chores, :escalate_after_days, :integer
    add_column :chores, :escalate_to, :integer
    add_column :chores, :skip_if_done_within_days, :integer
  end
end

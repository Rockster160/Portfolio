class AddBranchSchemaToJilDrafts < ActiveRecord::Migration[8.0]
  def change
    add_column :jil_drafts, :branch_schema, :text
  end
end

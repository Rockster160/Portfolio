class AddSetupAfterMergeToFeatureBuilds < ActiveRecord::Migration[7.1]
  def change
    add_column :feature_builds, :setup_after_merge, :boolean, default: false, null: false
  end
end

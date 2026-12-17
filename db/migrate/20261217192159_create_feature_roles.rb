class CreateFeatureRoles < ActiveRecord::Migration[8.0]
  def change
    create_table(:feature_roles) { |t|
      t.string :name, null: false
      t.jsonb :flags, default: [], null: false
      t.integer :given_to, default: 0, null: false
      t.timestamps
    }

    create_table(:user_feature_roles) { |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :feature_role, null: false, foreign_key: { on_delete: :cascade }
      t.timestamps
    }
    add_index :user_feature_roles, [:user_id, :feature_role_id], unique: true

    add_column :users, :feature_flags, :jsonb, default: [], null: false
  end
end

require "rails_helper"

RSpec.describe StrongMigrations do
  def migrate(version: 20991231000000, &change)
    migration = Class.new(ActiveRecord::Migration[8.0]) { define_method(:change, &change) }
    ActiveRecord::Migration.suppress_messages {
      migration.new("Probe", version).migrate(:up)
    }
  end

  it "stops a migration that takes away what the previous release reads" do
    [
      -> { remove_column :lists, :name },
      -> { rename_column :lists, :name, :title },
      -> { rename_table :lists, :checklists },
      -> { drop_table :lists },
      -> { change_column_null :lists, :description, false },
    ].each do |change|
      expect { migrate(&change) }.to raise_error(StrongMigrations::UnsafeMigration)
    end
  end

  it "lets additions, and anything marked as already unused, through" do
    expect {
      migrate {
        add_column :lists, :probe, :string
        add_index :lists, :probe
        safety_assured { remove_column :lists, :probe }
      }
    }.not_to raise_error
  end
end

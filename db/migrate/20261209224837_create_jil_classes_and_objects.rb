class CreateJilClassesAndObjects < ActiveRecord::Migration[8.0]
  def change
    create_table :jil_classes do |t|
      t.references :user, null: false, foreign_key: true
      t.text :name, null: false
      t.integer :kind, null: false, default: 0
      t.jsonb :definition, null: false, default: {}
      t.timestamps
    end
    add_index :jil_classes, "user_id, lower(name)", unique: true, name: :index_jil_classes_on_user_and_name

    create_table :jil_objects do |t|
      t.references :user, null: false, foreign_key: true
      t.references :jil_class, null: false, foreign_key: { on_delete: :cascade }
      t.text :name, null: false
      t.jsonb :definition, null: false, default: {}
      t.jsonb :data, null: false, default: {}
      t.text :watches, array: true, null: false, default: []
      t.timestamps
    end
    add_index :jil_objects, "user_id, lower(name)", unique: true, name: :index_jil_objects_on_user_and_name
    add_index :jil_objects, :watches, using: :gin
  end
end

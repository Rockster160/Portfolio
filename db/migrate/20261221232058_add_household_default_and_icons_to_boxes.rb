class AddHouseholdDefaultAndIconsToBoxes < ActiveRecord::Migration[8.0]
  def up
    add_column :boxes, :icon, :text
    add_column :users, :household_box_access, :integer, null: false, default: 2

    # Boxes with no sharing set on them, or on anything they're in, open to the
    # rest of their owner's household.
    execute(
      <<~SQL.squish,
        UPDATE boxes SET viewer_ids = home.others, editor_ids = home.others
        FROM (
          SELECT mine.user_id, array_agg(theirs.user_id ORDER BY theirs.user_id) AS others
          FROM chore_household_memberships mine
          JOIN chore_household_memberships theirs
            ON theirs.chore_household_id = mine.chore_household_id AND theirs.user_id <> mine.user_id
          GROUP BY mine.user_id
        ) home
        WHERE boxes.user_id = home.user_id AND NOT boxes.own_sharing AND NOT EXISTS (
          SELECT 1 FROM boxes above WHERE above.own_sharing AND boxes.hierarchy_ids @> to_jsonb(above.param_key)
        )
      SQL
    )
  end

  def down
    remove_column :users, :household_box_access
    remove_column :boxes, :icon
  end
end

class RenameTalentAndDispelColumns < ActiveRecord::Migration[8.0]
  COLUMNS = {
    conversation_actions: { tool_name: :talent_name, tool_input: :talent_input },
    familiar_activities:  {
      tool_name: :talent_name,
      undone_at: :dispelled_at,
      undo_note: :dispel_note,
    },
    interactions:         { undo_id: :dispel_id, undone_at: :dispelled_at },
  }.freeze

  # Every column that saves a talent call, or a card, message or activity carrying one. Each is
  # read the moment a ritual runs, a reminder fires, a card is tapped or a thread is drawn.
  JSON_COLUMNS = {
    rituals:              [:steps],
    familiar_reminders:   [:action],
    lookouts:             [:metadata],
    conversation_actions: [:buttons, :talent_input],
    messages:             [:metadata],
    familiar_activities:  [:payload, :reverts],
  }.freeze

  KEYS = { "tool_name" => "talent_name", "tool_input" => "talent_input" }.freeze

  def up
    COLUMNS.each { |table, columns| columns.each { |old, new| rename_column(table, old, new) } }
    move_keys(KEYS, { "tool" => "talent" })
  end

  def down
    move_keys(KEYS.invert, { "talent" => "tool" })
    COLUMNS.each { |table, columns| columns.each { |old, new| rename_column(table, new, old) } }
  end

  # A reminder or lookout saves its call as `{ tool:, payload: }`, so the short key is renamed
  # only beside a `payload`: anywhere else it could be a word the person chose.
  def self.rename_keys(value, keys, short)
    case value
    when Hash
      call = value.key?("payload")
      value.to_h { |key, item|
        renamed = call && short.key?(key) ? short[key] : keys.fetch(key, key)
        [renamed, rename_keys(item, keys, short)]
      }
    when Array then value.map { |item| rename_keys(item, keys, short) }
    else value
    end
  end

  private

  def move_keys(keys, short)
    pattern = "\"(#{[*keys.keys, *short.keys].join("|")})\""
    JSON_COLUMNS.each do |table, columns|
      columns.each do |column|
        name = quote_column_name(column)
        rows = select_rows(
          "SELECT id, #{name} FROM #{quote_table_name(table)} " \
          "WHERE #{name}::text ~ #{quote(pattern)}",
        )
        rows.each do |id, json|
          old = JSON.parse(json)
          new = self.class.rename_keys(old, keys, short)
          next if new == old

          execute(
            "UPDATE #{quote_table_name(table)} SET #{name} = #{quote(new.to_json)}::jsonb " \
            "WHERE id = #{id.to_i}",
          )
        end
      end
    end
  end
end

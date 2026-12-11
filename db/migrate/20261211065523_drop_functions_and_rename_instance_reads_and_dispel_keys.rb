class DropFunctionsAndRenameInstanceReadsAndDispelKeys < ActiveRecord::Migration[8.0]
  TALENTS = { "undo_chore_completion" => "remove_chore_completion" }.freeze

  # A checklist row's own keys: whether it can still be dispelled, what the dispel said, and
  # the status and result flag of a row that has been.
  ROW_KEYS = { "undoable" => "dispellable", "undo_note" => "dispel_note" }.freeze
  ROW_STATUSES = { "undone" => "dispelled" }.freeze
  RESULT_KEYS = { "undone" => "dispelled" }.freeze
  NOTE_PREFIXES = { "Undone - " => "Dispelled - " }.freeze

  # Columns that save a talent call by name. Each is read the moment a ritual runs, a reminder
  # fires or a card is tapped, so the name moves here rather than later.
  TALENT_COLUMNS = {
    rituals:              :steps,
    familiar_reminders:   :action,
    lookouts:             :metadata,
    conversation_actions: :talent_input,
  }.freeze

  # Renaming the column renames its GIN index with it.
  def up
    drop_table(:functions)
    rename_column(:instances, :watches, :reads_instances)
    move(self.class.names)
  end

  def down
    move(self.class.names(back: true))
    rename_column(:instances, :reads_instances, :watches)
    create_table(:functions, id: :serial) { |t|
      t.text :title
      t.text :arguments
      t.text :description
      t.datetime :deploy_begin_at, precision: nil
      t.datetime :deploy_finish_at, precision: nil
      t.text :proposed_code
      t.text :results
      t.datetime :created_at, precision: nil, null: false
      t.datetime :updated_at, precision: nil, null: false
    }
  end

  def self.names(back: false)
    maps = {
      talents:  TALENTS,
      keys:     ROW_KEYS,
      statuses: ROW_STATUSES,
      result:   RESULT_KEYS,
      notes:    NOTE_PREFIXES,
    }
    back ? maps.transform_values(&:invert) : maps
  end

  # One checklist row under the given names. Its note is found under the key it has just been
  # given, so the same code runs both ways.
  def self.rename_row(row, names)
    return row unless row.is_a?(Hash)

    note_key = names[:keys].values.find { |key| key.end_with?("_note") }
    row.to_h { |key, item|
      key = names[:keys].fetch(key, key)
      item = (
        case key
        when "status" then names[:statuses].fetch(item, item)
        when "talent_name" then names[:talents].fetch(item, item)
        when "result" then rename_result(item, names[:result])
        when note_key then rename_note(item, names[:notes])
        else item
        end
      )
      [key, item]
    }
  end

  def self.rename_result(result, keys)
    result.is_a?(Hash) ? result.transform_keys { |key| keys.fetch(key, key) } : result
  end

  def self.rename_note(note, prefixes)
    return note unless note.is_a?(String)

    old, new = prefixes.find { |prefix, _| note.start_with?(prefix) }
    old ? new + note.delete_prefix(old) : note
  end

  # A saved talent call anywhere inside the value. The short `talent` key is only a talent
  # beside a `payload`; anywhere else it could be a word the person chose.
  def self.rename_talents(value, talents)
    case value
    when Hash
      call = value.key?("payload")
      value.to_h { |key, item|
        named = key == "talent_name" || (call && key == "talent")
        [key, named ? talents.fetch(item, item) : rename_talents(item, talents)]
      }
    when Array then value.map { |item| rename_talents(item, talents) }
    else value
    end
  end

  def self.rename_message(metadata, names)
    return metadata unless metadata.is_a?(Hash)

    renamed = rename_talents(metadata, names[:talents])
    return renamed unless renamed["buttons"].is_a?(Array)

    renamed.merge("buttons" => renamed["buttons"].map { |row| rename_row(row, names) })
  end

  private

  # Every row carrying one of the old words, found by its JSON text. A note's prefix only ever
  # sits beside its key, so the key is enough to find it.
  def move(names)
    pattern = names.except(:notes).values.flat_map(&:keys).join("|")
    names[:talents].each { |old, new|
      [:familiar_activities, :conversation_actions].each do |table|
        execute(
          "UPDATE #{quote_table_name(table)} SET talent_name = #{quote(new)} " \
          "WHERE talent_name = #{quote(old)}",
        )
      end
    }
    rewrite(:conversation_actions, :buttons, pattern) { |rows|
      rows.is_a?(Array) ? rows.map { |row| self.class.rename_row(row, names) } : rows
    }
    rewrite(:messages, :metadata, pattern) { |metadata| self.class.rename_message(metadata, names) }
    TALENT_COLUMNS.each { |table, column|
      rewrite(table, column, pattern) { |json| self.class.rename_talents(json, names[:talents]) }
    }
  end

  def rewrite(table, column, pattern)
    name = quote_column_name(column)
    rows = select_rows(
      "SELECT id, #{name} FROM #{quote_table_name(table)} WHERE #{name}::text ~ #{quote(pattern)}",
    )
    rows.each do |id, json|
      old = JSON.parse(json)
      new = yield(old)
      next if new == old

      execute(
        "UPDATE #{quote_table_name(table)} SET #{name} = #{quote(new.to_json)}::jsonb " \
        "WHERE id = #{id.to_i}",
      )
    end
  end
end

class RenameToArcanaAndFamiliar < ActiveRecord::Migration[7.1]
  TABLES = {
    tasks:               :spells,
    task_folders:        :tomes,
    shared_tasks:        :shared_spells,
    scheduled_triggers:  :vows,
    user_caches:         :crystals,
    user_secrets:        :ciphers,
    gpt_presets:         :oracles,
    prompts:             :summonses,
    jil_classes:         :archetypes,
    jil_objects:         :instances,
    jil_drafts:          :spell_drafts,
    jil_trigger_shapes:  :invocation_shapes,
    board_task_buttons:  :hearth_spell_buttons,
    buddy_activities:    :familiar_activities,
    buddy_alerts:        :omens,
    buddy_idea_notes:    :familiar_idea_notes,
    buddy_ideas:         :familiar_ideas,
    buddy_memories:      :lore,
    buddy_memory_notes:  :lore_notes,
    buddy_relays:        :familiar_relays,
    buddy_reminders:     :familiar_reminders,
    buddy_routines:      :rituals,
    buddy_usages:        :familiar_usages,
    buddy_watches:       :lookouts,
    byte_actions:        :conversation_actions,
    byte_conversations:  :conversations,
    byte_message_shares: :message_shares,
    byte_messages:       :messages,
  }.freeze

  # Keyed by the table's NEW name, since the tables move first.
  COLUMNS = {
    spells:               { cron: :prophecy, listener: :attunement, next_trigger_at: :next_cast_at,
                            last_trigger_at: :last_cast_at, task_folder_id: :tome_id,
                            buddy_enabled: :familiar_enabled },
    shared_spells:        { task_id: :spell_id },
    executions:           { task_id: :spell_id, trigger_scope: :invoked_scope },
    execution_archives:   { task_id: :spell_id, trigger_scope: :invoked_scope },
    hearth_spell_buttons: { task_id: :spell_id },
    spell_drafts:         { task_id: :spell_id, byte_conversation_id: :conversation_id },
    instances:            { jil_class_id: :archetype_id },
    lookouts:             { listener: :attunement, trigger_scope: :invoked_scope,
                            byte_conversation_id: :conversation_id },
    familiar_activities:  { byte_conversation_id: :conversation_id },
    omens:                { byte_conversation_id: :conversation_id, byte_message_id: :message_id },
    familiar_idea_notes:  { buddy_idea_id: :familiar_idea_id },
    lore_notes:           { buddy_memory_id: :lore_id },
    familiar_relays:      { to_byte_action_id: :to_conversation_action_id },
    familiar_reminders:   { byte_conversation_id: :conversation_id },
    familiar_usages:      { byte_conversation_id: :conversation_id, byte_message_id: :message_id },
    conversation_actions: { byte_conversation_id: :conversation_id, byte_message_id: :message_id },
    conversations:        { buddy_theme: :familiar_theme, buddy_expression: :familiar_expression,
                            buddy_sleep_until: :familiar_sleep_until, buddy_memories: :lore,
                            buddy_compile_after: :familiar_compile_after,
                            buddy_compiled_at: :familiar_compiled_at, buddy_topic: :familiar_topic,
                            buddy_topic_at: :familiar_topic_at },
    message_shares:       { byte_message_id: :message_id, byte_conversation_id: :conversation_id },
    messages:             { byte_conversation_id: :conversation_id },
    feature_builds:       { byte_conversation_id: :conversation_id, byte_message_id: :message_id },
    feature_requests:     { byte_conversation_id: :conversation_id, byte_message_id: :message_id },
    image_descriptions:   { byte_message_id: :message_id },
    interview_preps:      { byte_message_id: :message_id },
    recording_transcripts: { byte_conversation_id: :conversation_id },
    voice_note_audios:    { byte_conversation_id: :conversation_id },
    users:                { buddy_features: :familiar_features, byte_prefs: :familiar_prefs },
  }.freeze

  # Class names written into rows, which the code looks up by name.
  CLASS_NAMES = {
    "Task"             => "Spell",
    "TaskFolder"       => "Tome",
    "SharedTask"       => "SharedSpell",
    "ScheduledTrigger" => "Vow",
    "UserCache"        => "Crystal",
    "UserSecret"       => "Cipher",
    "GptPreset"        => "Oracle",
    "Prompt"           => "Summons",
    "JilClass"         => "Archetype",
    "JilObject"        => "Instance",
    "JilDraft"         => "SpellDraft",
    "JilTriggerShape"  => "InvocationShape",
    "BoardTaskButton"  => "HearthSpellButton",
    "BuddyActivity"    => "FamiliarActivity",
    "BuddyAlert"       => "Omen",
    "BuddyIdeaNote"    => "FamiliarIdeaNote",
    "BuddyIdea"        => "FamiliarIdea",
    "BuddyMemory"      => "Lore",
    "BuddyMemoryNote"  => "LoreNote",
    "BuddyRelay"       => "FamiliarRelay",
    "BuddyReminder"    => "FamiliarReminder",
    "BuddyRoutine"     => "Ritual",
    "BuddyUsage"       => "FamiliarUsage",
    "BuddyWatch"       => "Lookout",
    "ByteAction"       => "ConversationAction",
    "ByteConversation" => "Conversation",
    "ByteMessageShare" => "MessageShare",
    "ByteMessage"      => "Message",
  }.freeze

  TYPE_COLUMNS = {
    active_storage_attachments: :record_type,
    interaction_effects:        :target_type,
    reading_keys:               :writer_type,
  }.freeze

  # The activity log finds each row's talent by the name it was saved under, to undo it.
  TALENTS = {
    "run_jil_task"      => "cast_spell",
    "call_jil_function" => "cast_sigil",
    "trigger_jil_task"  => "invoke_spell",
    "schedule_function" => "schedule_sigil",
    "schedule_trigger"  => "vow",
    "change_jil_task"   => "change_spell",
    "apply_jil_draft"   => "apply_spell_draft",
    "answer_prompt"     => "answer_summons",
    "skip_prompt"       => "skip_summons",
    "save_routine"      => "save_ritual",
    "run_routine"       => "run_ritual",
    "edit_routine"      => "edit_ritual",
    "forget_routine"    => "forget_ritual",
    "search_memories"   => "search_lore",
    "set_board_groups"  => "set_hearth_groups",
    "undo"              => "dispel",
    "redo"              => "recast",
    "read_state"        => "read_enchantment",
    "change_state"      => "shift_enchantment",
  }.freeze

  # Web push subscriptions are filed under the app that asked for them, and phones under the app
  # they run.
  PUSH_CHANNELS = { "byte" => "familiar", "jarvis" => "speak" }.freeze

  def up
    TABLES.each { |old, new| rename_table(old, new) }
    COLUMNS.each { |table, columns| columns.each { |old, new| rename_column(table, old, new) } }
    rename_leftover_indexes

    TYPE_COLUMNS.each { |table, column| rename_values(table, column, CLASS_NAMES) }
    rename_values(:familiar_activities, :tool_name, TALENTS)
    rename_prefix(:conversation_actions, :tool_name, "buddy_", "familiar_")
    TALENTS.each { |old, new|
      rename_json_value(:conversation_actions, :tool_input, "tool_name", old, new)
    }
    rename_values(:user_push_subscriptions, :channel, PUSH_CHANNELS)
    change_column_default(:user_push_subscriptions, :channel, from: "jarvis", to: "speak")
    rename_values(:app_devices, :app, { "buddy" => "familiar" })
    change_column_default(:app_devices, :app, from: "buddy", to: "familiar")
    rename_json_key(:omens, :metadata, "board_only", "hearth_only")
    attune_to_new_scopes
    upgrade_enchantments
    rename_feature_keys(FEATURES)
  end

  # The first term of an attunement, the scope it answers to. A spell still attuned to `tell:`
  # hears nothing once the code invokes `incant`.
  SCOPES = {
    "tell"              => "incant",
    "prompt"            => "summons",
    "state-machine"     => "enchantment",
    "task"              => "spell",
    "jarvis_subscribed" => "speak_subscribed",
    "schedule"          => "vow",
  }.freeze

  # Armed vows also wait on the enchantment's wake.
  VOW_SCOPES = SCOPES.merge("state-machine-wake" => "enchantment-wake").freeze

  # Data keys of an `enchantment::` invocation.
  ENCHANTMENT_KEYS = {
    "class"   => "archetype",
    "machine" => "enchantment",
    "event"   => "shift",
    "check"   => "sign",
    "state"   => "form",
  }.freeze

  FEATURES = { "jil" => "arcana", "prompts" => "summons" }.freeze

  # Rewrites a stored hash from the earlier key names to the ones Enchantments::Definition and
  # Engine read: values -> traits, machines -> enchantments, states -> forms, events -> shifts,
  # checks -> signs. Handles an archetype's definition, an instance's own definition, and an
  # instance's data. A hash already in the new shape comes back unchanged.
  #
  # The standalone enchantment of an `enchantment`-kind archetype was called `state` and is now
  # `form`. `state` was a reserved name, so no other enchantment can be holding it.
  module DefinitionUpgrade
    module_function

    OLD_STANDALONE = "state".freeze
    STANDALONE = "form".freeze

    def definition(hash)
      out = hash.to_h.deep_stringify_keys.deep_dup
      rename(out, "values", "traits")
      rename(out, "machines", "enchantments")
      rename(out, "states", "forms")
      rename(out, "events", "shifts")
      rename(out, "checks", "signs")
      each_item(out, "enchantments") { |item| enchantment(item) }
      each_item(out, "shifts") { |item| shift(item) }
      each_item(out, "signs") { |item| sign(item) }
      out
    end

    def data(hash)
      out = hash.to_h.deep_stringify_keys.deep_dup
      rename(out, "states", "forms")
      rename(out, "checks", "signs")
      rename(out, "values", "traits")
      if out["forms"].is_a?(::Hash)
        out["forms"] = out["forms"].to_h { |name, record| [standalone(name), form_record(record)] }
      end
      if out["signs"].is_a?(::Hash)
        out["signs"] = out["signs"].transform_values { |record| sign_record(record) }
      end
      if out["timers"].is_a?(::Hash)
        out["timers"] = out["timers"].transform_values { |record| timer_record(record) }
      end
      out
    end

    def enchantment(item)
      return item unless item.is_a?(::Hash)

      rename(item, "states", "forms")
      item["name"] = standalone(item["name"]) if item.key?("name")
      item
    end

    def shift(item)
      return item unless item.is_a?(::Hash)

      item["routes"] = Array.wrap(item["routes"]).map { |route|
        next route unless route.is_a?(::Hash)

        rename(route, "machine", "enchantment")
        route["enchantment"] = standalone(route["enchantment"]) if route.key?("enchantment")
        route
      }
      item
    end

    def sign(item)
      return item unless item.is_a?(::Hash)

      item["parts"] = Array.wrap(item["parts"]).map { |part|
        part.is_a?(::Hash) ? rename(part, "check", "sign") : part
      }
      item
    end

    def form_record(record)
      return record unless record.is_a?(::Hash)

      rename(record, "state", "form")
      rename(record, "event", "shift")
    end

    def sign_record(record)
      return record unless record.is_a?(::Hash)

      rename(record, "value", "holds")
    end

    # A timer armed while a sign held remembers it as "sign:<since>"; a record that kept the
    # earlier prefix would read as newly armed and start over.
    def timer_record(record)
      return record unless record.is_a?(::Hash)

      arming = record["arming"]
      record["arming"] = arming.sub(/\Acheck:/, "sign:") if arming.is_a?(::String)
      record
    end

    def each_item(hash, key, &)
      hash[key] = Array.wrap(hash[key]).map(&) if hash.key?(key)
    end

    def standalone(name)
      name == OLD_STANDALONE ? STANDALONE : name
    end

    # The new key wins when both hold something; an empty new key gives way to the old one. The
    # old key goes either way.
    def rename(hash, from, to)
      return hash unless hash.key?(from)

      old = hash.delete(from)
      hash[to] = old if hash[to].blank?
      hash
    end
  end

  def self.attunement(text)
    return text if text.blank?

    out = text.sub(/\A(\s*)function\(/, '\1sigil(')
    out = out.sub(/\A(\s*)([\w-]+)(?=:|\s|\z)/) {
      "#{Regexp.last_match(1)}#{SCOPES.fetch(Regexp.last_match(2), Regexp.last_match(2))}"
    }
    out = out.gsub(/(?<![\w-])board-rings(?![\w-])/, "hearth-rings")
    return out unless out.match?(/\A\s*enchantment(?::|\s|\z)/)

    ENCHANTMENT_KEYS.reduce(out) { |memo, (old, new)| memo.gsub(/(?<![\w-])#{old}::/, "#{new}::") }
  end

  def attune_to_new_scopes
    select_rows("SELECT id, attunement FROM spells WHERE attunement IS NOT NULL").each do |id, text|
      new = self.class.attunement(text)
      update_row(:spells, id, attunement: new) if new != text
    end
    select_rows("SELECT id, attunement, invoked_scope FROM lookouts").each do |id, text, scope|
      attrs = {
        attunement:    self.class.attunement(text),
        invoked_scope: SCOPES.fetch(scope.to_s, scope),
      }
      attrs.select! { |key, value| value != { attunement: text, invoked_scope: scope }[key] }
      update_row(:lookouts, id, **attrs) if attrs.any?
    end
    select_rows("SELECT id, trigger FROM vows WHERE started_at IS NULL").each do |id, trigger|
      head, rest = trigger.to_s.split(":", 2)
      next unless VOW_SCOPES.key?(head)

      update_row(:vows, id, trigger: [VOW_SCOPES[head], rest].compact.join(":"))
    end
  end

  # Definitions and instance data move to forms/shifts/signs/traits now, because the first
  # touch of an instance after the deploy would otherwise save its state under the new keys
  # as empty.
  def upgrade_enchantments
    select_rows("SELECT id, definition FROM archetypes").each do |id, definition|
      old = JSON.parse(definition.to_s.presence || "{}")
      new = DefinitionUpgrade.definition(old)
      update_row(:archetypes, id, definition: new.to_json) if new != old
    end
    select_rows("SELECT id, definition, data FROM instances").each do |id, definition, data|
      old_definition = JSON.parse(definition.to_s.presence || "{}")
      old_data = JSON.parse(data.to_s.presence || "{}")
      new_definition = DefinitionUpgrade.definition(old_definition)
      new_data = DefinitionUpgrade.data(old_data)
      next if new_definition == old_definition && new_data == old_data

      update_row(:instances, id, definition: new_definition.to_json, data: new_data.to_json)
    end
  end

  # An omen held only on the wall hearth, like a pet's mood, is re-held every few minutes, so the
  # key has to be under its new name the moment the new code reads it.
  def rename_json_key(table, column, old, new)
    name = connection.quote_column_name(column)
    old, new = connection.quote(old), connection.quote(new)
    execute(
      "UPDATE #{connection.quote_table_name(table)} SET #{name} = " \
      "(#{name} - #{old}) || jsonb_build_object(#{new}, #{name}->#{old}) WHERE #{name} ? #{old}",
    )
  end

  # A person's familiar features gate which talents they're offered.
  def rename_feature_keys(names)
    names.each do |old, new|
      old, new = connection.quote(old), connection.quote(new)
      execute(
        "UPDATE users SET familiar_features = CASE WHEN familiar_features ? #{new} " \
        "THEN familiar_features - #{old} " \
        "ELSE (familiar_features - #{old}) || jsonb_build_array(#{new}) END " \
        "WHERE familiar_features ? #{old}",
      )
    end
  end

  def update_row(table, id, **attrs)
    sets = attrs.map { |column, value|
      "#{connection.quote_column_name(column)} = #{connection.quote(value)}"
    }
    execute(
      "UPDATE #{connection.quote_table_name(table)} SET #{sets.join(", ")} WHERE id = #{id.to_i}",
    )
  end

  # The data moves above are not undone: old attunements and enchantment keys would need the old
  # code, which a rollback restores along with these names.
  def down
    rename_feature_keys(FEATURES.invert)
    rename_json_key(:omens, :metadata, "hearth_only", "board_only")
    change_column_default(:app_devices, :app, from: "familiar", to: "buddy")
    rename_values(:app_devices, :app, { "familiar" => "buddy" })
    change_column_default(:user_push_subscriptions, :channel, from: "speak", to: "jarvis")
    rename_values(:user_push_subscriptions, :channel, PUSH_CHANNELS.invert)
    TALENTS.each { |old, new|
      rename_json_value(:conversation_actions, :tool_input, "tool_name", new, old)
    }
    rename_prefix(:conversation_actions, :tool_name, "familiar_", "buddy_")
    rename_values(:familiar_activities, :tool_name, TALENTS.invert)
    TYPE_COLUMNS.each { |table, column| rename_values(table, column, CLASS_NAMES.invert) }

    rename_leftover_indexes(back: true)
    COLUMNS.each { |table, columns| columns.each { |old, new| rename_column(table, new, old) } }
    TABLES.each { |old, new| rename_table(new, old) }
  end

  private

  # A form or checklist in a thread names the familiar code that answers it, like `buddy_form`.
  def rename_prefix(table, column, old, new)
    name = connection.quote_column_name(column)
    execute(
      "UPDATE #{connection.quote_table_name(table)} SET #{name} = #{connection.quote(new)} || " \
      "substr(#{name}, #{old.length + 1}) WHERE starts_with(#{name}, #{connection.quote(old)})",
    )
  end

  # A form waiting in a thread names the talent that answers it inside its saved input.
  def rename_json_value(table, column, key, old, new)
    name = connection.quote_column_name(column)
    execute(
      "UPDATE #{connection.quote_table_name(table)} SET #{name} = jsonb_set(#{name}, " \
      "#{connection.quote("{#{key}}")}, to_jsonb(#{connection.quote(new)}::text)) " \
      "WHERE #{name}->>#{connection.quote(key)} = #{connection.quote(old)}",
    )
  end

  def rename_values(table, column, names)
    names.each do |old, new|
      execute(
        "UPDATE #{quote_table_name(table)} SET #{quote_column_name(column)} = #{quote(new)} " \
        "WHERE #{quote_column_name(column)} = #{quote(old)}",
      )
    end
  end

  # Indexes named by hand keep their old words through a rename; these are the ones left.
  INDEXES = {
    "index_byte_conversations_on_buddy_compile_after" => "index_conversations_on_familiar_compile_after",
    "index_byte_conversations_on_user_bucket_activity" => "index_conversations_on_user_bucket_activity",
    "index_byte_conversations_on_one_primary_per_user" => "index_conversations_on_one_primary_per_user",
    "index_byte_messages_on_conversation_and_local_id" => "index_messages_on_conversation_and_local_id",
    "index_byte_message_shares_on_message_and_conversation" => "index_message_shares_on_message_and_conversation",
    "index_buddy_alerts_on_one_open_per_key"           => "index_omens_on_one_open_per_key",
    "idx_buddy_reminders_pending"                      => "idx_familiar_reminders_pending",
    "index_buddy_routines_pinned"                      => "index_rituals_pinned",
    "index_buddy_routines_on_user_and_name"            => "index_rituals_on_user_and_name",
    "index_jil_classes_on_user_and_name"               => "index_archetypes_on_user_and_name",
    "index_jil_objects_on_user_and_name"               => "index_instances_on_user_and_name",
    "index_user_secrets_on_user_id_LOWER_name"         => "index_ciphers_on_user_id_LOWER_name",
    "index_gpt_presets_on_user_id_LOWER_name"          => "index_oracles_on_user_id_LOWER_name",
    "index_scheduled_triggers_on_pending_execute_at"   => "index_vows_on_pending_execute_at",
    "index_scheduled_triggers_on_not_started"          => "index_vows_on_not_started",
  }.freeze

  def rename_leftover_indexes(back: false)
    names = back ? INDEXES.invert : INDEXES
    names.each do |old, new|
      execute("ALTER INDEX IF EXISTS #{connection.quote_column_name(old)} RENAME TO #{connection.quote_column_name(new)}")
    end
  end
end

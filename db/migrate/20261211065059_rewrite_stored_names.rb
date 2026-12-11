require_relative "20261210231345_rename_to_arcana_and_familiar"
require_relative "20261211051705_rename_talent_and_dispel_columns"

# Moves every value rows, saved spells, queued jobs and cache keys hold under the Jil, Buddy, Byte
# and Jarvis names onto the Arcana and Familiar ones, so the code never has to read an old name.
# Each section says `already applied` or `WROTE <n> <thing>`. A rewrite that would stop a spell
# validating raises before anything is written, which fails the deploy and rolls this back.
class RewriteStoredNames < ActiveRecord::Migration[8.0]
  Problem = Class.new(StandardError)

  # Class names saved spells were written with.
  CLASSES = {
    "Global"         => "Universal",
    "Custom"         => "Spellbook",
    "Task"           => "Spell",
    "GPT"            => "Oracle",
    "Buddy"          => "Familiar",
    "Prompt"         => "Summons",
    "PromptQuestion" => "SummonsQuestion",
    "Function"       => "Sigil",
    "Schedule"       => "Vow",
    "ScheduleData"   => "VowData",
  }.freeze

  # [class, old method] => [class, new method], by the class's new name. A method that moved to
  # another class names that class.
  METHODS = {
    [:Universal, :get_cache]                => [:Crystal, :read],
    [:Universal, :set_cache]                => [:Crystal, :write],
    [:Universal, :del_cache]                => [:Crystal, :clear],
    [:Universal, :trigger]                  => [:Universal, :vow],
    [:Universal, :triggerWith]              => [:Universal, :vowWith],
    [:Universal, :trigger_for]              => [:Universal, :vow_for],
    [:Universal, :trigger_for_end]          => [:Universal, :vow_for_end],
    [:Universal, :remove_trigger_for]       => [:Universal, :release_vow_for],
    [:Universal, :remove_triggers_by_scope] => [:Universal, :release_vows_by_scope],
    [:Universal, :triggerNow]               => [:Universal, :invoke],
    [:Universal, :triggerRaw]               => [:Universal, :invokeRaw],
    [:Universal, :triggerVia]               => [:Universal, :invokeVia],
    [:Universal, :stop_propagation]         => [:Universal, :counterspell],
    [:Universal, :function]                 => [:Universal, :sigil],
    [:Universal, :functionParams]           => [:Universal, :sigilParams],
    [:Universal, :undo]                     => [:Universal, :dispel],
    [:Universal, :redo]                     => [:Universal, :recast],
    [:Sigil, :call]                         => [:Sigil, :cast],
    [:Spell, :run]                          => [:Spell, :cast],
    [:Spell, :next_trigger_at]              => [:Spell, :next_cast_at],
    [:Oracle, :preset]                      => [:Oracle, :consult],
    [:Oracle, :presetJson]                  => [:Oracle, :consultJson],
    [:Familiar, :alert]                     => [:Familiar, :omen],
    [:Familiar, :boardAlert]                => [:Familiar, :hearthOmen],
    [:Familiar, :miniAlert]                 => [:Familiar, :miniOmen],
    [:Familiar, :clearMiniAlert]            => [:Familiar, :clearMiniOmen],
    [:Vow, :cancel!]                        => [:Vow, :release!],
    [:Vow, :cancelByTag]                    => [:Vow, :releaseByTag],
    [:Vow, :trigger]                        => [:Vow, :invoke],
    [:VowData, :trigger]                    => [:VowData, :invoke],
    [:Anchor, :trigger]                     => [:Anchor, :vow],
    [:Anchor, :untrigger]                   => [:Anchor, :release],
    [:Keyword, :FuncReturn]                 => [:Keyword, :SigilReturn],
    [:Keyword, :trigger]                    => [:Keyword, :invoke],
  }.freeze

  # Class methods, read as "Old.method(" in the code text once its class has been renamed.
  # Instance methods never match here, because a variable's name is never a class name.
  CLASS_METHODS = METHODS.to_h { |(klass, old), (new_klass, new)|
    ["#{klass}.#{old}(", "#{new_klass}.#{new}("]
  }.freeze

  # Instance methods, by the class of the variable they are called on.
  INSTANCE_METHODS = METHODS.each_with_object({}) { |((klass, old), (_, new)), out|
    next unless %i[Sigil Spell Oracle Vow].include?(klass)

    (out[klass.to_s] ||= {})[old.to_s] = new.to_s
  }.freeze

  ENCHANTMENT_KEYS = RenameToArcanaAndFamiliar::ENCHANTMENT_KEYS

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
    "ask_buddy"         => "ask_familiar",
    "read_state"        => "read_enchantment",
    "change_state"      => "shift_enchantment",
  }.freeze

  # Talent arguments that changed name, by the talent that takes them.
  TALENT_ARGS = {
    "change_spell"      => { "task" => "spell" },
    "schedule_reminder" => { "check_task" => "check_spell", "stop_listener" => "stop_attunement" },
    "vow"               => { "check_task" => "check_spell" },
    "set_timer"         => { "board" => "hearth", "stop_listener" => "stop_attunement" },
    "alarm"             => {
      "board"       => "hearth",
      "board_sound" => "hearth_sound",
      "listener"    => "attunement",
      "trigger"     => "when",
    },
    "set_rotation"      => { "board" => "hearth" },
    "remind_when"       => {
      "listener" => "attunement",
      "routine"  => "ritual",
      "trigger"  => "when",
    },
    "set_command"       => { "listener" => "attunement" },
    "edit_plan"         => { "listener" => "attunement", "trigger" => "when" },
  }.freeze

  # A sigil's own arguments that changed name, by the sigil's name.
  SIGIL_ARGS = { "yell" => { "board" => "hearth" } }.freeze

  # Sigils named for a hearth.
  HEARTH_SIGILS = { "Board Sound" => "Hearth Sound" }.freeze

  # Wording and keys in spell code that named a hearth, the yell a hearth shows and the omen it
  # holds. Each is matched whole, before the variables below are renamed.
  HEARTH_CODE = [
    ["Spellbook.BoardSound(", "Spellbook.HearthSound("],
    ['Keyword.NamedArg("board")', 'Keyword.NamedArg("hearth")'],
    [
      '"No board called #{board}, so nothing was yelled"',
      '"No hearth called #{hearth}, so nothing was yelled"',
    ],
    ['"Yelling on #{board}"', '"Yelling on #{hearth}"'],
    ['Familiar.yell("buddy-yell",', 'Familiar.yell("familiar-yell",'],
    ['Familiar.resolve("buddy-yell",', 'Familiar.resolve("familiar-yell",'],
    ['Familiar.hearthOmen("laundry-gate-board",', 'Familiar.hearthOmen("laundry-gate-hearth",'],
    ['Familiar.resolve("laundry-gate-board",', 'Familiar.resolve("laundry-gate-hearth",'],
  ].freeze

  # Variables holding a hearth, the hearth a yell goes to, or what a hearth's tile shows.
  HEARTH_VARIABLES = {
    "board"          => "hearth",
    "yBoard"         => "yHearth",
    "onBoard"        => "onHearth",
    "offBoard"       => "offHearth",
    "boardGroups"    => "hearthGroups",
    "emptyBoard"     => "emptyHearth",
    "emptyBoardData" => "emptyHearthData",
    "boardRings"     => "hearthRings",
    "boardRingsData" => "hearthRingsData",
    "boardMoving"    => "hearthMoving",
    "boardOpenNow"   => "hearthOpenNow",
    "boardShape"     => "hearthShape",
    "boardRestFill"  => "hearthRestFill",
    "boardFill"      => "hearthFill",
    "boardArrow"     => "hearthArrow",
    "boardSvg"       => "hearthSvg",
    "boardIcon"      => "hearthIcon",
    "boardLabel"     => "hearthLabel",
  }.freeze

  # Omen keys a spell raised on a hearth.
  OMEN_KEYS = { "laundry-gate-board" => "laundry-gate-hearth" }.freeze

  # Old address prefix => new, for links written into text. Longest first.
  PATHS = {
    "/jil/tasks"        => "/arcana/spells",
    "/jil/task_folders" => "/arcana/tomes",
    "/jil/cache"        => "/arcana/crystals",
    "/jil/secrets"      => "/arcana/ciphers",
    "/jil/gpt"          => "/arcana/oracles",
    "/jil/executions"   => "/arcana/logs",
    "/jil/classes"      => "/arcana/archetypes",
    "/jil/objects"      => "/arcana/instances",
    "/jil/p/"           => "/arcana/scrolls/",
    "/jil/f/"           => "/arcana/forms/",
    "/jil/trigger"      => "/arcana/invoke",
    "/webhooks/jil"     => "/arcana/cast",
    "/byte/board"       => "/familiar/hearth",
    "/byte/"            => "/familiar/",
    "/buddy/routines"   => "/familiar/rituals",
    "/buddy/alerts"     => "/familiar/omens",
    "/buddy/"           => "/familiar/",
    "byte.ardesian.com" => "familiar.ardesian.com",
  }.sort_by { |old, _new| -old.length }.to_h.freeze

  # Rows whose text can hold `[jil:ID]` embeds or links: model => columns.
  TEXT = {
    "Message"  => %w[body],
    "Page"     => %w[content],
    "Lore"     => %w[content summary],
    "LoreNote" => %w[body],
    "ListItem" => %w[name formatted_name],
  }.freeze

  DATA_STORAGE = {
    "buddy_ios_install_url"  => "familiar_ios_install_url",
    "byte_workspaces_mini"   => "mac_workspaces_mini",
    "byte_workspaces_laptop" => "mac_workspaces_laptop",
  }.freeze

  CRYSTALS = {
    "buddy_commands"    => "familiar_commands",
    "board_feed_groups" => "hearth_feed_groups",
  }.freeze

  PUSH_CHANNELS = { "byte" => "familiar", "jarvis" => "speak" }.freeze

  # What a hot link, a phone press and a notification button were called.
  HOT_LINK_KINDS = {
    "buddy"   => "familiar",
    "trigger" => "invocation",
    "task"    => "spell",
    "routine" => "ritual",
  }.freeze
  HOT_LINK_KIND_KEYS = %w[kind instead_kind sends_to send_as].freeze

  MESSAGE_KINDS = {
    "jil_draft"      => "spell_draft",
    "jil_draft_note" => "spell_draft_note",
    "jarvis"         => "speak",
    "buddy_trigger"  => "familiar_invocation",
  }.freeze

  # The talent an activity chip in a thread names, and the receipt for a spell spoken words cast.
  MESSAGE_TALENTS = TALENTS.merge("jarvis_task" => "speak_spell").freeze

  # Where a message came from, by the names the code now writes.
  MESSAGE_SOURCES = {
    "watch"               => "lookout",
    "watch_cancel"        => "lookout_cancel",
    "jil"                 => "arcana",
    "jil_command"         => "arcana_command",
    "jil_function_result" => "sigil_result",
  }.freeze

  # Top-level metadata keys: the omen a message shows, and the lookout that sent it.
  MESSAGE_KEYS = { "alert" => "omen", "watch_id" => "lookout_id" }.freeze

  # A quick actions block's options for the spell it shows.
  DASHBOARD_KEYS = {
    "task-id"          => "spell-id",
    "task-text-wrap"   => "spell-text-wrap",
    "task-center-text" => "spell-center-text",
    "task-vert-center" => "spell-vert-center",
  }.freeze

  # Conditions that name what they wait on by `kind`.
  CONDITIONS = [
    [:Vow, :condition],
    [:FamiliarReminder, :condition],
    [:Lookout, :condition],
  ].freeze

  # Where a timer, a lookout or a reminder keeps the hearth it rings on.
  HEARTH_KEYS = [
    [:Timer, :metadata],
    [:Lookout, :metadata],
    [:FamiliarReminder, :action],
  ].freeze

  # Columns a dispel snapshot saved under their old names, by the record it is of.
  EFFECT_KEYS = {
    "Vow"                       => { "trigger" => "invoke" },
    "AgendaItem"                => { "trigger_expression" => "invocation_expression" },
    "AgendaSchedule"            => { "trigger_expression" => "invocation_expression" },
    "AgendaNotificationSetting" => {
      "notify_trigger_oneoff"    => "notify_invocation_oneoff",
      "notify_trigger_recurring" => "notify_invocation_recurring",
    },
  }.freeze

  CAST_ERROR_CLASSES = %w[Jil::ExecutionError Arcana::ExecutionError].freeze

  WORKERS = {
    "JilScheduleWorker"          => "ProphecyWorker",
    "JilRunnerWorker"            => "VowRunnerWorker",
    "JilExecuteWorker"           => "CastWorker",
    "JilDraftWorker"             => "ScribeWorker",
    "JilDraftCloseWorker"        => "SpellDraftCloseWorker",
    "ByteJarvisWorker"           => "SpeakWorker",
    "ByteSyncWorker"             => "MacSyncWorker",
    "BuddyWatchActionWorker"     => "LookoutActionWorker",
    "BuddyMemoryPruneWorker"     => "LorePruneWorker",
    "BuddyBoardYellExpireWorker" => "FamiliarHearthYellExpireWorker",
    "Buddy::ProposalExecutorJob" => "Familiar::ProposalExecutorJob",
    "ExecutionArchiveWorker"     => "CastLogArchiveWorker",
    "ExecutionCompactWorker"     => "CastLogCompactWorker",
  }.freeze

  # Sidekiq's own keys (queues, sets, cron entries) and the scan-link nonces keep their names.
  KEEP_KEYS = Regexp.union(
    /\A(queue:|queues\z|schedule\z|retry\z|dead\z|processes|stat:|cron_job|monitor:last:)/,
    /jil_scan_run/,
  )

  MODELS = %i[
    Spell
    Archetype
    Message
    Page
    Lore
    LoreNote
    ListItem
    Ritual
    FamiliarReminder
    ConversationAction
    Lookout
    FamiliarActivity
    Crystal
    Conversation
    Interaction
    DataStorage
    AppDevice
    User
    UserDashboard
    Timer
    TimerPage
    Vow
    Summons
    CustomChart
    ErrorReport
    ErrorStatus
    AppDeviceSubmission
    QuestBoard
    InteractionEffect
    Omen
  ].freeze

  def up
    MODELS.each { |name| name.to_s.constantize.reset_column_information }

    hearth_sigils!
    spell_code!
    reserved_names!
    omen_keys!
    stored_text!
    talent_names!
    receipts!
    sigil_call_keys!
    glossary_terms!
    dispel_labels!
    stored_keys!
    push_channels!
    hot_links!
    stored_values!
    message_kinds!
    invocation_keys!
    cast_error_reports!
    sidekiq_jobs!
    cache_keys!
  end

  # Not undone: the code a rollback restores reads none of these values under either name.
  def down; end

  def report(label, count)
    say(count.zero? ? "#{label}: already applied" : "WROTE #{count} #{label}")
  end

  # --- Spell code --------------------------------------------------------------------------------

  def rewrite_code(code, archetype_names: [])
    return code if code.blank?

    text = code.dup
    CLASSES.each do |old, new|
      text = text.gsub(/(?<![A-Za-z0-9_:])#{old}\.(?=[A-Za-z_])/, "#{new}.")
      text = text.gsub(/\)::#{old}(?![A-Za-z0-9_])/, ")::#{new}")
    end
    CLASS_METHODS.each { |old, new| text = text.gsub(old, new) }
    text = text.gsub(/(?<![A-Za-z0-9_.])function\((?=[\s"A-Z\[)c])/, "sigil(")

    variable_types(text).each do |var, type|
      name = Regexp.escape(var)
      INSTANCE_METHODS.fetch(type.to_s, {}).each do |old, new|
        text = text.gsub(/(?<![A-Za-z0-9_])#{name}\.#{Regexp.escape(old)}\(/, "#{var}.#{new}(")
      end
      next unless archetype_names.include?(type.to_s)

      text = text.gsub(/(?<![A-Za-z0-9_])#{name}\.fire!\(/, "#{var}.shift!(")
      text = text.gsub(/(?<![A-Za-z0-9_])#{name}\.state\(/, "#{var}.form(")
      text = text.gsub(/(?<![A-Za-z0-9_])#{name}\.(\w+)_state\(/) {
        "#{var}.#{Regexp.last_match(1)}_form("
      }
    end

    text = text.gsub(/(Universal\.broadcast_websocket\(\s*)"Jarvis"/, '\1"Incantation"')
    text = text.gsub("\"board-rings\"", "\"hearth-rings\"")
    # The option naming which hearth a yell or timer goes to.
    text = text.gsub(/(?<![A-Za-z0-9_])Keyword\.board\(/, "Keyword.hearth(")
    # A timer callback written into the code: its kind, and the scope it invokes.
    text = text.gsub(
      /(Keyval\.new\("type", )"(?:jil|arcana)"(\)::Keyval\s+\w+ = Keyval\.new\()"trigger"/,
      '\1"arcana"\2"invoke"',
    )
    HEARTH_CODE.each { |old, new| text = text.gsub(old, new) }
    text = rename_hearth_variables(text)
    rewrite_links(text)
  end

  # A variable the spell declares under a hearth's old name, renamed everywhere the code reads it.
  def rename_hearth_variables(text)
    declared = variable_types(text).keys & HEARTH_VARIABLES.keys
    declared.reduce(text) { |code, old|
      code.gsub(/(?<![A-Za-z0-9_"-])#{old}(?![A-Za-z0-9_"-])/, HEARTH_VARIABLES.fetch(old))
    }
  end

  # var name => the type its line declares (`x = Foo.bar(...)::Type`), read through the parser so a
  # line spread over several does not confuse it.
  def variable_types(code)
    walk = ->(lines, out) {
      Array(lines).each { |line|
        next walk.call(line, out) if line.is_a?(Array)
        next unless line.is_a?(::Arcana::Parser)
        next if line.inline_comment?

        out[line.varname.to_s] = line.into.to_s
        line.args.each { |arg| walk.call(arg, out) if arg.is_a?(Array) }
      }
      out
    }
    walk.call(::Arcana::Parser.from_code(code), {})
  rescue StandardError
    {}
  end

  # A spell attuned to an enchantment reads the shift's data under its new keys.
  def enchantment_attuned?(attunement)
    attunement.to_s.match?(/\A\s*(?:enchantment|state-machine)(?::|\s|\z)/)
  end

  def rewrite_enchantment_reads(code)
    ENCHANTMENT_KEYS.reduce(code) { |text, (old, new)|
      text.gsub(".get(\"#{old}\")", ".get(\"#{new}\")")
    }
  end

  # In spell code every match is a link. In written text (`anchored:`) a path only counts as a
  # link after the site's host, a markdown `](`, an `href="`, or at the start of a word, and never
  # inside a code span, so a message quoting `app/views/byte/show.html.erb` keeps it.
  def rewrite_links(text, anchored: false)
    return rewrite_link_paths(text, anchored: false) unless anchored

    text.split(/(```.*?```|`[^`\n]*`)/m).each_with_index.map { |part, index|
      index.odd? ? part : rewrite_link_paths(part, anchored: true)
    }.join
  end

  def rewrite_link_paths(text, anchored:)
    out = text.gsub("[jil:", "[arcana:")
    PATHS.each do |old, new|
      ending = old.end_with?("/") ? "" : "(?![A-Za-z0-9_])"
      start = (
        if !old.start_with?("/")
          "(?<![A-Za-z0-9_.-])"
        elsif anchored
          "(?<=ardesian\\.com|rdjn\\.me|\\]\\(|href=\"|href='|\\A|[\\s(\"'])"
        else
          ""
        end
      )
      out = out.gsub(/#{start}#{Regexp.escape(old)}#{ending}/, new)
    end
    out
  end

  def validation_errors(code, user)
    result = ::Arcana::Validator.validate(code, user_sigil_names: user_sigil_names(user))
    result.errors.to_set { |error| "[#{error.varname}] #{error.message}" }
  rescue StandardError => e
    Set["#{e.class}: #{e.message}"]
  end

  def user_sigil_names(user)
    @sigil_names ||= {}
    @sigil_names[user.id] ||= user.spells.active.sigils.map { |spell|
      spell.name.to_s.gsub(/\W+/, "")
    }
  end

  def spell_code!
    changes = {}
    broken = []
    ::Spell.includes(:user).find_each do |spell|
      archetypes = ::Archetype.where(user_id: spell.user_id).pluck(:name)
      rewritten = rewrite_code(spell.code, archetype_names: archetypes)
      rewritten = rewrite_enchantment_reads(rewritten) if enchantment_attuned?(spell.attunement)
      next if rewritten == spell.code

      introduced = validation_errors(rewritten, spell.user)
      introduced -= validation_errors(spell.code, spell.user)
      # The validator only checks argument shapes on classes it knows, and it doesn't know the old
      # names, so a shape the code always had shows up as new. Renaming can't change a shape.
      introduced = introduced.reject { |error| error.include?("expects a content block") }
      if introduced.any?
        broken << "Spell #{spell.id} (#{spell.name}): #{introduced.first(3).join("; ")}"
      end
      changes[spell.id] = rewritten
    end
    raise Problem, "These spells would stop validating:\n#{broken.join("\n")}" if broken.any?

    changes.each { |id, code|
      ::Spell.where(id: id).update_all(code: code, updated_at: Time.current)
    }
    report("spells' code", changes.size)
  end

  # A sigil named for a hearth takes the hearth's name, and one that reads its hearth as `board`
  # labels that argument "Hearth", which is the key a caller sends it under. Its description, which
  # is what the model picks it by, says hearth too. Runs before the code is rewritten, so the
  # calls to it check against the name they will have.
  def hearth_sigils!
    count = 0
    sigil = /\A\s*(?:sigil|function)\(/
    HEARTH_SIGILS.each do |old, new|
      ::Spell.where(name: old).find_each do |spell|
        next unless spell.attunement.to_s.match?(sigil)
        if ::Spell.exists?(user_id: spell.user_id, name: new)
          raise Problem, "User #{spell.user_id} already has a spell called #{new}"
        end

        spell.update_columns(name: new)
        count += 1
      end
    end
    ::Spell.where("code LIKE ?", '%Keyword.NamedArg("board")%').find_each do |spell|
      attunement = spell.attunement.to_s.sub(/(?<=[\s(])"Board"(?=\s+TAB\b)/, '"Hearth"')
      if attunement == spell.attunement.to_s
        raise Problem, "Spell #{spell.id} (#{spell.name}) reads `board` with no \"Board\" arg"
      end

      spell.update_columns(attunement: attunement)
      count += 1
    end
    yells = ::Spell.where("code ~ ?", '(yell|resolve)\("(buddy|familiar)-yell"')
    yells.where("description ~* ?", "board|buddy").find_each do |spell|
      next unless spell.attunement.to_s.match?(sigil)

      text = spell.description.gsub(/\bboard(s?)\b/, 'hearth\1').gsub(/\bBoard(s?)\b/, 'Hearth\1')
      spell.update_columns(description: text.gsub(/\bBuddy\b/, "Familiar"))
      count += 1
    end
    report("sigils named for a hearth", count)
  end

  # Names an archetype's own forms, signs, shifts or traits can no longer take, said so the
  # archetype can be renamed by hand.
  def reserved_names!
    reserved = %w[shift sign form enchantment archetype]
    ::Archetype.find_each do |archetype|
      names = %w[forms signs shifts traits].flat_map { |kind|
        Array(archetype.definition[kind]).map { |item| item.is_a?(Hash) ? item["name"] : item }
      }
      clash = names.compact.map(&:to_s) & reserved
      next if clash.empty?

      say("NOTE Archetype #{archetype.id} (#{archetype.name}) uses a reserved name: " \
          "#{clash.join(", ")}")
    end
  end

  # Omens a hearth holds under a key that named it a board. One still open under the new key
  # keeps its place, and the old one is left to say so.
  def omen_keys!
    count = 0
    OMEN_KEYS.each do |old, new|
      count += ::Omen.where(key: old).where.not(status: :open).update_all(key: new)
      ::Omen.where(key: old, status: :open).find_each do |omen|
        if ::Omen.exists?(user_id: omen.user_id, key: new, status: :open)
          say("NOTE user #{omen.user_id} has open omens under both #{old} and #{new}; kept #{old}")
          next
        end

        omen.update_columns(key: new)
        count += 1
      end
    end
    report("omen keys", count)
  end

  # --- Stored text -------------------------------------------------------------------------------

  def stored_text!
    count = 0
    pattern = '\[jil:|/jil/|/webhooks/jil|/byte/|/buddy/|byte\.ardesian\.com'
    TEXT.each do |model, columns|
      klass = model.constantize
      columns.each do |column|
        scope = klass.where("#{klass.connection.quote_column_name(column)} ~* ?", pattern)
        scope.find_each do |row|
          old = row.public_send(column)
          new = rewrite_links(old.to_s, anchored: true)
          next if new == old

          row.update_columns(column => new)
          count += 1
        end
      end
    end
    report("embeds and links in stored text", count)
  end

  # --- Talent names saved in rituals, reminders and commands --------------------------------------

  # A saved talent call ({talent_name:, payload:}) under its new name, with its arguments renamed.
  def rename_talents(value)
    value = RenameTalentAndDispelColumns.rename_keys(
      value,
      RenameTalentAndDispelColumns::KEYS,
      { "tool" => "talent" },
    )
    case value
    when Hash
      out = value.to_h { |key, item|
        named = %w[talent_name talent].include?(key.to_s)
        [key, named ? TALENTS.fetch(item.to_s, item) : rename_talents(item)]
      }
      talent = (out["talent_name"] || out[:talent_name] || out["talent"] || out[:talent]).to_s
      args = TALENT_ARGS[talent]
      payload_key = [:payload, "payload"].find { |key| out[key].is_a?(Hash) }
      return out unless args && payload_key

      out[payload_key] = out[payload_key].to_h { |key, item|
        name = args.fetch(key.to_s, key.to_s)
        [key.is_a?(Symbol) ? name.to_sym : name, item]
      }
      out
    when Array then value.map { |item| rename_talents(item) }
    else value
    end
  end

  def talent_names!
    count = 0
    { ::Ritual => :steps, ::FamiliarReminder => :action }.each do |klass, column|
      klass.find_each do |row|
        old = row.public_send(column)
        new = rename_talents(old)
        next if new == old

        row.update_columns(column => new)
        count += 1
      end
    end
    calls = '"(talent|talent_name|tool|tool_name)"'
    actions = ::ConversationAction.where("talent_input::text ~ ?", calls)
    count += update_json!(actions, :talent_input) { |input| rename_talents(input) }
    actions = ::ConversationAction.where("buttons::text ~ ?", calls)
    count += update_json!(actions, :buttons) { |buttons| rename_talents(buttons) }
    lookouts = ::Lookout.where("metadata::text ~ ?", "run_call|run_steps")
    count += update_json!(lookouts, :metadata) { |metadata| rename_talents(metadata) }
    activities = ::FamiliarActivity.where("reverts::text LIKE ?", "%model%")
    count += update_json!(activities, :reverts) { |reverts|
      map_key(reverts, "model", RenameToArcanaAndFamiliar::CLASS_NAMES)
    }
    # A crystal reads back with symbol keys, and the talent maps are keyed by the JSON's strings.
    ::Crystal.where(key: CRYSTALS.values + CRYSTALS.keys).find_each do |crystal|
      old = crystal.data.as_json
      new = map_key(rename_talents(old), "kind", { "jil" => "arcana" })
      next if new == old

      crystal.update_columns(data: new)
      count += 1
    end
    lookouts = ::Lookout.where("metadata::text LIKE ?", "%run_routine_id%")
    count += update_json!(lookouts, :metadata) { |metadata|
      rename_keys(metadata, { "run_routine_id" => "run_ritual_id" })
    }
    conversations = ::Conversation.where("metadata::text ~ ?", "board|buddy_recap")
    count += update_json!(conversations, :metadata) { |metadata|
      rename_keys(metadata, {
        "board"          => "hearth",
        "board_members"  => "hearth_members",
        "board_order"    => "hearth_order",
        "board_list"     => "hearth_list",
        "board_alarm"    => "hearth_alarm",
        "buddy_recap"    => "familiar_recap",
        "buddy_recap_at" => "familiar_recap_at",
      })
    }
    report("talent names in rituals, reminders and commands", count)
  end

  # A receipt in a thread and an activity row keep the arguments a talent was called with, and a
  # ritual saved from recent turns reads them back as its steps.
  def receipt_talents
    renamed = TALENT_ARGS.keys + %w[cast_sigil cast_spell]
    renamed + MESSAGE_TALENTS.select { |_old, new| renamed.include?(new) }.keys
  end

  def receipt_args(talent, args)
    return args unless args.is_a?(Hash)

    talent = MESSAGE_TALENTS.fetch(talent.to_s, talent.to_s)
    names = TALENT_ARGS.fetch(talent, {})
    if %w[cast_sigil cast_spell].include?(talent)
      names = names.merge(SIGIL_ARGS.fetch((args["name"] || args["task_name"]).to_s.downcase, {}))
    end
    args.transform_keys { |key| names.fetch(key.to_s, key) }
  end

  def receipts!
    count = 0
    messages = ::Message.where("metadata->>'talent_name' IN (?)", receipt_talents)
    messages = messages.where("metadata ? 'args' OR metadata ? 'payload'")
    count += update_json!(messages, :metadata) { |metadata|
      %w[args payload].each_with_object(metadata.dup) { |key, out|
        out[key] = receipt_args(metadata["talent_name"], out[key]) if out[key].is_a?(Hash)
      }
    }
    ::FamiliarActivity.where(talent_name: receipt_talents).find_each do |activity|
      payload = receipt_args(activity.talent_name, activity.payload)
      next if payload == activity.payload

      activity.update_columns(payload: payload)
      count += 1
    end
    report("talent arguments in receipts", count)
  end

  # A sigil call saved before `cast_sigil`, in buttons still waiting to be pressed and in receipts.
  SIGIL_CALL_KEYS = {
    "task_id"   => "spell_id",
    "task_name" => "spell_name",
    "fn_args"   => "sigil_args",
  }.freeze

  def sigil_call_keys!
    count = 0
    pattern = "\"(#{SIGIL_CALL_KEYS.keys.join("|")})\""
    [
      [::Message, :metadata],
      [::ConversationAction, :buttons],
      [::ConversationAction, :talent_input],
      [::FamiliarActivity, :payload],
      [::Ritual, :steps],
    ].each do |klass, column|
      scope = klass.where("#{column}::text ~ ?", pattern)
      count += update_json!(scope, column) { |json| rename_keys(json, SIGIL_CALL_KEYS) }
    end
    report("sigil call keys", count)
  end

  # A glossary note that tells the familiar which sigil to cast, written when sigils were functions.
  def glossary_terms!
    count = 0
    ::HouseholdGlossaryTerm.where("notes ~ ? OR meaning ~ ?", "\" function", "\" function").find_each do |term|
      renamed = %i[notes meaning].index_with { |column|
        term[column].to_s.gsub(/(“|")([^"”]+)("|”) function\b/, '\1\2\3 sigil')
      }
      changed = renamed.reject { |column, text| text == term[column].to_s }
      next if changed.empty?

      term.update_columns(changed)
      count += 1
    end
    report("glossary notes naming a sigil", count)
  end

  # --- Dispels -------------------------------------------------------------------------------------

  # A dispel or recast is named for what it put back, under the verb the activity page shows.
  def dispel_labels!
    count = 0
    { "undo " => "dispel ", "redo " => "recast " }.each do |old, new|
      ::Interaction.where(kind: :dispel).where("label LIKE ?", "#{old}%").find_each do |row|
        row.update_columns(label: new + row.label.delete_prefix(old))
        count += 1
      end
    end
    report("dispel labels", count)
  end

  # --- Keys ----------------------------------------------------------------------------------------

  def stored_keys!
    count = 0
    DATA_STORAGE.each do |old, new|
      row = ::DataStorage.find_by(name: old)
      next if row.nil?

      ::DataStorage.exists?(name: new) ? row.destroy : row.update_columns(name: new)
      count += 1
    end
    CRYSTALS.each do |old, new|
      ::Crystal.where(key: old).find_each do |crystal|
        current = ::Crystal.find_by(user_id: crystal.user_id, key: new)
        if current.nil?
          crystal.update_columns(key: new)
        else
          current.update_columns(data: crystal.data) if current.data.blank?
          crystal.destroy
        end
        count += 1
      end
    end
    report("stored keys", count)
  end

  def push_channels!
    count = 0
    ::AppDevice.find_each do |device|
      prefs = device.preferences.to_h
      channels = prefs["push_channels"]
      next unless channels.is_a?(Array)

      renamed = channels.map { |channel| PUSH_CHANNELS.fetch(channel.to_s, channel) }
      next if renamed == channels

      device.update_columns(preferences: prefs.merge("push_channels" => renamed))
      count += 1
    end
    report("phones' push channels", count)
  end

  # Hot links under an old kind, wherever a person keeps them.
  def rename_hot_link_kinds(value)
    case value
    when Hash
      value.to_h { |key, item|
        next [key, rename_hot_link_kinds(item)] unless HOT_LINK_KIND_KEYS.include?(key.to_s)

        [key, HOT_LINK_KINDS.fetch(item.to_s, item)]
      }
    when Array then value.map { |item| rename_hot_link_kinds(item) }
    else value
    end
  end

  def hot_links!
    count = 0
    old = "\"(#{HOT_LINK_KINDS.keys.join("|")})\""
    users = ::User.where("hot_links::text ~ :old OR hot_link_pages::text ~ :old", old: old)
    users.find_each do |user|
      links = rename_hot_link_kinds(user.hot_links)
      pages = rename_hot_link_kinds(user.hot_link_pages)
      next if links == user.hot_links && pages == user.hot_link_pages

      user.update_columns(hot_links: links, hot_link_pages: pages)
      count += 1
    end
    report("hot links", count)
  end

  # --- Values the code compares against, stored in JSON and text ---------------------------------

  # A copy of `value` with every Hash entry under `key` passed through `map`, at any depth.
  def map_key(value, key, map)
    case value
    when Hash
      value.to_h { |name, item|
        [name, name.to_s == key ? map.fetch(item.to_s, item) : map_key(item, key, map)]
      }
    when Array then value.map { |item| map_key(item, key, map) }
    else value
    end
  end

  def rewrite_strings(value, &block)
    case value
    when String then yield(value)
    when Hash then value.transform_values { |item| rewrite_strings(item, &block) }
    when Array then value.map { |item| rewrite_strings(item, &block) }
    else value
    end
  end

  def rename_keys(value, map)
    case value
    when Hash then value.to_h { |key, item| [map.fetch(key.to_s, key), rename_keys(item, map)] }
    when Array then value.map { |item| rename_keys(item, map) }
    else value
    end
  end

  def update_json!(scope, column)
    count = 0
    scope.find_each do |row|
      old = row.public_send(column)
      new = yield(old)
      next if new == old

      row.update_columns(column => new)
      count += 1
    end
    count
  end

  def stored_values!
    count = 0
    count += update_json!(::UserDashboard, :blocks) { |blocks|
      rename_keys(map_key(blocks, "type", { "jarvis" => "speak" }), DASHBOARD_KEYS)
    }
    timers = ::Timer.where("callbacks::text ILIKE ?", "%jil%")
    count += update_json!(timers, :callbacks) { |callbacks|
      map_key(callbacks, "type", { "jil" => "arcana" })
    }
    ::TimerPage.where(slug: "__buddy").find_each do |page|
      next if ::TimerPage.exists?(user_id: page.user_id, slug: "__familiar")

      page.update_columns(slug: "__familiar")
      count += 1
    end
    pages = ::TimerPage.where("meta::text ILIKE ?", "%buddy%")
    count += update_json!(pages, :meta) { |meta| rename_keys(meta, { "buddy" => "familiar" }) }
    CONDITIONS.each do |model, column|
      klass = model.to_s.constantize
      next unless klass.column_names.include?(column.to_s)

      scope = klass.where("#{column}::text ILIKE ?", "%jil%")
      count += update_json!(scope, column) { |json| map_key(json, "kind", { "jil" => "arcana" }) }
    end
    pattern = "jil_draft|buddy|jarvis|memory_id|seed_tools|opened_tools|talent_name"
    messages = ::Message.where("metadata::text ~ ?", pattern)
    count += update_json!(messages, :metadata) { |metadata| message_metadata(metadata) }
    prefs = ::User.where("familiar_prefs::text ~ ?", "jil:|/jil/|/byte/|byte\\.ardesian")
    count += update_json!(prefs, :familiar_prefs) { |json|
      rewrite_strings(json) { |text| rewrite_links(text, anchored: true) }
    }
    HEARTH_KEYS.each do |model, column|
      scope = model.to_s.constantize.where("#{column}::text ~ ?", "board_id|board_groups|board_alarm")
      count += update_json!(scope, column) { |json|
        renamed = rename_keys(json, {
          "board_id"     => "hearth_id",
          "board_groups" => "hearth_groups",
          "board_alarm"  => "hearth_alarm",
        })
        rewrite_strings(renamed) { |text| text == "board_alarm" ? "hearth_alarm" : text }
      }
    end
    count += ::ErrorReport.where(tag: "task").update_all(tag: "spell")
    count += ::ErrorReport.where(tag: "buddy").update_all(tag: "familiar")
    installs = ::User.where("app_installs::text LIKE ?", "%buddy%")
    count += update_json!(installs, :app_installs) { |json|
      map_key(json, "app", { "buddy" => "familiar" })
    }
    [[::Summons, :params], [::Vow, :data]].each do |klass, column|
      scope = klass.where("#{column}::text LIKE ?", "%gid://%")
      count += update_json!(scope, column) { |json| rename_global_ids(json) }
    end
    charts = ::CustomChart.where("config ? 'colors_task'")
    count += update_json!(charts, :config) { |config|
      rename_keys(config, { "colors_task" => "colors_sigil" })
    }
    lookouts = ::Lookout.where("metadata ? 'run_task_name'")
    count += update_json!(lookouts, :metadata) { |metadata|
      rename_keys(metadata, { "run_task_name" => "run_spell_name" })
    }
    ::ListItem.where("name LIKE ?", "Install Buddy on %").find_each do |item|
      item.update_columns(name: item.name.sub("Install Buddy on", "Install Familiar on"))
      count += 1
    end
    report("stored kinds, keys and ids", count)
  end

  def message_metadata(metadata)
    renamed = map_key(metadata, "kind", MESSAGE_KINDS)
    renamed = renamed.to_h { |key, value|
      talent = key.to_s == "talent_name" && MESSAGE_TALENTS[value.to_s]
      next [key, talent] if talent
      next [key, value] unless %w[kind talent_name].include?(key.to_s)
      next [key, value] unless value.to_s.start_with?("buddy")

      [key, value.to_s.sub(/\Abuddy/, "familiar")]
    }
    rename_keys(renamed, {
      "jil_draft_id" => "spell_draft_id",
      "memory_id"    => "lore_id",
      "buddy_action" => "familiar_action",
      "buddy_mood"   => "familiar_mood",
      "seed_tools"   => "seed_talents",
      "opened_tools" => "opened_talents",
    })
  end

  # A reminder list posted in a thread names each lookout on its buttons.
  def lookout_buttons(buttons)
    return buttons unless buttons.is_a?(Array)

    buttons.map { |button|
      next button unless button.is_a?(Hash) && button["record_type"].to_s == "watch"

      button.merge("record_type" => "lookout")
    }
  end

  def message_kinds!
    count = 0
    scope = ::Message.where(
      "metadata->>'kind' = 'alert' OR metadata->>'source' IN (:sources) " \
      "OR metadata ?| array[:keys] OR metadata::text LIKE :button",
      sources: MESSAGE_SOURCES.keys,
      keys:    MESSAGE_KEYS.keys,
      button:  "%\"record_type\": \"watch\"%",
    )
    count += update_json!(scope, :metadata) { |metadata|
      next metadata unless metadata.is_a?(Hash)

      renamed = metadata.transform_keys { |key| MESSAGE_KEYS.fetch(key.to_s, key) }
      renamed["kind"] = "omen" if renamed["kind"].to_s == "alert"
      source = renamed["source"].to_s
      renamed["source"] = MESSAGE_SOURCES[source] if MESSAGE_SOURCES.key?(source)
      renamed["buttons"] = lookout_buttons(renamed["buttons"]) if renamed.key?("buttons")
      renamed
    }
    actions = ::ConversationAction.where("buttons::text LIKE ?", "%\"record_type\": \"watch\"%")
    count += update_json!(actions, :buttons) { |buttons| lookout_buttons(buttons) }
    report("messages' kinds and sources", count)
  end

  # --- Kinds and keys that named a trigger, task or routine --------------------------------------

  # A quest hook that invokes, and a trainer's finishing invocation, as the page reads them.
  def upgrade_hooks(value)
    case value
    when Array then value.map { |item| upgrade_hooks(item) }
    when Hash
      out = value.transform_values { |item| upgrade_hooks(item) }
      named = out["kind"] == "trigger" || (out.key?("event") && out.key?("name"))
      return out unless named && out.key?("trigger")

      out = out.merge("kind" => "invocation") if out["kind"] == "trigger"
      out.except("trigger").merge("invoke" => out["trigger"])
    else value
    end
  end

  # The migration's own `quote` would log every call as a step.
  def quote(value)
    connection.quote(value)
  end

  def rename_json_keys!(table, column, names, where: "TRUE")
    names.sum { |old, new|
      connection.update(
        "UPDATE #{table} SET #{column} = (#{column} - #{quote(old)}) || " \
        "jsonb_build_object(#{quote(new)}, #{column}->#{quote(old)}) " \
        "WHERE #{column} ? #{quote(old)} AND #{where}",
      )
    }
  end

  def invocation_keys!
    count = 0
    HOT_LINK_KINDS.each do |old, new|
      count += ::AppDeviceSubmission.where(kind: old).update_all(kind: new)
    end
    timers = ::Timer.where("callbacks::text LIKE ?", "%\"trigger\"%")
    count += update_json!(timers, :callbacks) { |callbacks|
      rename_keys(callbacks, { "trigger" => "invoke" })
    }
    buttons = ::ConversationAction.where("buttons::text LIKE ?", "%\"trigger\"%")
    count += update_json!(buttons, :buttons) { |list|
      Array(list).map { |button|
        button.is_a?(Hash) ? rename_keys(button, { "trigger" => "invoke" }) : button
      }
    }
    count += rename_json_keys!(:background_processes, :metadata, { "trigger" => "invoke" })
    boards = ::QuestBoard.where("data::text LIKE ?", "%\"trigger\"%")
    count += update_json!(boards, :data) { |data| upgrade_hooks(data) }
    count += rename_json_keys!(:agenda_preferences, :hide_completed, { "trigger" => "invocation" })
    %i[before after].each do |column|
      EFFECT_KEYS.each do |type, names|
        where = "target_type = #{quote(type)}"
        count += rename_json_keys!(:interaction_effects, column, names, where: where)
      end
      count += connection.update(
        "UPDATE interaction_effects " \
        "SET #{column} = jsonb_set(#{column}, '{kind}', '\"invocation\"') " \
        "WHERE target_type IN ('AgendaItem', 'AgendaSchedule') AND #{column}->>'kind' = 'trigger'",
      )
      users = ::InteractionEffect.where(target_type: "User")
      users = users.where("#{column}::text ~ ?", "\"(#{HOT_LINK_KINDS.keys.join("|")})\"")
      count += update_json!(users, column) { |snapshot| rename_hot_link_kinds(snapshot) }
    end
    report("invocation kinds and keys", count)
  end

  # --- Error reports -------------------------------------------------------------------------------

  # A spell's failure names its error class and the cast log it came from. The class is part of
  # the fingerprint, so the fingerprint is worked out again and whatever was decided about the
  # failure follows it.
  def cast_error_reports!
    count = 0
    ::ErrorReport.where(error_class: CAST_ERROR_CLASSES).find_each do |row|
      fingerprint = ::ErrorReport.fingerprint_for(row.section, "Arcana::CastError", row.message)
      statuses = ::ErrorStatus.where(fingerprint: row.fingerprint)
      if ::ErrorStatus.exists?(fingerprint: fingerprint)
        statuses.delete_all
      else
        statuses.update_all(fingerprint: fingerprint)
      end
      row.update_columns(error_class: "Arcana::CastError", fingerprint: fingerprint)
      count += 1
    end
    reports = ::ErrorReport.where("extra ? 'execution_id'")
    count += update_json!(reports, :extra) { |extra|
      rename_keys(extra, { "execution_id" => "cast_log_id" })
    }
    report("error reports naming the cast log", count)
  end

  # --- Redis ---------------------------------------------------------------------------------------

  # Everything named Buddy*Worker that isn't in WORKERS is Familiar*Worker.
  def worker_for(name)
    return WORKERS[name] if WORKERS.key?(name)

    name.sub(/\ABuddy(?=\w+Worker\z)/, "Familiar") if name.match?(/\ABuddy\w+Worker\z/)
  end

  def rename_global_ids(value)
    case value
    when String
      value.sub(%r{\Agid://([^/]+)/([A-Za-z:]+)/}) {
        app, name = Regexp.last_match(1), Regexp.last_match(2)
        "gid://#{app}/#{RenameToArcanaAndFamiliar::CLASS_NAMES.fetch(name, name)}/"
      }
    when Array then value.map { |item| rename_global_ids(item) }
    when Hash then value.transform_values { |item| rename_global_ids(item) }
    else value
    end
  end

  def rename_job(payload)
    out = payload.dup
    out["class"] = worker_for(out["class"].to_s) || out["class"]
    if out["wrapped"]
      out["wrapped"] = worker_for(out["wrapped"].to_s) || out["wrapped"]
      out["args"] = out["args"].map { |arg|
        next arg unless arg.is_a?(Hash) && arg["job_class"]

        arg.merge("job_class" => worker_for(arg["job_class"].to_s) || arg["job_class"])
      }
    end
    out["args"] = rename_global_ids(out["args"])
    out
  end

  # Only production's Redis belongs to this database alone. Anywhere else one Redis serves every
  # checkout on the machine, and another checkout's jobs and cron entries aren't this one's to move.
  def own_redis?
    Rails.env.production?
  end

  # Jobs already queued for a time to come under a worker's old name: armed vows wait here. Each is
  # pushed again under the new name with the same jid, time and arguments.
  def sidekiq_jobs!
    return unless own_redis?

    require "sidekiq/api"
    count = 0
    [::Sidekiq::ScheduledSet.new, ::Sidekiq::RetrySet.new].each do |set|
      set.each do |job|
        renamed = rename_job(job.item.deep_dup)
        next if renamed == job.item

        ::Sidekiq::Client.push(renamed.merge("at" => job.at.to_f))
        job.delete
        count += 1
      end
    end
    stale = ::Sidekiq::Cron::Job.all.select { |job| job.klass.to_s.safe_constantize.nil? }
    stale.each(&:destroy)
    report("queued jobs under old worker names", count)
    report("cron entries for workers that no longer exist", stale.size)
  end

  def cache_keys!
    return unless own_redis? && Rails.cache.is_a?(ActiveSupport::Cache::RedisCacheStore)

    client = Rails.cache.redis
    return rename_cache_keys(client) unless client.respond_to?(:with)

    client.with { |redis| rename_cache_keys(redis) }
  end

  # Cache entries named for the old words, moved to the names the code reads.
  def rename_cache_keys(redis)
    count = 0
    redis.scan_each(match: "*") { |key|
      next if key.match?(KEEP_KEYS)
      next unless key.match?(/jil|buddy|byte(?!size)|jarvis/i)

      new = key.gsub("jil", "arcana").gsub("Jil", "Arcana")
      new = new.gsub("buddy", "familiar").gsub("Buddy", "Familiar")
      new = new.gsub(/byte(?=[_:])/, "familiar").gsub("jarvis", "speak")
      next if new == key

      count += 1 if redis.renamenx(key, new)
    }
    report("cache keys", count)
  end
end

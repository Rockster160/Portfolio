# Every address from before the Arcana and Familiar names, sent on to where it lives now. This table
# is the only record of the old names, so it stays: shortcuts, wall boards, printed links and other
# machines still hold them.
#
# 308 rather than 301 so a POST arrives as a POST with its body. Drawn first, so an old address
# never reaches a route of today's that happens to share its shape.

# Old prefix => new prefix. The longest is tried first, so "/jil/tasks" wins over "/jil".
renamed_paths = {
  "/jil/tasks"                  => "/arcana/spells",
  "/jil/task_folders"           => "/arcana/tomes",
  "/jil/cache"                  => "/arcana/crystals",
  "/jil/secrets"                => "/arcana/ciphers",
  "/jil/gpt"                    => "/arcana/oracles",
  "/jil/executions"             => "/arcana/logs",
  "/jil/classes"                => "/arcana/archetypes",
  "/jil/objects"                => "/arcana/instances",
  "/jil/p"                      => "/arcana/scrolls",
  "/jil/f"                      => "/arcana/forms",
  "/jil/t"                      => "/arcana/s",
  "/jil/trigger"                => "/arcana/invoke",
  "/webhooks/jil"               => "/arcana/cast",
  "/jil"                        => "/arcana",
  "/schedules"                  => "/arcana/vows",
  "/prompts"                    => "/summons",
  "/jarvis/list_builders"       => "/stock",
  "/jarvis/meal_builders"       => "/meals",
  "/jarvis/command"             => "/speak",
  "/jarvis"                     => "/speak",
  "/buddy/routines/jil_actions" => "/familiar/rituals/arcana_actions",
  "/buddy/routines/tools"       => "/familiar/rituals/talents",
  "/buddy/routines"             => "/familiar/rituals",
  "/buddy/alerts"               => "/familiar/omens",
  "/buddy"                      => "/familiar",
  "/byte/board/task_buttons"    => "/familiar/hearth/spell_buttons",
  "/byte/board/tasks"           => "/familiar/hearth/spells",
  "/byte/board"                 => "/familiar/hearth",
  "/byte/buddy/pat"             => "/familiar/pat",
  "/byte/jil_drafts"            => "/familiar/spell_drafts",
  "/byte"                       => "/familiar",
  "/webhooks/byte/jil_drafts"   => "/webhooks/familiar/spell_drafts",
  "/webhooks/byte"              => "/webhooks/familiar",
  "/api/v1/buddy_usages"        => "/api/v1/familiar_usages",
  "/activity/redo"              => "/activity/recast",
  "/board"                      => "/hearth",
  "/system/memories"            => "/system/lore",
  "/playground/jil"             => "/playground/arcana",
  "/playground/byte"            => "/playground/familiar",
  "/playground/jarvis"          => "/playground/speak",
}

# Old addresses whose renamed part sits after an id, so a prefix can't carry them.
renamed_actions = {
  "/jil/tasks/:id/run"                => "/arcana/spells/%{id}/cast",
  "/jil/tasks/:id/executions(/*rest)" => "/arcana/spells/%{id}/logs",
  "/jil/objects/:id/fire"             => "/arcana/instances/%{id}/shift",
  "/jil/objects/:id/value"            => "/arcana/instances/%{id}/trait",
  "/jil/classes/:id/machines/state"   => "/arcana/archetypes/%{id}/enchantments/form",
  "/jil/classes/:id/machines/:name"   => "/arcana/archetypes/%{id}/enchantments/%{name}",
  "/activity/:id/undo"                => "/activity/%{id}/dispel",
  "/buddy/activity/:id/undo"          => "/familiar/activity/%{id}/dispel",
  "/buddy/reminders/watch/:id"        => "/familiar/reminders/lookout/%{id}",
  "/byte/jil_drafts/:id/undo"         => "/familiar/spell_drafts/%{id}/dispel",
}

# `/t/KEY` was a spell's trigger page; a timer share's token, 16 characters and up, still lives
# at `/t/TOKEN` and is not part of this.
renamed_prefixes_except = {
  "/t" => /[\w-]{16,}/,
}

follow = ->(new) {
  redirect(status: 308) { |params, request|
    path = [new, params[:rest]].compact.join("/")
    request.query_string.present? ? "#{path}?#{request.query_string}" : path
  }
}

constraints(subdomain: "byte") do
  match "(*path)", via: :all, format: false, to: redirect(subdomain: "familiar", status: 308)
end

renamed_actions.each do |old, new|
  match old, via: :all, format: false, to: redirect(status: 308) { |params, request|
    path = format(new, **params.slice(:id, :name).symbolize_keys)
    path = [path, params[:rest]].compact.join("/")
    request.query_string.present? ? "#{path}?#{request.query_string}" : path
  }
end

renamed_paths.sort_by { |old, _new| -old.length }.each do |old, new|
  match "#{old}(/*rest)", via: :all, format: false, to: follow[new]
end

renamed_prefixes_except.each do |old, kept|
  match "#{old}(/*rest)",
    via:         :all,
    format:      false,
    constraints: ->(request) { request.path.split("/")[2].to_s !~ /\A#{kept.source}\z/ },
    to:          follow["/s"]
end

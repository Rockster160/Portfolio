# The approved half of change_spell: puts a drafted change onto the spell.
# Only ever run from the card's Approve (Scribe.approve!), never by the
# model, and run as a talent so the change is a Familiar activity with a dispel.
Familiar::Talents.register(
  name:        :apply_spell_draft,
  summary:     "Apply a drafted spell change they approved.",
  description: "Apply a drafted spell change they approved on its card.",
  internal:    true,
  feature:     :arcana,
  args:        { draft_id: { type: :integer, required: true, description: "The draft" } },
  ritual_step: false,
  confirm:     ->(payload, _ctx) { { summary: "Apply the change", resolved: { draft_id: payload[:draft_id] } } },
  label:       ->(_payload, _ctx) { "Apply the change" },
  execute:     ->(payload, ctx) {
    draft = ctx.user.spell_drafts.find(payload[:draft_id])
    spell = draft.spell
    case draft.action.to_s
    when "create"
      spell = ctx.user.spells.create!(draft.after.slice(*SpellDraft::FIELDS).merge("enabled" => draft.after.fetch("enabled", true)))
      revert = { op: "created", model: "Spell", id: spell.id, summary: "archived #{spell.name}" }
    when "update"
      changes = draft.proposal.to_h.slice(*SpellDraft::FIELDS)
      before  = changes.keys.index_with { |key| draft.before.to_h[key] }
      spell.update!(changes)
      revert = { op: "updated", model: "Spell", id: spell.id, before: before, summary: "put #{spell.name} back" }
    when "delete"
      tome = spell.tome_id
      spell.archive!
      revert = {
        op:      "updated",
        model:   "Spell",
        id:      spell.id,
        before:  { "archived_at" => nil, "tome_id" => tome },
        summary: "brought #{spell.name} back",
      }
    end
    { spell_id: spell.id, name: spell.name, action: draft.action.to_s, revert: revert }
  },
  auto:        true,
  receipt:     ->(result, _ctx) {
    verb = { "create" => "Created", "update" => "Changed", "delete" => "Archived" }.fetch(result[:action], "Changed")
    "#{verb} #{result[:name]}"
  },
)

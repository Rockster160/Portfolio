# The approved half of change_jil_task: puts a drafted change onto the task.
# Only ever run from the card's Approve (JilDrafts.approve!), never by the
# model, and run as a tool so the change is a Buddy activity with an undo.
Buddy::Tools.register(
  name:        :apply_jil_draft,
  summary:     "Apply a drafted Jil change they approved.",
  description: "Apply a drafted Jil change they approved on its card.",
  internal:    true,
  feature:     :jil,
  args:        { draft_id: { type: :integer, required: true, description: "The draft" } },
  routinable:  false,
  confirm:     ->(payload, _ctx) { { summary: "Apply the change", resolved: { draft_id: payload[:draft_id] } } },
  label:       ->(_payload, _ctx) { "Apply the change" },
  execute:     ->(payload, ctx) {
    draft = ctx.user.jil_drafts.find(payload[:draft_id])
    task  = draft.task
    case draft.action.to_s
    when "create"
      task = ctx.user.tasks.create!(draft.after.slice(*JilDraft::FIELDS).merge("enabled" => draft.after.fetch("enabled", true)))
      revert = { op: "created", model: "Task", id: task.id, summary: "archived #{task.name}" }
    when "update"
      changes = draft.proposal.to_h.slice(*JilDraft::FIELDS)
      before  = changes.keys.index_with { |key| draft.before.to_h[key] }
      task.update!(changes)
      revert = { op: "updated", model: "Task", id: task.id, before: before, summary: "put #{task.name} back" }
    when "delete"
      folder = task.task_folder_id
      task.archive!
      revert = {
        op:      "updated",
        model:   "Task",
        id:      task.id,
        before:  { "archived_at" => nil, "task_folder_id" => folder },
        summary: "brought #{task.name} back",
      }
    end
    { task_id: task.id, name: task.name, action: draft.action.to_s, revert: revert }
  },
  auto:        true,
  receipt:     ->(result, _ctx) {
    verb = { "create" => "Created", "update" => "Changed", "delete" => "Archived" }.fetch(result[:action], "Changed")
    "#{verb} #{result[:name]}"
  },
)

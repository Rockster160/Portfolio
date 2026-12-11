Familiar::Talents.register(
  name:        :forget_ritual,
  summary:     "Delete a saved ritual.",
  description: <<~TXT,
    Delete one of their saved rituals. Use when they say to drop it, forget it,
    or that they don't use it anymore. `name` is fuzzy - match it against the
    `rituals` section of get_context.

    To CHANGE a ritual, don't delete it first: `edit_ritual` patches one
    step's arguments, and save_ritual over the same name replaces its steps.
  TXT
  args:        {
    name: { type: :string, required: true, description: "Ritual name to delete" },
  },
  ritual_step: false,
  confirm:     ->(payload, ctx) {
    ritual = Familiar::Rituals.find(ctx.user, payload[:name])
    raise "no ritual called #{payload[:name].inspect}" if ritual.nil?

    {
      summary:  "Delete **#{ritual.name}**?",
      resolved: { ritual_id: ritual.id, ritual_name: ritual.name, steps: ritual.summary },
    }
  },
  label:       ->(payload, _ctx) {
    { title: "Delete #{payload[:ritual_name]}", sub: Array(payload[:steps]).join("\n").presence }
  },
  execute:     ->(payload, ctx) {
    ritual = ctx.user.rituals.find_by(id: payload[:ritual_id])
    raise "that ritual is already gone" if ritual.nil?

    name = ritual.name
    ritual.destroy!
    { ritual_name: name }
  },
  receipt:     ->(result, _ctx) { "Deleted **#{result[:ritual_name]}** ✓" },
)

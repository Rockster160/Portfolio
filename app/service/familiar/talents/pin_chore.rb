Familiar::Talents.register(
  name:        :pin_chore,
  summary:     "Pin a chore to THIS hearth so it always shows here, due or not. Hearth chat only. " \
               "Filing a chore under a group is edit_chore with groups.",
  description: <<~TXT,
    Pin an existing chore to the hearth this chat belongs to. A pinned chore
    shows on the hearth every day, whatever groups the hearth watches and
    whether or not it's due - like the Dailies list keeps a chore on Today -
    and it is still an ordinary chore circle there (tap to complete, skip,
    wave off). Use when they want a chore "on this hearth", "always on the
    screen", "pinned here". To take one off, unpin_chore.
  TXT
  feature:     :chores,
  hearth:      true,
  ritual_step: false,
  args:        {
    chore: { type: :string, required: true, description: "Fuzzy name of the chore to pin" },
  },
  confirm:     ->(payload, ctx) {
    hearth = Familiar::HearthAdmin.hearth!(ctx)
    chore = ctx.resolve_chore(payload[:chore])
    ctx.no_chore!(payload[:chore], suffix: "to pin") if chore.nil?
    raise "#{chore.name} is already pinned to #{hearth.display_name}" if hearth.pinned_chore_ids.include?(chore.id)

    { summary: "Pin #{chore.name} to #{hearth.display_name}?", resolved: { chore_id: chore.id, hearth_name: hearth.display_name } }
  },
  label:       ->(payload, _ctx) {
    { title: Chore.find_by(id: payload[:chore_id])&.name.to_s, sub: "pinned to #{payload[:hearth_name]}" }
  },
  level:       2,
  execute:     ->(payload, ctx) {
    hearth = Familiar::HearthAdmin.hearth!(ctx)
    chore = Chore.find(payload[:chore_id])
    revert = Familiar::HearthAdmin.revert_for(hearth, "pinned_chore_ids", summary: "unpinned #{chore.name}")
    hearth.pin_chore!(chore)
    { chore_id: chore.id, revert: revert }
  },
  receipt:     ->(result, _ctx) {
    "Pinned #{Chore.find_by(id: result[:chore_id])&.name || "chore"} ✓"
  },
)

Familiar::Talents.register(
  name:        :remove_chore_completion,
  summary:     "Remove a chore completion made by mistake. Fixing its note or time is " \
               "edit_chore_completion.",
  description: <<~TXT,
    Remove a chore completion - the record that a chore was done. Use
    when the user says they marked something by mistake, or wants to
    reverse a completion.

    Removing is not the same as fixing. If the completion should STAY and
    something about it is wrong - a missing note, the wrong time - that's
    `edit_chore_completion`. Don't remove and re-complete to patch a detail.
  TXT
  feature:     :chores,
  args:        {
    chore: { type: :string, required: true,  description: "Fuzzy chore name" },
    when:  { type: :string, required: false, default: "last", description: "One of: today, yesterday, last" },
  },
  # Reaches for "the last one", so replaying it removes a completion that has
  # nothing to do with the run that saved it.
  ritual_step: false,
  confirm:     ->(payload, ctx) {
    completion = ctx.resolve_chore_completion(payload[:chore], hint: (payload[:when] || "last").to_sym)
    raise "no matching completion for #{payload[:chore].inspect}" if completion.nil?

    { summary: "Unmark the #{completion.chore.name} completion?", resolved: { completion_id: completion.id, chore_id: completion.chore_id } }
  },
  label:       ->(payload, ctx) {
    completion = ChoreCompletion.find_by(id: payload[:completion_id])
    return "Unmark #{payload[:chore]}" if completion.nil?

    # Destructive: show the full date + time it was marked so the person knows
    # exactly which completion is being removed.
    when_str = Familiar::Clock.date_at(completion.completed_at, zone: ctx.user.timezone)
    { title: "Unmark #{completion.chore.name}", sub: when_str }
  },
  execute:     ->(payload, ctx) {
    completion = ChoreCompletion.find(payload[:completion_id])
    # Shared removal path: destroy + rebuild streak + broadcast to the Chores app.
    ChoreCompletionUndoer.call(ctx.user, completion)
    { chore_id: payload[:chore_id] }
  },
  receipt:     ->(result, _ctx) {
    "Unmarked #{Chore.find_by(id: result[:chore_id])&.name} ✓"
  },
)

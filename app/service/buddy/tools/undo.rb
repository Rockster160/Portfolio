Buddy::Tools.register(
  name:        :undo,
  summary:     "Undo the last thing they did - something you did for them, a log, a tick, a " \
               "press - or the last one matching a few words.",
  description: <<~TXT,
    Takes back the most recent thing the person did, wherever they did it:
    something you did for them, a log from the app, a list item ticked on a
    board, a hot link pressed, a fan turned on. Everything that action set
    off goes back with it - a chore its log completed, a reminder it armed.
    Use when they say "undo that", "never mind", "scratch that", "revert
    that", "take that back".

    `matching` is for when they name which one: "undo the shower" is
    `shower`, "undo the fan" is `the fan`, "undo the last list thing" is
    `list`. Leave it out for "undo that" - with no words this only reaches
    back a couple of hours, because it can only mean the thing just done.

    Anything changed since is kept rather than overwritten, and something
    that went out of the house (a print, a text) can't be called back; the
    reply says which. Pass that on as it comes.

    When it comes back with nothing to undo, say so plainly. Do not go looking
    for something else to undo.
  TXT
  args:        {
    matching: {
      type:        :string,
      required:    false,
      description: "Words naming which thing, e.g. 'shower', 'the fan'. Leave out for the " \
                   "last thing.",
    },
  },
  # "The last thing" means something different every single run.
  routinable:  false,
  confirm:     ->(payload, ctx) {
    matching = payload[:matching].to_s.squish.presence
    within = Undo::Finder::UNASKED_WINDOW unless matching
    found = Undo::Finder.newest(ctx.user, matching, within: within)
    if found.nil?
      raise(matching ? %(nothing matching "#{matching}" to undo) : "nothing recent to undo")
    end

    {
      summary:  "Undo #{found.title}?",
      resolved: { interaction_id: found.id, undo_summary: found.title },
    }
  },
  label:       ->(payload, _ctx) { { title: "Undo", sub: payload[:undo_summary] } },
  execute:     ->(payload, ctx) {
    target = Interaction.where(user: ctx.user).find_by(id: payload[:interaction_id])
    raise "can't find that any more" if target.nil?
    raise "that's already been undone" if target.undone?

    { summary: Undo.revert!(target).reply }
  },
  receipt:     ->(result, _ctx) { result[:summary].to_s.presence || "Done, undone." },
)

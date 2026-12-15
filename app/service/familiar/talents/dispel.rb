Familiar::Talents.register(
  name:        :dispel,
  summary:     "Undo (dispel) the last thing they did - something you did for them, a log, a " \
               "tick, a press - or the last one matching a few words.",
  description: <<~TXT,
    Takes back the most recent thing the person did, wherever they did it:
    something you did for them, a log from the app, a list item ticked on a
    hearth, a hot link pressed, a fan turned on. Everything that action set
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

    A request that made something and then acted on it ("add the chore, then
    mark it done") is several steps, each undone on its own: one call per
    step, newest first. When it was done to the wrong thing, undo the steps,
    then do the whole request again on the right one.

    When it comes back with nothing to dispel, say so plainly. Do not go looking
    for something else to dispel.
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
  ritual_step: false,
  confirm:     ->(payload, ctx) {
    matching = payload[:matching].to_s.squish.presence
    within = Dispel::Finder::UNASKED_WINDOW unless matching
    found = Dispel::Finder.newest(ctx.user, matching, within: within)
    if found.nil?
      raise(matching ? %(nothing matching "#{matching}" to dispel) : "nothing recent to dispel")
    end

    {
      summary:  "Dispel #{found.title}?",
      resolved: { interaction_id: found.id, dispel_summary: found.title },
    }
  },
  label:       ->(payload, _ctx) { { title: "Dispel", sub: payload[:dispel_summary] } },
  execute:     ->(payload, ctx) {
    target = Interaction.where(user: ctx.user).find_by(id: payload[:interaction_id])
    raise "can't find that any more" if target.nil?
    raise "that's already been dispelled" if target.dispelled?

    { summary: Dispel.revert!(target).reply }
  },
  receipt:     ->(result, _ctx) { result[:summary].to_s.presence || "Dispelled." },
)

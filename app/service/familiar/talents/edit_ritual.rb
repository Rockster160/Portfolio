Familiar::Talents.register(
  name:        :edit_ritual,
  summary:     "Change ONE step of a saved ritual and keep the rest. Replacing the whole thing " \
               "is save_ritual.",
  description: <<~TXT,
    Change ONE step of a ritual they already saved, leaving every other step
    exactly as it is. "The lockdown script was supposed to be darkness, not
    total darkness" is this.

    ## Why this and not save_ritual

    `save_ritual` over the same name replaces the WHOLE sequence, which means
    writing out every step again. You can only see a ritual's steps as short
    phrases in `rituals` - "cast sigil: HASS Scene" tells you the talent
    and the name and nothing about its other arguments - so re-saving from
    those phrases silently drops whatever they didn't mention. Use this when
    they're correcting a detail, and `save_ritual` when they're describing the
    sequence over from scratch.

    ## Arguments

      name: the ritual, fuzzy, matched against `rituals` in get_context.
      step: WHICH step, counting from 1 down the `steps` list of that entry.
      set:  a JSON object of the arguments to change on that step,
            {"<arg>":"<new value>"}. Only the keys you name are touched; the rest
            of that step's arguments stay as they were.

    The changed step is re-checked before anything is stored, exactly as a
    fresh save is - so a value that matches nothing of theirs comes straight
    back to you while they're still here to say which one they meant.

    To change WHICH steps there are, or their order, that's `save_ritual` with
    the full sequence. To delete a ritual outright, `forget_ritual`.

    **A correction is a talent call.** They told you a saved ritual is wrong;
    saying you fixed the wording without calling this leaves the ritual armed
    with the value they just told you was wrong, and now they think it's
    handled.

    **A RITUAL THEY SAY IS BROKEN MAY ALREADY BE RIGHT.** If this comes back
    saying the step is already set that way, that is the answer: do not try
    again with the same values, and do not report a fix. The ritual stores what
    they asked for, and the fault is downstream of it - the sigil it casts,
    or the device on the end. Say the ritual already reads correctly and that
    the problem is elsewhere. Repeating the call is how one wrong blind became
    three rounds of "fixed" against a ritual that never changed.
  TXT
  args:        {
    name: { type: :string,  required: true, description: "Ritual name, fuzzy" },
    step: { type: :integer, required: true, description: "Which step to change, 1-based, in the order `rituals` lists them" },
    set:  { type: :string,  required: true, template: true, description: "JSON object of arguments to change on that step, {\"<arg>\":\"<new value>\"}" },
  },
  # Same level as save_ritual: a correction they just asked for out loud, on a
  # record that is only ever read when they run it. Waiting on a tap would leave
  # the wrong value armed for exactly as long as it takes them to notice.
  level:       1,
  # Editing a ritual from inside a ritual is a knot with no use case behind
  # it, and the same reason save_ritual and forget_ritual are excluded.
  ritual_step: false,
  confirm:     ->(payload, ctx) {
    ritual = Familiar::Rituals.find(ctx.user, payload[:name])
    raise "no ritual called #{payload[:name].inspect}" if ritual.nil?

    steps = Array(ritual.steps).map(&:deep_dup)
    index = payload[:step].to_i
    unless index.between?(1, steps.length)
      raise "#{ritual.name} has #{steps.length} step#{"s" if steps.length != 1}, so there's no step #{index}"
    end

    changes = (JSON.parse(payload[:set].to_s) rescue nil)
    raise "`set` needs to be a JSON object of the arguments to change" unless changes.is_a?(Hash)
    raise "`set` is empty - name at least one argument to change" if changes.empty?

    target = steps[index - 1]
    was    = Ritual.step_phrase(target)
    # Merged, not replaced. The step's other arguments are the ones nobody
    # mentioned, and they're also the ones that can't be read back off the
    # summary phrase - so replacing the payload wholesale is how "fix the
    # scene" quietly drops the position the blinds close to.
    target["payload"] = (target["payload"] || {}).merge(changes.transform_keys(&:to_s))

    # The same gate a fresh save goes through, over the whole sequence rather
    # than the one step: check_var_flow! is a property of the ritual, not of
    # any step in it, and an edit can break it.
    checked = Familiar::Rituals.sanitize(steps, ctx, inputs: ritual.inputs)

    # AN EDIT THAT CHANGES NOTHING IS NOT A FIX, and saying it was is worse
    # than saying nothing: they stop looking at the ritual, which was never
    # the problem, and the thing that IS wrong keeps happening.
    #
    # A ritual can be correct from the moment it was made while the device
    # still behaves wrongly, because the spell it casts inverts a value on its
    # way to the house. Told the ritual is broken,
    # three separate turns rewrote it to the identical payload and reported it
    # fixed (5128, 5136, 5142), and the person re-ran it and hit the same wall
    # each time. The step PHRASE carries no arguments, so `was` and `now` were
    # the same string and even the chip couldn't show there was no difference.
    #
    # Compared against what is stored, so this catches a no-op however it
    # arises. It fails OPEN - if `sanitize` normalizes a stored step, the two
    # won't match and the write goes ahead as before, which is the safe
    # direction for a guard whose false positive would block a real correction.
    if checked.as_json == Array(ritual.steps).as_json
      raise "step #{index} of #{ritual.name} is already set that way, so there is nothing to change. " \
            "Tell them it already reads what they asked for rather than reporting a fix, and that whatever " \
            "is going wrong is happening somewhere other than this ritual."
    end

    {
      summary:  "Change step #{index} of **#{ritual.name}**?",
      resolved: {
        ritual_id:   ritual.id,
        ritual_name: ritual.name,
        step_index:  index,
        steps:       checked,
        was:         was,
        now:         Ritual.step_phrase(checked[index - 1]),
      },
    }
  },
  label:       ->(payload, _ctx) {
    { title: payload[:ritual_name].to_s, sub: ["step #{payload[:step_index]}", payload[:was], "→ #{payload[:now]}"].compact_blank.join("\n") }
  },
  execute:     ->(payload, ctx) {
    ritual = ctx.user.rituals.find_by(id: payload[:ritual_id])
    raise "that ritual is gone" if ritual.nil?

    ritual.update!(steps: Array(payload[:steps]))
    { ritual_name: ritual.name, step_index: payload[:step_index], now: payload[:now] }
  },
  receipt:     ->(result, _ctx) { "**#{result[:ritual_name]}** step #{result[:step_index]} → #{result[:now]} ✓" },
)

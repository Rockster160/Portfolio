Familiar::Talents.register(
  name:        :run_ritual,
  summary:     "Run a saved ritual when what they said IS its name. Rarely the right call.",
  description: <<~TXT,
    Run one of the person's saved rituals - a sequence they named once so they
    never have to spell it out again.

    A POWER-USER SHORTCUT, not a way of understanding requests. Almost nothing
    they say is a ritual. Reach for this when what they said matches the name
    of one listed under "Rituals they've saved" in your prompt - word order
    doesn't have to match, "cup water" finds **water cup** - and pass that
    name. When it does match, running it beats doing the steps by hand: it is
    the exact sequence they saved, in order, with the counts and waits intact.
    A ritual that marks a chore three times marks it three times; the same
    request rebuilt by hand tends to come out as one.

    Everything else is an ordinary request and goes to the ordinary talents. A
    phrase naming a device or a chore - the printer, the lights, the fan, the
    car - lives in `attuned_spells` and `sigils`, and that is where you
    look. Do NOT treat an unfamiliar short phrase as probably-a-ritual, do not
    fetch the rituals list to check (the names are already in front of you),
    and never answer a request by reporting that no ritual is saved for it:
    they asked for a thing to happen, and your filing is not an answer. Do the
    thing. If it's clearly something they'll ask for again, offering to save it
    AFTERWARDS is fine.

    A ritual listed as TAKING something is handed it here: "sleep timer 30"
    is the ritual **sleep timer** with `inputs: "30"`. Pass the values in the
    order the list names them, or as `name=value` pairs.
  TXT
  args:        {
    name:   { type: :string, required: true, description: "Ritual name, from the list in your prompt" },
    inputs: {
      type:        :string,
      required:    false,
      description: "The values a ritual that takes some is given this time - \"30\", or \"minutes=30\". " \
                   "Null for a ritual that takes none",
    },
  },
  # Never actually reached: Turn#build_proposals swaps this call for the steps
  # it names before ProposalBuilder ever sees it, and each of those carries its
  # own level. Declared as 1 so nothing treats the run itself as a checkbox.
  level:       1,
  ritual_step: false,
  confirm:     ->(payload, ctx) {
    ritual = Familiar::Rituals.find(ctx.user, payload[:name])
    raise "no ritual called #{payload[:name].inspect}" if ritual.nil?
    raise "#{ritual.name} has no steps to run" if ritual.markers.empty?

    # Steps hold NAMES and re-resolve on every run, so one can rot: the chore
    # gets renamed, the spell gets deleted, and what was a working ritual
    # becomes a marker ProposalBuilder silently drops. Checking here means the
    # model hears about it before it writes a line taking credit, rather than
    # the person finding out weeks later that a button stopped doing anything.
    Familiar::Rituals.check_runnable!(ritual, ctx)

    given   = Familiar::Rituals.given_inputs(ritual, payload[:inputs])
    missing = Familiar::Rituals.missing_inputs(ritual, given)
    raise "#{ritual.name} needs #{missing.to_sentence} - ask them, then pass it in `inputs`" if missing.any?

    ritual.touch_run!
    {
      summary:  "Run **#{ritual.name}**? (#{ritual.summary.join(", ")})",
      resolved: { ritual_id: ritual.id, ritual_name: ritual.name, steps: ritual.summary },
    }
  },
  label:       ->(payload, _ctx) {
    { title: (payload[:ritual_name] || payload[:name]).to_s, sub: Array(payload[:steps]).join("\n").presence }
  },
  execute:     ->(payload, _ctx) {
    # Expansion happens in Familiar::Oracle::Turn#build_proposals. Getting here means
    # a call slipped past it, and running nothing while reporting success is
    # exactly the failure a ritual exists to prevent - so say so loudly.
    raise "ritual #{payload[:ritual_name].inspect} reached execute unexpanded"
  },
  receipt:     ->(_result, _ctx) {},
)

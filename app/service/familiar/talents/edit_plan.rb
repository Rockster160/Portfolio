Familiar::Talents.register(
  name:        :edit_plan,
  summary:     "Change or cancel a plan already set up - the reminders, lookouts and stop rules one " \
               "request made - as one thing: push it all back an hour, change what it waits for or " \
               "runs, add a condition, cancel the lot (\"forget the whole garage plan\").",
  description: <<~TXT,
    Change a plan that's already running, whole. One request often becomes
    several rows - a lookout that runs things, a reminder later that night, the
    rule that stops it - and in `upcoming_reminders` / `active_lookouts` each
    of those carries the same `plan` id. This changes them together, so
    "push the garage stuff back an hour", "only do that on weekdays", "have it
    tell Chelsea instead" and "forget the whole thing" are each ONE call.

    `plan` is that id (the `p`-prefixed one), or words from any of its parts,
    for the whole plan. A row's own numeric id aims at that one part alone - which is also
    how a reminder with no `plan` tag is changed here.

    Change only what they mentioned; everything else stays as it is.

      shift       move every timed part by this much: "+1h", "-30m", "+1d"
      at          the new time, when the plan has exactly one timed part
      only_if     replace what has to hold before any part goes ahead - the
                  same JSON array schedule_reminder and remind_when take.
                  `[]` removes every condition.
      only_if_any with only_if: any one of them instead of all
      when, target, attunement, when_phrase, past_phrase
                  change what its lookout waits for - remind_when's arguments
      steps       replace what it runs (JSON array of {talent_name, payload})
      add_steps   run these as well, after what it already runs
      text        new wording, when only one part says anything
      notify      who it's for: a household member's first name, or "me"
      expires     last day its lookout stays armed ("today", "friday")
      cancel      true removes every part

    Something it can't change raises before anything moves, and says which
    part was the problem - pass the row id as `plan` to aim at it alone.
  TXT
  args:        {
    plan:        { type: :string,  required: true,  description: "The `plan` id from context or words from it for the whole plan; one row's id for just that part" },
    shift:       { type: :string,  required: false, description: "Move every timed part by this much: \"+1h\", \"-30m\", \"+1d\"" },
    at:          { type: :string,  required: false, description: "New time (ISO-8601 with offset), when there's one timed part" },
    only_if:     { type: :string,  required: false, description: "JSON array of conditions replacing the current ones; [] clears them" },
    only_if_any: { type: :boolean, required: false, description: "With only_if: go ahead when ANY holds" },
    when:        { type: :enum,    required: false, values: Familiar::LookoutCondition::CONDITIONS, description: "New condition for its lookout, as remind_when takes it" },
    target:      { type: :string,  required: false, description: "With `when`: the place / chore / event / calendar" },
    attunement:  { type: :string,  required: false, description: "With when=custom: the Arcana attunement" },
    when_phrase: { type: :string,  required: false, description: "With when=custom: what the attunement means" },
    past_phrase: { type: :string,  required: false, description: "With when=custom: the same, as having happened" },
    steps:       { type: :string,  required: false, description: "JSON array of {talent_name, payload} replacing what it runs" },
    add_steps:   { type: :string,  required: false, description: "JSON array of {talent_name, payload} to run after what it already runs" },
    text:        { type: :string,  required: false, description: "New wording, for a plan with one part that speaks" },
    notify:      { type: :string,  required: false, description: "Who it's for now: a household member's first name, or \"me\"" },
    expires:     { type: :string,  required: false, description: "Last day its lookout stays armed" },
    cancel:      { type: :boolean, required: false, description: "Remove every part of the plan" },
  },
  # Plans come and go; a saved copy would edit whichever one exists next week.
  ritual_step: false,
  confirm:     ->(payload, ctx) { Familiar::PlanEdit.new(ctx, payload).resolve },
  label:       ->(payload, _ctx) {
    { title: payload[:title].to_s.presence || "Change plan", sub: Array(payload[:lines]).join("\n").presence }
  },
  # Level 2: it lands now, and unticking the row puts every part back.
  level:       2,
  execute:     ->(payload, ctx) { Familiar::PlanEdit.apply!(ctx, payload) },
  receipt:     ->(result, _ctx) {
    lines = Array(result[:lines])
    "#{result[:title]}#{":" if lines.any?} #{lines.join("; ")} ✓".squish
  },
)

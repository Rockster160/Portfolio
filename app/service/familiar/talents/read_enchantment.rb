Familiar::Talents.register(
  name:        :read_enchantment,
  summary:     "What something their house tracks is doing right now - the dog up or napping, " \
               "inside or out, hungry, quiet; the kennel or a gate open - for how long, and when " \
               "each of its timers is next due.",
  roster:      ->(user) { Familiar::Instances.names(user) },
  description: <<~TXT,
    Reads one thing their house keeps track of, by name (theirs are listed
    after this). They'll often call it something else - "the dog", "the
    pup", "the kennel", "the gate" - so match it to the name.

    What comes back, every time on their own clock:

    - `forms`: each enchantment it has and the form it is in, `since` when
      and `for` how long, and the shift that put it there (`by`).
    - `signs`: conditions over those forms and whether each `holds` now.
    - `timers`: the ones running. `due` with `in` is still ahead. `went_off`
      or `was_due` with `ago` has already passed - that time is behind them,
      so never give it as still to come. `holding_until` means it came due
      and is waiting on that sign before it goes off. `skipped` means its
      next time is passed over.
    - `idle_timers`: the ones not running, and what each runs during.
    - `traits`: its settings, with the `default` beside any that was changed.
    - `shifts`: what each shift would move from where it is now.

    Answer questions about it from this - is she napping, how long has she
    been out, is she hungry, when's the next nap, is the gate open - and
    never from something said earlier in the thread or a time worked out in
    your head. When they ask "when", the next timer due is usually the
    answer, and how long it has been in its form is background unless they
    asked for it.

    Say it in plain words: `nap_due` is "her next nap", `overnight` is
    "down for the night". The names are for calls, not for prose.
  TXT
  feature:     :arcana,
  args:        {
    instance: { type: :string, required: true, description: "Which tracked thing, by its name" },
  },
  level:       1,
  answers:     true,
  ritual_step: false,
  confirm:     ->(payload, ctx) {
    object = Familiar::Instances.find(ctx.user, payload[:instance])
    Familiar::Instances.missing!(ctx.user, payload[:instance]) if object.nil?

    { summary: "Read #{object.name}", resolved: { object_id: object.id, instance: object.name } }
  },
  label:       ->(payload, _ctx) { { title: payload[:instance].to_s } },
  execute:     ->(payload, ctx) {
    object = Instance.find(payload[:object_id])
    Familiar::Instances::View.call(object, ctx.user)
  },
)

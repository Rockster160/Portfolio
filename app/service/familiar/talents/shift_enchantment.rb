Familiar::Talents.register(
  name:        :shift_enchantment,
  summary:     "Change something their house tracks: shift it (\"unquiet her\"), move, set, " \
               "skip or restart one of its timers (\"push her wake-up back 15\"), or change one of " \
               "its traits (settings).",
  roster:      ->(user) { Familiar::Instances.names(user) },
  description: <<~TXT,
    Changes one thing their house keeps track of, by name (theirs are listed
    after this). Shift, timer and trait names are the ones `read_enchantment` shows
    for it; one that doesn't exist is refused with the real ones, so pick
    from those and call again rather than guessing twice.

    `action` says what to do:

    - `shift` with `name`: sends that shift, which moves its enchantments
      from the form they are in now. "Unquiet her" is the `unquiet` shift.
      When no route starts from where it is, nothing moves and the answer
      says so.
    - `move_timer` with `name` and `minutes`: shifts a running timer.
      Positive is later - "push her wake-up back 15" is 15 - and negative is
      earlier - "bring it forward 10" is -10.
    - `set_timer` with `name` and `at`: puts a running timer at a clock time.
    - `skip_timer` with `name`: passes over its next time - "skip the next
      nap" skips the timer for the next nap, and the one after stays. A
      scheduled one that is overdue is the one skipped, and the timer moves
      to the next time still ahead.
    - `restart_timer` with `name`: counts it again from now.
    - `set_trait` with `name` and `value`: changes a setting, and it STAYS
      changed until it's set again or reset. A length is written like 30m,
      90m or 1h30m; times of day like 12:00 17:00. `reset_trait` with `name`
      puts it back to its default.

    A timer only runs while the form or sign it belongs to holds, so one
    that isn't running can't be moved - the answer says what it runs during.

    It happens before you reply and the answer carries the instance as it
    now stands, on their clock. Say what changed from that - "her wake-up's
    at 3:22 now" - and when nothing changed, say it was already that way.
  TXT
  feature:     :arcana,
  args:        {
    instance: { type: :string, required: true, description: "Which tracked thing, by its name" },
    action:   {
      type:        :enum,
      required:    true,
      values:      Familiar::Instances::CHANGES,
      description: "What to change",
    },
    name:     { type: :string, required: true, description: "The shift, timer or trait, as read_enchantment names it" },
    minutes:  {
      type:        :integer,
      required:    false,
      description: "move_timer only: minutes to shift it, positive for later and negative for earlier",
    },
    at:       { type: :iso_time, required: false, description: "set_timer only: when it should go off" },
    value:    { type: :string, required: false, description: "set_trait only: the new setting" },
  },
  level:       1,
  # Answers as well as acts: whether a shift moved anything, and where a
  # timer landed, is only known once it has run, and the reply has to be
  # written from that.
  answers:     true,
  acts:        true,
  confirm:     ->(payload, ctx) {
    object = Familiar::Instances.find(ctx.user, payload[:instance])
    Familiar::Instances.missing!(ctx.user, payload[:instance]) if object.nil?

    action = payload[:action].to_s.to_sym
    name = Familiar::Instances.check!(object, action, payload)
    summary = "#{object.name}: #{Familiar::Instances.did(action, name, payload)}"
    { summary: summary, resolved: { object_id: object.id, instance: object.name, name: name } }
  },
  label:       ->(payload, _ctx) {
    did = Familiar::Instances.did(payload[:action].to_s.to_sym, payload[:name].to_s, payload)
    { title: "#{payload[:instance]} #{did}".squish }
  },
  execute:     ->(payload, ctx) {
    object = Instance.find(payload[:object_id])
    result = Familiar::Instances.change!(object, payload, ctx)

    # Answering in-turn means nothing files a receipt, so this does. Nothing
    # moving isn't a failure and gets no chip: the reply says it was already
    # that way.
    if ctx.conversation && result[:changed]
      timer = result[:timer] || {}
      Familiar::ActivityChip.post!(
        conversation: ctx.conversation,
        user:         ctx.user,
        talent_name:  :shift_enchantment,
        body:         "#{object.name}: #{result[:did]}",
        detail:       (timer[:due] || timer[:went_off]),
        payload:      payload.slice(:instance, :action, :name, :minutes, :value).compact,
      )
    end
    result
  },
  receipt:     ->(_result, _ctx) {},
)

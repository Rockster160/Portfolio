Buddy::Tools.register(
  name:        :change_state,
  summary:     "Change something their house tracks: send it an event (\"unquiet her\"), move, set, " \
               "skip or restart one of its timers (\"push her wake-up back 15\"), or change one of " \
               "its settings.",
  roster:      ->(user) { Buddy::Machines.names(user) },
  description: <<~TXT,
    Changes one thing their house keeps track of by state, by name (theirs
    are listed after this). Event, timer and value names are the ones
    `read_state` shows for it; one that doesn't exist is refused with the
    real ones, so pick from those and call again rather than guessing twice.

    `action` says what to do:

    - `event` with `name`: sends that event, which moves its machines from
      where they are now. "Unquiet her" is the `unquiet` event. When no route
      starts from where it is, nothing moves and the answer says so.
    - `move_timer` with `name` and `minutes`: shifts a running timer.
      Positive is later - "push her wake-up back 15" is 15 - and negative is
      earlier - "bring it forward 10" is -10.
    - `set_timer` with `name` and `at`: puts a running timer at a clock time.
    - `skip_timer` with `name`: passes over its next time - "skip the next
      nap" skips the timer for the next nap, and the one after stays.
    - `restart_timer` with `name`: counts it again from now.
    - `set_value` with `name` and `value`: changes a setting, and it STAYS
      changed until it's set again or reset. A length is written like 30m,
      90m or 1h30m; times of day like 12:00 17:00. `reset_value` with `name`
      puts it back to its default.

    A timer only runs while the state or check it belongs to holds, so one
    that isn't running can't be moved - the answer says what it runs during.

    It happens before you reply and the answer carries the instance as it
    now stands, on their clock. Say what changed from that - "her wake-up's
    at 3:22 now" - and when nothing changed, say it was already that way.
  TXT
  feature:     :jil,
  args:        {
    instance: { type: :string, required: true, description: "Which tracked thing, by its name" },
    action:   {
      type:        :enum,
      required:    true,
      values:      Buddy::Machines::CHANGES,
      description: "What to change",
    },
    name:     { type: :string, required: true, description: "The event, timer or value, as read_state names it" },
    minutes:  {
      type:        :integer,
      required:    false,
      description: "move_timer only: minutes to shift it, positive for later and negative for earlier",
    },
    at:       { type: :iso_time, required: false, description: "set_timer only: when it should go off" },
    value:    { type: :string, required: false, description: "set_value only: the new setting" },
  },
  level:       1,
  # Answers as well as acts: whether an event moved anything, and where a
  # timer landed, is only known once it has run, and the reply has to be
  # written from that.
  answers:     true,
  acts:        true,
  confirm:     ->(payload, ctx) {
    object = Buddy::Machines.find(ctx.user, payload[:instance])
    Buddy::Machines.missing!(ctx.user, payload[:instance]) if object.nil?

    action = payload[:action].to_s.to_sym
    name = Buddy::Machines.check!(object, action, payload)
    summary = "#{object.name}: #{Buddy::Machines.did(action, name, payload)}"
    { summary: summary, resolved: { object_id: object.id, instance: object.name, name: name } }
  },
  label:       ->(payload, _ctx) {
    did = Buddy::Machines.did(payload[:action].to_s.to_sym, payload[:name].to_s, payload)
    { title: "#{payload[:instance]} #{did}".squish }
  },
  execute:     ->(payload, ctx) {
    object = JilObject.find(payload[:object_id])
    result = Buddy::Machines.change!(object, payload, ctx)

    # Answering in-turn means nothing files a receipt, so this does. Nothing
    # moving isn't a failure and gets no chip: the reply says it was already
    # that way.
    if ctx.conversation && result[:changed]
      timer = result[:timer] || {}
      Buddy::ActivityChip.post!(
        conversation: ctx.conversation,
        user:         ctx.user,
        tool_name:    :change_state,
        body:         "#{object.name}: #{result[:did]}",
        detail:       (timer[:due] || timer[:went_off]),
        payload:      payload.slice(:instance, :action, :name, :minutes, :value).compact,
      )
    end
    result
  },
  receipt:     ->(_result, _ctx) {},
)

Familiar::Talents.register(
  name:        :set_command,
  summary:     "\"Set <button> to <something>\", \"btn 9 should ...\", \"program button 9 to ...\", " \
               "\"when I say X, do Y\": choose what one of their buttons, phrases or automations " \
               "does from now on, each time it runs. Saving it runs nothing.",
  roster:      ->(user) { Familiar::Commands.roster(user) },
  description: <<~TXT,
    Some of their automations leave a key for you to fill: the spell calls
    `Familiar.command("<key>")`, and the items saved under that key run each time
    the spell does. The keys, and what each does now, are listed after this
    talent's summary; match `key` loosely against what they called it, and if
    none fits, say which keys exist rather than guessing.

    A button or phrase with no key yet gets one here too. Pass `button` with
    the button's name, and `press` when it's only a single, double or hold
    press; `phrase` for spoken words Incantation listens for; or an Arcana `attunement` for
    anything else. `key` is then the name to give it ("Button 9"). That makes
    a spell which runs the key whenever it is invoked, and fills it. The buttons
    that have been pressed are listed after the summary as "button <name>":
    "button 9" is the one named Btn#9. A button not listed has never been
    pressed, and has to be pressed once before it can be set.

    **Saving is the whole job.** Nothing on the key runs until the button is
    pressed or the words are said, and that is how they try it. Don't run any
    of the items now to check them: it moves or switches real things nobody
    asked to have done yet. The reply says what's set and what to press.

    `items` is a JSON array, in order, of `{"talent_name": "...", "payload": {...}}`
    exactly as `save_ritual` takes steps. Build it from their real spells and
    sigils, with the arguments that do what they asked, whenever those can
    do it: saved calls run the instant the automation does, with no model in
    between. Read each candidate's options before deciding a request needs
    more than that - one whose options already cover the action covers it.

    An item can also carry `only_if` beside its call: a JSON array of
    conditions checked at every run before any item goes ahead, and the item
    is skipped when they don't all hold (`only_if_any: true` for any one).

      {"device": <name in device_states>, "state": <its state>}
      {"device": <name in device_states>, "state": <its state>, "expect": "is_not"}
      {"after": "22:00", "before": "06:00"}            a window of the day
      {"place": "home", "expect": "away"}              where THEY are
      {"find": "chore_completions", "query": "name:\\"<Chore Name>\\" is:today", "expect": "missing"}
      {"spell": <a sigil from sigils>, "expect": "truthy"}     or "falsy"
      {"press": "hold"}                                which press ran it: single, double or hold

    "This if that, otherwise the other" is two items with opposite
    conditions, and still runs with no model in between. So a button that
    does one thing on a tap and another on a hold is one key with two items,
    `{"press": "single"}` on one and `{"press": "hold"}` on the other. That
    works on a key that's already set, when its button runs it on any press.

    "Holding" a button is its hold press, never another word for pressing it.
    "Make a hold do X", "when I hold it, X", on a button that already does
    something keeps what it does on the tap: save BOTH, the item it has now (every argument as shown
    after the summary) gated to `{"press": "single"}`, and X gated to
    `{"press": "hold"}`. Saving X alone, ungated, replaces the tap - every
    press would then do X.

    Only when nothing they have can do it, even with a condition on it, use
    `{"talent_name":"ask_familiar","payload":{"text":<their words>}}`, which hands
    the words back to you as a fresh request on every run.

    Saving REPLACES what was there; an empty array `[]` clears it. A key
    made here, by naming a button or phrase, goes too when it's cleared, so
    "unprogram button 9" or "stop listening for movie time" leaves the button
    or phrase doing nothing at all, free to program again. When
    they want it to do something more as well ("also", "and"), pass
    `add: true` with only the new items, and they go after what's there. A
    replace that keeps some of what's there passes those items with every
    argument shown for them after the summary.

    Every button press also flashes a purple notification light. Leave
    `flash` out unless they ask about it. A button whose items flash a light
    themselves (flashing the desk light blue) has the purple turned off when
    it's saved, so it doesn't flash over theirs. Pass `flash: "off"` when they
    ask for no flash. Pass the places or light entity ids to flash
    instead when they say it should flash somewhere else ("bathroom",
    "light.desk"), and `"usual"` to put it back. Only the flash changing, with
    what the button does left alone, leaves `items` out. The flash belongs to
    the button, so it changes for every press of it, tap and hold alike.
  TXT
  feature:     :arcana,
  args:        {
    key:        { type: :string, required: true, description: "The key to fill, from the list after the summary, or the name for a new one" },
    items:      { type: :string, required: false, description: "JSON array of {talent_name, payload, only_if?}, in order; [] clears it. Leave out only when just the flash changes" },
    add:        { type: :boolean, required: false, description: "true puts the items after what's already there instead of replacing it" },
    button:     { type: :string, required: false, description: "A button's name, from the list after the summary" },
    press:      { type: :string, required: false, description: "For a new button key: single, double or hold; omit for any press" },
    phrase:     { type: :string, required: false, description: "Spoken words Incantation listens for, that should run it" },
    attunement: { type: :string, required: false, description: "An Arcana attunement, for anything that isn't a button or phrase" },
    flash:      { type: :string, required: false, description: "Only when asked, or when the items flash a light themselves: \"off\", \"usual\", or the places or light ids to flash instead, comma separated" },
  },
  level:       1,
  ritual_step: false,
  merge_key:   ->(payload) { "set_command:#{payload[:key].to_s.downcase.strip}" },
  supersedes:  true,
  confirm:     ->(payload, ctx) {
    flash = Familiar::ButtonFlash.setting(payload[:flash])
    if payload[:items].nil?
      raise "items is needed, unless only the flash is changing" if flash.nil?

      return Familiar::ButtonFlash.confirm_alone(ctx.user, payload, flash)
    end

    attunement = Familiar::Commands.attunement_for(
      ctx.user,
      button:     payload[:button],
      press:      payload[:press],
      phrase:     payload[:phrase],
      attunement: payload[:attunement],
    )
    # An attunement that already runs a key fills that key, whatever they
    # called it this time; one that doesn't makes a new key under the name given.
    key = attunement ? Familiar::Commands.key_on(ctx.user, attunement) : Familiar::Commands.key(ctx.user, payload[:key])
    if attunement && key.nil?
      key = payload[:key].to_s.squish
      raise "a new key needs a name" if key.blank?
      raise "a key can't have quotes or backslashes in it" if key.match?(/["\\]/)
      if Familiar::Commands.key(ctx.user, key)
        raise "#{key} already runs from something else - give this one its own name"
      end

      created = attunement
    end
    if key.nil?
      keys = Familiar::Commands.keys(ctx.user)
      none = "no automation calls Familiar.command(#{payload[:key].to_s.inspect})"
      raise "#{none} - name a button, phrase or attunement to make one" if keys.empty?

      known = Familiar::Commands.described_keys(ctx.user).to_sentence
      raise "#{payload[:key].to_s.inspect} isn't a key - the ones their automations have are " \
            "#{known}"
    end

    rows = Familiar::Rituals.parse_rows(payload[:items]).map { |row| row.to_h.deep_stringify_keys }
    asks, calls = rows.partition { |row| row["talent_name"] == Familiar::Commands::ASK }
    raise "an ask_familiar item needs its `text`" if asks.any? { |row| row.dig("payload", "text").blank? }

    gates = Familiar::Commands::GATE_KEYS
    steps = calls.any? ? Familiar::Rituals.sanitize(calls.map { |row| row.except(*gates) }, ctx).each : [].each
    items = rows.map { |row|
      item = row["talent_name"] == Familiar::Commands::ASK ? row.slice("talent_name", "payload") : steps.next
      condition = Familiar::Commands.gate(ctx.user, row)
      condition ? item.merge(Familiar::Commands::ONLY_IF => condition) : item
    }
    items = Familiar::Commands.items(ctx.user, key) + items if ActiveModel::Type::Boolean.new.cast(payload[:add])
    if created && items.empty?
      raise "#{Familiar::Commands.invocation_phrase(created) || created} has nothing on it to clear"
    end

    runs_from = attunement || Familiar::Commands.slots(ctx.user).to_h[key]
    device = Familiar::ButtonFlash.device(runs_from)
    if flash && device.nil?
      raise "the press flash belongs to a button, and #{key} doesn't run from one"
    end

    # A button whose items flash a light of their own would have the purple
    # press flash land on top of it.
    own_light = device && Familiar::ButtonFlash.flashes?(ctx.user, items)
    flash ||= Familiar::ButtonFlash::OFF_SETTING if own_light
    device = nil if flash.nil?
    retire = Familiar::Commands.made_spell(ctx.user, key) if items.empty?
    # Several keys can share a name like "Button", so the summary says what
    # runs it; it is the line the model reads back when asked what it set.
    runs_on = attunement || Familiar::Commands.slots(ctx.user).to_h[key]
    trigger = Familiar::Commands.invocation_phrase(runs_on.to_s) if runs_on
    {
      summary:  "#{retire ? "Clear" : "Set"} **#{key}**#{" (#{trigger})" if trigger}?",
      resolved: {
        key:            key,
        items:          items,
        new_attunement: created,
        retire_spell:   retire&.id,
        retire_on:      retire && Familiar::Commands.invocation_phrase(retire.attunement.to_s),
        flash_device:   device,
        flash_setting:  flash,
      },
    }
  },
  # `items` is resolved by now, with what `add` keeps already in front. See
  # Familiar::Commands.check_hold!.
  guard:       ->(payload, ctx) {
    return if payload[:flash_only]

    Familiar::Commands.check_hold!(
      ctx.user,
      payload[:key].to_s,
      Array(payload[:items]),
      said: ctx.said,
    )
  },
  label:       ->(payload, _ctx) {
    items = payload[:flash_only] ? [] : Array(payload[:items])
    lines = items.map { |item| Familiar::Commands.phrase(item.to_h.deep_stringify_keys) }
    on = Familiar::Commands.invocation_phrase(payload[:new_attunement].to_s) if payload[:new_attunement].present?
    lines.unshift("when #{on}") if on
    gone = "nothing happens when #{payload[:retire_on] || "its spell runs"}" if payload[:retire_spell]
    lines.push(gone) if gone && payload[:flash_device].present?
    lines.push(Familiar::ButtonFlash.phrase(payload[:flash_setting])) if payload[:flash_device].present?
    { title: payload[:key].to_s, sub: lines.join("\n").presence || gone || "does nothing extra" }
  },
  execute:     ->(payload, ctx) {
    # The flash goes first, so a light Home Assistant refuses leaves the
    # button as it was.
    if payload[:flash_device].present?
      reply = Familiar::ButtonFlash.set!(ctx.user, payload[:flash_device].to_s, payload[:flash_setting])
      flash = { flash: Familiar::ButtonFlash.phrase(payload[:flash_setting]), note: reply["note"].presence }
      if payload[:flash_only]
        # The flash is separate from what a press does, and a press that flashes
        # a light of its own still does. Said outright, so the change to one
        # isn't reported as the other stopping.
        runs = Familiar::Commands.items(ctx.user, payload[:key].to_s).map { |item|
          Familiar::Commands.phrase(item)
        }
        return { key: payload[:key].to_s, **flash, press_still_runs: runs.presence || "nothing" }
      end
    end
    if payload[:new_attunement].present?
      Familiar::Commands.create!(ctx.user, payload[:key].to_s, payload[:new_attunement])
    end
    Familiar::Commands.save!(ctx.user, payload[:key].to_s, Array(payload[:items]))
    ctx.user.spells.active.find_by(id: payload[:retire_spell])&.archive! if payload[:retire_spell]
    { key: payload[:key].to_s, cleared: Array(payload[:items]).empty?, **flash.to_h }
  },
  receipt:     ->(result, _ctx) {
    done = result[:cleared] ? "Cleared **#{result[:key]}**" : "Set **#{result[:key]}**"
    done = [done, result[:flash]].compact.join(", ")
    ["#{done} ✓", result[:note]].compact.join("\n")
  },
)

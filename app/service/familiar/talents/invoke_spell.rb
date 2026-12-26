Familiar::Talents.register(
  name:        :invoke_spell,
  summary:     "Invoke one of the automations in `attuned_spells` by name, now - scenes, fans, " \
               "lights.",
  # Reached through cast_spell; still runs the steps and calls that name it.
  internal:    true,
  description: <<~TXT,
    Invoke one of their spells by name. Use this when the person asks for
    something that maps to one of the spells in the `attuned_spells`
    section of the live context file - scenes ("chill mode", "good
    morning"), fans, lights, or any other spell on that list.

    Each entry is `{ id, name, scope, attunement, description }`. READ
    THE DESCRIPTION - names are terse and mechanical ("Great Fan",
    "ESP Button") while the description says what it actually does.
    Match on what the person wants, not on name similarity.

    `name` must be the entry's `name` verbatim.

    ## Passing data

    `attunement` is the match pattern. When it is a bare word
    (`fan-high`) the spell runs with no data - omit `data` entirely.

    When it has colons, everything after the scope is a FILTER the data
    has to satisfy. Supply matching `data` or the spell will NOT run.

    Format: space-separated `key:value` pairs. EVERY piece must have a
    colon - mixing a bare word in ("add name:X") silently parses wrong
    and nothing runs.

    Reading an attunement:
      * `scope:word`      - a bare word is a VALUE the data must contain.
                            Pair it with its natural key, almost always
                            `action`. So `event:add` -> `action:add`.
      * `scope:key::Value` - that key must equal Value. Send `key:Value`.

    Worked examples:

      attunement: `event:add name::<Event>`
      call:       name=<the spell's name>, data="action:add name:<Event>"

      attunement: `<scope>:device_name::"<Device Name>"`
      call:       name=<the spell's name>, data="device_name:<Device Name>"

      attunement: `<bare-word>`
      call:       name=<the spell's name>

    If a value itself contains spaces or colons, send `data` as a JSON
    object instead - that is accepted too:

      data='{"<key>":"<value with: a colon>","action":"add"}'

    If the attunement filters on something you cannot work out from what
    the person said, ask a short follow-up rather than guessing. If
    nothing on the list plausibly matches, say you do not have a spell
    wired for it - do not stretch a near-miss.

    The list only contains spells the person allowed you to run, and may
    include spells shared with them by someone else (those run under the
    owner's account).

    ## When it isn't on the list

    This talent invokes a spell BY NAME, so it can only reach that list. If
    they hand you a raw SCOPE instead - something shaped like
    `some:arcana:attunement` - that is `vow`, which announces the scope itself
    and needs no access to whatever is attuned to it. Same if they want it to
    happen LATER, or only if some condition holds. Don't tell them a scope
    isn't wired up because it isn't in your index; the index is a list of
    spells, not a list of scopes.
  TXT
  feature:     :arcana,
  args:        {
    name: { type: :string, required: true,  description: "Spell name to invoke, verbatim from the index" },
    data: { type: :string, required: false, description: "Colon-separated key:value data the attunement filters on. Omit for bare-scope spells." },
  },
  # Level 1: scenes / lights / fans / house automations run immediately (a
  # receipt confirms), matching how the person expects "turn on the lights" to
  # just happen rather than prompt a checkbox.
  level:       1,
  confirm:     ->(payload, ctx) {
    spell = ctx.resolve_invocation(payload[:name])
    raise "no spell matches #{payload[:name].inspect}" if spell.nil?

    data = payload[:data].to_s.strip.presence
    summary = (
      if data
        "Fire **#{spell[:name]}**? (`#{spell[:scope]}` with `#{data}`)"
      else
        "Fire **#{spell[:name]}**? (scope: `#{spell[:scope]}`)"
      end
    )
    { summary: summary, resolved: { spell_id: spell[:id], spell_name: spell[:name], scope: spell[:scope], data: data } }
  },
  label:       ->(payload, _ctx) {
    title = (payload[:spell_name] || payload[:name]).to_s
    subs = ["scope: #{payload[:scope] || "?"}"]
    subs << "data: #{payload[:data]}" if payload[:data].present?
    { title: title, sub: subs.join("\n") }
  },
  execute:     ->(payload, ctx) {
    # Same shape as the `invoke <scope>:<key>:<value>` command - scope plus
    # parsed data. Announces the SCOPE, so anything else the person can reach
    # on it and whose filter the data satisfies runs too, exactly like any
    # other invocation. auth_id records WHO asked; each resulting CastLog
    # runs as its own spell's owner, so (cast_log.user_id, auth_type_id) is
    # the on-behalf-of trail.
    data   = payload[:data].present? ? ::Tokenizing::InvokeData.parse(payload[:data], as: ctx.user) : {}
    spells = ::Arcana.invoke(ctx.user, payload[:scope].to_sym, data, auth: :familiar, auth_id: ctx.user.id)
    # What the spells that matched actually SAID. `Arcana.invoke` hands back
    # every spell it ran and each one's cast is already finished, so this
    # is the same value a spoken command comes back with (Incantation#command
    # reads exactly this). A ritual has no model turn to read it, so passing it
    # up is the only way it reaches the person — see ProposalBuilder#run_markers!.
    answer = Array(spells).filter_map { |spell| spell.try(:last_message).presence }.last
    # A spell that ran into an error, its own or one in a spell it called, has
    # still "run", so its error is the only sign the thing didn't happen.
    error = Array(spells).filter_map { |spell| spell.try(:last_error).presence }.first
    {
      fired:    error.nil?,
      spell_id: payload[:spell_id],
      scope:    payload[:scope],
      data:     payload[:data],
      answer:   (::Familiar::RawOutput.localize(answer, ctx.user) if answer),
      error:    error,
    }.compact
  },
  receipt:     ->(result, ctx) {
    name = ctx.proposal["payload"]&.dig("spell_name") || "spell"
    next "**#{name}** didn't go through" if result.is_a?(Hash) && result.with_indifferent_access[:error]

    "Fired **#{name}** ✓"
  },
)

Familiar::Talents.register(
  name:        :vow,
  summary:     "Vow a raw Arcana invocation for a time: fire a scope later, optionally only if a " \
               "check passes. A spell by name, now, is cast_spell.",
  description: <<~TXT,
    Put a raw Arcana INVOCATION on the clock, optionally behind a check. The
    promise to invoke it later is a vow.

    "If I've done the villager car by 8, fire `villager:car:charged`" is this:
    at 8 it looks, and it fires only if the answer says so.

    ## This is not `cast_spell`

    That one casts a spell BY NAME and can only reach the spells in your
    `sigils` and `attuned_spells` lists. This one announces a raw scope to
    everything attuned to it. Nothing is resolved, nothing is named, and **it
    does not matter whether you have access to whatever is attuned** - an
    invocation is an announcement, not a call. Anything of theirs attuned to
    that scope, whose filter the data satisfies, runs. If nothing is attuned,
    nothing happens and that is fine.

    So use this when they give you a SCOPE - something shaped like
    `some:arcana:attunement` - rather than the name of an automation. When they
    name an automation they want to happen right now, that's `cast_spell`.

    ## Arguments

      scope:  the attunement scope. Colons are fine and are read the way an
              attunement reads them: the first segment is the scope, the rest
              is the filter data. `villager:car:charged` invokes scope
              `villager` with `car:charged`.
      data:   extra `key:value` pairs, or a JSON object when a value has spaces
              or colons in it. Merged over anything parsed out of `scope`.
      at:     when to fire (ISO datetime). Required.

    ## The check

    Same shape as `schedule_reminder`, and the reason to reach for this at all:

      check / check_query / check_expect  - a search. QUOTE ANY VALUE WITH A
              SPACE: `name:"<Two Words>"` is one term, and
              `name:<Two Words>` is a term plus a loose word that
              match things nobody asked about.
      check_spell / check_expect          - ask one of their sigils
              instead, and read what it says.
      check_place / check_expect          - where they ARE when it fires.
              `at` or `away`. The place defaults to home, which is what
              somebody means when they name no place at all.

    "if I've done X by 8" is `check: chore_completions`,
    `check_query: 'name:"X" is:today'`, `check_expect: found` - fire only when
    the completion IS there. "if I still haven't" is the same with `missing`.

    "if I'm not back by 12:50" is `check_place: home`, `check_expect: away`.
    A sentence that says "if I'm not home" is a CHECK, not a hedge - setting
    the time half and leaving the condition out is a different instruction from
    the one they gave.

    Without a check this is just a delayed invocation, which is fine and is
    what a plain "fire X at 8" means.

    A vow that fails its check announces nothing, but leaves a small receipt
    saying what it looked at, so a check that's quietly wrong is visible.
  TXT
  feature:     :arcana,
  args:        {
    scope:        { type: :string, required: true,  description: "Attunement scope to fire, exactly as they or the attunement guide gave it" },
    data:         { type: :string, required: false, description: "Extra key:value data, or a JSON object" },
    at:           { type: :string, required: true,  description: "When to fire (ISO datetime)" },
    check:        { type: :enum,   required: false, values: ScheduleCondition.sets, description: "Records to search before firing" },
    check_query:  { type: :string, required: false, description: "Search that decides it. QUOTE any value with a space." },
    check_spell:  { type: :string, required: false, description: "Sigil to ask instead of searching. Must only read/report." },
    check_place:  { type: :string, required: false, description: "Check where they are instead. A place name, or home." },
    check_expect: { type: :enum,   required: false, values: %i[found missing truthy falsy at away], description: "found/missing for a search, truthy/falsy for a sigil, at/away for a place" },
  },
  auto:        true,
  confirm:     ->(payload, ctx) {
    # An attunement reads `scope:rest` as a scope plus a filter, and that's how
    # people say one out loud too - "fire villager:car:charged" is one string,
    # not two arguments. Splitting here means the talent accepts what they said
    # verbatim instead of asking the model to take it apart first.
    scope, embedded = payload[:scope].to_s.strip.split(":", 2)
    raise "a vow needs a scope to invoke" if scope.blank?

    data = {}
    data = data.merge(::Tokenizing::InvokeData.parse(embedded, as: ctx.user)) if embedded.present?
    data = data.merge(::Tokenizing::InvokeData.parse(payload[:data], as: ctx.user)) if payload[:data].present?

    fire_at = ctx.resolve_time(payload[:at])
    raise "couldn't work out when to fire that" if fire_at.nil?
    raise "that time has already passed" if fire_at < Time.current

    checks = payload.values_at(:check, :check_spell, :check_place).count(&:present?)
    raise "a check is a search, a sigil or a place - not more than one" if checks > 1

    condition = ScheduleCondition.normalize({
      kind:   (:location if payload[:check_place].present?),
      find:   payload[:check],
      query:  payload[:check_query],
      spell:  payload[:check_spell],
      place:  payload[:check_place],
      expect: payload[:check_expect],
    })
    # Validated on the way in, same as schedule_reminder: a search that won't
    # run, or a sigil name that resolves to nothing, is an authoring mistake, and
    # the moment to catch one is while the person is still here. An `arcana` check
    # is resolved but NOT run - asking a sigil isn't free, and one scheduled
    # for next week shouldn't fire today to prove it can.
    #
    # A `location` check resolves the PLACE and stops there, for the same reason
    # in the other direction: running it needs a position the phone may not have
    # reported yet, and "we don't know where you are right now" is no reason to
    # refuse to schedule something for 12:50. A place that resolves to nothing
    # IS an authoring mistake and is caught here.
    if condition && condition[:kind] == :arcana
      ScheduleCondition.resolve_spell(condition[:spell], ctx.user)
    elsif condition && condition[:kind] == :location
      ScheduleCondition.validate_place!(condition, ctx.user)
    elsif condition
      ScheduleCondition.met?(condition, user: ctx.user)
    end

    when_str = Familiar::Clock.day_at(fire_at, zone: ctx.user.timezone)
    summary  = "Fire `#{scope}` #{when_str}?"
    summary += " (#{data.map { |k, v| "#{k}: #{v}" }.join(", ")})" if data.any?
    summary  = "#{summary.chomp("?")}, #{ScheduleCondition.describe(condition)}?" if condition

    {
      summary:  summary,
      resolved: {
        scope:       scope,
        invoke_data: data,
        fire_at_iso: fire_at.iso8601,
        condition:   condition,
      }.compact,
    }
  },
  label:       ->(payload, ctx) {
    fire_at = (Time.zone.parse(payload[:fire_at_iso].to_s) rescue nil)
    subs = [fire_at ? Familiar::Clock.day_at(fire_at, zone: ctx.user.timezone) : payload[:at].to_s]
    subs << ScheduleCondition.describe(payload[:condition])
    { title: payload[:scope].to_s, sub: subs.compact_blank.join("\n").presence }
  },
  execute:     ->(payload, ctx) {
    # Through Arcana::Vows rather than Vow.create!, because the
    # row is only half of it - add_job is what puts a runner on the clock.
    #
    # `auth: :familiar` with the person's own id is the on-behalf-of trail. Each
    # attuned spell still runs as ITS OWN owner, exactly as it would if the
    # invocation came from anywhere else, which is why nothing here needs to
    # check whether Familiar can reach the thing that's attuned.
    vow = ::Arcana::Vows.add_vow(
      ctx.user,
      Time.zone.parse(payload[:fire_at_iso].to_s),
      payload[:scope].to_s,
      (payload[:invoke_data] || {}).transform_keys(&:to_s),
      auth:      :familiar,
      auth_id:   ctx.user.id,
      condition: payload[:condition],
    )
    raise "couldn't make that vow" if vow.nil?

    {
      vow_id:    vow.id,
      scope:     vow.invoke,
      fire_at:   vow.execute_at.iso8601,
      condition: ScheduleCondition.describe(vow.condition),
    }.compact
  },
  receipt:     ->(result, ctx) {
    fire_at = (Time.zone.parse(result[:fire_at].to_s) rescue nil)
    line    = "#{ctx.familiar_name} will fire `#{result[:scope]}` #{ctx.friendly_future(fire_at)}"
    result[:condition].present? ? "#{line}, #{result[:condition]}" : line
  },
)

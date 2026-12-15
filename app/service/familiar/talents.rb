require "shellwords"

# Familiar talent registry. Every file under app/service/familiar/talents/ registers
# a talent with `Familiar::Talents.register(...)`. The registry is the single
# source of truth for what Familiar can propose — the persona's system prompt
# is generated from it each turn so a new talent file is immediately usable.
#
# Each talent declares:
#   name        — symbol
#   summary     — one or two lines saying WHEN to reach for it. This is all the
#                 model sees of an indexed talent until it loads it (see
#                 Familiar::TalentIndex), so it has to tell the talent apart from the
#                 neighbor it gets confused with.
#   description — plain-english, the full instructions: what loading delivers
#   roster      — optional proc(user) → names: the person's own things this talent
#                 reaches (their automations), listed after the summary and the
#                 description so a request naming one finds the talent unopened
#   always      — optional; offered in full on every turn instead of indexed
#   args        — arg schema (validated before proposal creation)
#   confirm     — proc(payload, ctx) → { summary:, resolved: } — resolves fuzzy refs
#   label       — proc(payload, ctx) → per-row string, ONLY relevant details
#   execute     — one of:
#                   ->(payload, ctx) { ... }                            (Ruby-backed)
#                   { bash: "cmd {{arg}}", timeout: 20 }               (Bash-backed)
#                   { invoke_scope: { scope: :sym, data: ->(p) {...} }} (Arcana-backed)
#   receipt     — proc(result, ctx) → human message after execution
#   merge_key   — optional proc(payload) → identity; matching keys collapse to one row
#   merge_label — optional proc(payload, count) → row label when count > 1
module Familiar
  module Talents
    module_function

    COUNT_ARG = :count

    # Long enough to name the job and the neighbor it isn't; short enough that
    # eighty of them stay a few thousand tokens.
    SUMMARY_MAX = 240

    # How long after a reminder fires it can still be snoozed by name (see
    # move_reminder). Long enough to cover "remind me about this after dinner"
    # answered a couple of hours later, short enough that a word shared with
    # yesterday's reminder doesn't drag the wrong one back from the dead.
    SNOOZE_WINDOW = 6.hours

    # Marks a call as a WAIT: it runs now, but whatever the model asked for
    # after it is held until the wait finishes on its own (see
    # Familiar::ProposalBuilder's :timer step). Only set_timer declares the arg.
    # "Start my printer, wait a minute, then preheat it" is a real sequence, and
    # without a gate in the middle the third step fires alongside the first.
    WAIT_ARG = :then_continue

    # Talents that change the world the instant they run and carry NO notion of
    # when. That second half is what makes the list safe to key anything off: a
    # talent with its own time argument is one where "at 3" is an ARGUMENT rather
    # than a deferral, so `log_event`, `complete_chore`, `add_agenda_item` and
    # the edit talents are deliberately absent — backdating a water to 3pm is a
    # legitimate call on a sentence that names a time.
    #
    # Read in two places, which is the point of it being one list:
    # `function_schema` appends IMMEDIATE_NOTE to each of these descriptions,
    # and Familiar::Oracle::Turn holds one back when the request named a time.
    #
    # The two inventory entries are here for the same reason as the two list
    # ones: neither carries a time argument anywhere, so "put the tent in the
    # tote when I get home" is a request to file it LATER, and filing it now
    # tells the inventory the tent is somewhere it isn't yet.
    IMMEDIATE_ACTION_TALENTS = %i[
      cast_spell
      cast_sigil
      invoke_spell
      run_ritual
      mac_command
      print_again
      add_list_item
      remove_list_item
      add_inventory_item
      remove_inventory_item
      add_builder_item
      remove_builder_item
    ].freeze

    # When one of those talents is for LATER: the delay or the clock time rides
    # on the call itself. Every IMMEDIATE_ACTION_TALENTS schema carries them, and
    # Familiar::Oracle::Turn takes them off before anything resolves - the talent never
    # sees them, and a pass-through talent would otherwise hand them to an Arcana
    # function as arguments.
    #
    # One call instead of two is the point. Putting a thing off used to take a
    # wait or a schedule AND the action, in the right order, and the order was
    # the part that kept going wrong.
    RUN_IN_ARG  = :run_in_minutes
    RUN_AT_ARG  = :run_at
    TIMING_ARGS = [RUN_IN_ARG, RUN_AT_ARG].freeze

    # The one lesson none of their own descriptions can carry on its own,
    # because every example in one is immediate and most never mention time at
    # all.
    IMMEDIATE_NOTE = "This happens the MOMENT you call it, unless you give it `run_in_minutes` or " \
                     "`run_at` - then it waits and happens on its own at that time. A time in the " \
                     "request says WHEN to act and is never part of what to do: \"turn the TV off in " \
                     "30\" is this call with run_in_minutes: 30, and \"at 11pm\" is run_at. " \
                     "Either one runs it ONCE, on that one occasion. Never do it now as a " \
                     "consolation, and never say it's set up when it isn't.".freeze

    # Familiar USED to carry its spoken words on the tool call, to save the second
    # round trip. That's gone: the model now stays quiet on the call, we resolve
    # the talent, and it speaks on the follow-up with the outcome in hand. Writing
    # the words before knowing whether the chore even matched was the mechanism
    # behind "counted that" for a chore that resolved to nothing.
    #
    # The constant survives only to strip a stray `reply` key: `cast_sigil`
    # is a freeform pass-through, so an undeclared key there would be forwarded
    # to a sigil as an argument.
    REPLY_ARG = :reply

    # Lazy loader guards against Rails dev-mode module reload wiping
    # the in-memory registry hash. Zeitwerk clears Familiar::Talents when
    # any file it depends on changes; @registry starts empty on the
    # next reference, and the boot-time initializer isn't going to
    # re-fire. Loading here means the registry is always populated by
    # the time anyone queries it. Idempotent - re-loading talent files
    # just re-registers the same entries into the hash.
    def registry
      @registry ||= {}
      load_talent_files! if @registry.empty? && !@loading_talents
      @registry
    end

    def load_talent_files!
      @loading_talents = true
      Rails.root.glob("app/service/familiar/talents/*.rb").each { |f| load f }
    ensure
      @loading_talents = false
    end

    def register(name:, summary:, description:, args:, confirm:, label:, execute:, receipt: nil, guard: nil, hint: nil, merge_key: nil, merge_label: nil, passthrough_args: false, auto: false, level: nil, form: nil, supersedes: false, ritual_step: true, answers: false, acts: false, speaks: false, feature: Familiar::Features::CORE, gated_values: {}, always: false, roster: nil, hearth: false, internal: false)
      # Confidence level governs how a proposal is presented (see
      # Familiar::ProposalBuilder):
      #   1 — highest confidence (reminders, car/house/light commands): fires
      #       immediately, no checkbox, just an "activity" receipt chip. Same as
      #       the legacy `auto: true`.
      #   2 — high confidence WITH dispel (list add/remove, chore complete, event
      #       log): fires immediately AND shows a PRE-CHECKED row; unchecking it
      #       reverts the action. The row can be unchecked when the call
      #       changed something a dispel can put back (see Dispel), or, for a model
      #       not on its allowlist yet, returned a `revert:` descriptor.
      #   3 — medium confidence (default): a plain pending checkbox the person
      #       must tap to run.
      resolved_level = (level || (auto ? 1 : 3)).to_i
      # Settling inside the turn means there is no row to tap, so anything but
      # level 1 is a contradiction — a checkbox asking permission to look
      # something up.
      raise ArgumentError, "answers: only makes sense on a level-1 talent" if answers && resolved_level != 1
      # A typo here is silent and widening - anything truthy that isn't
      # `:pending` retires executed rows as well.
      unless [true, false, nil, :pending].include?(supersedes)
        raise ArgumentError, "supersedes: must be true, false or :pending"
      end
      # ...and for the same reason there's nothing for ProposalBuilder to chip:
      # the talent has already run and reported by the time the reply exists. One
      # that still wants a receipt posts its own (see Familiar::ActivityChip).
      raise ArgumentError, "receipt: is required unless the talent answers in-turn" if receipt.nil? && !answers
      # The index line is the only thing that gets an unloaded talent chosen, so a
      # blank one is a talent nobody can reach, and a long one is a description
      # that has crept back into the index everyone pays for on every call.
      if summary.to_s.strip.empty? || summary.to_s.length > SUMMARY_MAX
        raise ArgumentError, "summary: is required, at most #{SUMMARY_MAX} characters"
      end

      spec = {
        name:             name.to_sym,
        summary:          summary.to_s.strip.gsub(/\s+/, " "),
        description:      description.to_s,
        # Offered in full every turn, skipping the index. For the handful of
        # everyday actions where a load round would cost more than the schema.
        always:           always == true,
        # Only offered on a hearth's own chat (Familiar::HearthAdmin), and offered in
        # full there: a hearth's thread is about setting the hearth up.
        hearth:           hearth == true,
        # Still runs when a stored row names it - a ritual step, a scheduled
        # call, a lookout - but is never offered: another talent is how the model
        # reaches it now.
        internal:         internal == true,
        roster:           roster,
        args:             normalize_args(args),
        confirm:          confirm,
        label:            label,
        execute:          validate_executor!(execute),
        receipt:          receipt,
        # The line under a pending row, ABOVE the checkbox's own meaning. One
        # slot, `{ tap:, done: }`, and the client renders it through the inline
        # markdown pass - so this is the only place on a row where a LINK is
        # possible. `sublabel` is set with textContent and always will be: it
        # carries a person's own words, which must never be read as markup.
        #
        # For the shape it was added for: a row proposing to file a beat off an
        # email, offering the email. Deciding whether a rejection really is one
        # means reading the mail, and without this the only way there was to
        # leave the thread and go looking for it.
        hint:             hint,
        merge_key:        merge_key || ->(_payload) { "#{name}:#{SecureRandom.uuid}" },
        merge_label:      merge_label,
        level:            resolved_level,
        # Level 1 talents run WITHOUT a confirmation checkbox: the marker executes
        # immediately and drops a distinct "activity" receipt chip instead of a
        # pending checklist row.
        auto:             resolved_level == 1,
        # Talents whose real arg set is dynamic (e.g. cast_sigil, whose
        # params vary per target spell) declare only `name` in :args and set
        # this so validate_payload keeps every OTHER k=v the marker carried
        # instead of dropping the undeclared ones on the floor.
        passthrough_args: passthrough_args,
        # This talent posts a WHOLE MESSAGE of its own. Familiar::Rituals.run!
        # normally opens with a line in the pet's voice saying which ritual is
        # going ("*squish* **Today**, going now."), which is right over a set of
        # checklist rows and wrong over a message that opens with its own
        # greeting - the briefing's first line is the one thing its prompt works
        # hardest to get right, and an announcement above it lands on top of
        # exactly that.
        speaks:           speaks,
        # Renders as an editable FORM in the thread instead of a checkbox row
        # (see Familiar::FormAction). `{ arg:, fields:, title:, submit:, actions: }`
        # — the collected values land on the payload under `arg`, and `fields`
        # doubles as the resolver, raising when the thing being edited is gone.
        #
        # `actions:` are the OTHER buttons in the footer, each running a talent of
        # its own against the payload the form was posted with rather than
        # against the fields: `{ key:, label:, style:, talent:, payload: }`. A
        # summons's Skip is one. They render left of the submit, and `submit:
        # false` drops the submit entirely for a form that is only its buttons —
        # a yes/no, or one per option.
        form:             validate_form!(form, resolved_level),
        # Whether a LATER call with the same merge_key replaces an earlier one
        # instead of adding to it (see Familiar::Supersede). True only where the
        # target holds one state: an item is on a list once, a summons has one
        # answer. Water drunk twice is two completions, so complete_chore and
        # log_event stay false even though they merge inside a single turn.
        #
        # `:pending` is the narrower kind, and the difference is what the key
        # NAMES. `true` reaches an executed row because its key names the record
        # the replacement has just rewritten, so the old row's dispel would delete
        # the new one's work. Where the key names a QUESTION instead, each call
        # writes a record of its own and the first one's survives: retiring that
        # row would take away the untick that is the only way back. Only the
        # untapped ask is retired there. See Familiar::Supersede::PENDING_ONLY.
        #
        # Kept as the value rather than coerced to a boolean, so `&&` is wrong
        # here: `:pending && true` is `true`, which would silently widen it.
        supersedes:       (merge_key.nil? ? false : supersedes),
        # Whether this call still means the same thing replayed weeks later
        # inside a Ritual. False where an argument names a specific row
        # the person pointed at in the moment — a summons id, an idea id, "the
        # last completion". Those resolve to something different or to nothing
        # at all on the next run, so they're kept out of rituals entirely
        # rather than failing quietly halfway through one.
        # `!answers` covers the lookups: a saved ritual that runs a search does
        # nothing on replay. An ACTING answering talent is a different thing - it
        # does real work and belongs in a ritual like any other level-1 call -
        # so it stays eligible and opts out by saying so, the way anything else
        # would. Without the `acts` clause, adding `answers: true` to
        # cast_sigil would have quietly dropped every ritual step that
        # fires a house command.
        ritual_step:      ritual_step && (!answers || acts),
        # A talent that reports back to the MODEL, during the turn: it runs while
        # the model is still deciding, and what it returns becomes the tool
        # output, so the reply gets written holding the outcome (see
        # Familiar::Oracle::Turn.answer_output).
        #
        # Lookups need this because they have nothing else to give. They used to
        # be ordinary level-1 talents that executed after the reply and fed their
        # findings into a SECOND turn, so on the turn that mattered the model
        # held "Ran immediately. Speak about it as done." and no data — and it
        # did what anyone would with that and made the result up - answering
        # "No print record for that either" and then, four seconds later,
        # "Found it."
        #
        # An ACTION needs it when the model has to react to how the action went
        # rather than merely report it — print_again hands the printer the name
        # it was given, and a name the printer rejects has to come back in time
        # for the model to go find the right one.
        answers:          answers,
        # An answering talent that also CHANGES something. Most don't - they read.
        #
        # This exists for the false-claim retraction, which asks "did anything
        # actually run?" and only ever knew how to answer from ProposalBuilder.
        # An answering talent never reaches ProposalBuilder, so without this a
        # correct "Fan's on low now." after a real call reads as unbacked and
        # gets replaced by the fallback. It has to stay OFF for the lookups: a
        # search that happens to report "you logged three waters" must not
        # license a claim that anything was logged.
        acts:             acts && answers,
        # Enum values that only exist when the person has a given feature, as
        # `{ arg_name => { value => feature } }`. A talent can be core while some
        # of its options aren't: remind_when watching for an arrival is
        # everyone's, but watching for a CHORE completion would tell someone
        # without chores when other people in the household finished theirs.
        gated_values:     gated_values,
        # Which part of the app this talent belongs to (see Familiar::Features). A
        # person who doesn't have that feature is never shown the talent, and
        # can't run it if the model asks for it anyway. `core` is the default
        # and can't be switched off.
        feature:          feature.to_sym,
        # Asked AFTER confirm, on the model's own turn only, and raising is how
        # it says no. `confirm` cannot carry this: it is a RESOLVER, and it is
        # called in three roles - resolving a live call, checking a ritual step
        # still points at something, and validating one at save. Only the first
        # of those is a request to DO the thing, so a "you already did this"
        # answer inside confirm refuses to save a ritual for a chore the person
        # just finished. A replayed ritual is deliberate and never asks.
        guard:            guard,
      }
      registry[name.to_sym] = spec
    end

    # A talent whose proposal is a form the person fills in.
    def form?(talent)
      talent.is_a?(Hash) && talent[:form].present?
    end

    # Offered in full on every turn rather than through the index.
    # The roster as a line for the model: "Theirs: HASS TV, Whisper Sound."
    # Sorted, so the same set reads the same on every turn. Nil when the talent
    # has none, there's no person to ask about, or they have nothing on it.
    def roster_line(talent, user)
      return nil if talent[:roster].nil? || user.nil?

      names = Array(talent[:roster].call(user)).map { |n| n.to_s.strip }.compact_blank.uniq.sort
      "Theirs: #{names.join(", ")}." if names.any?
    rescue StandardError => e
      Familiar::Errors.report(section: "talents.roster.#{talent[:name]}", exception: e, user: user)
      nil
    end

    # Words a spell uses about itself when it only reads. Only a spell that
    # says so may answer a question - one that opens, sets or starts something
    # does that instead of reporting.
    SPELL_READS_RX = /\b(?:check|checks|report|reports|reporting|state|status|read|reads|sensor|whether)\b/i

    # Their sigils and their other spells, by name, the same rows `sigils` and
    # `attuned_spells` list in the context.
    def sigil_names(user)
      user.accessible_spells.familiar_visible.sigils.limit(80).pluck(:name)
    end

    def attuned_spell_names(user)
      rows = user.accessible_spells.familiar_visible.where.not(attunement: [nil, ""]).limit(60)
      rows.pluck(:name, :attunement).reject { |_, attunement| sigil_attunement?(attunement) }.map(&:first)
    end

    # Whether an attunement is a sigil's call shape, `sigil(...)`, rather than
    # a scope to invoke.
    def sigil_attunement?(attunement)
      attunement.to_s.match?(/(^|\s)sigil\(/i)
    end

    def always?(talent)
      talent.is_a?(Hash) && (talent[:always] == true || talent[:hearth] == true)
    end

    def hearth?(talent)
      talent.is_a?(Hash) && talent[:hearth] == true
    end

    def internal?(talent)
      talent.is_a?(Hash) && talent[:internal] == true
    end

    # A talent that settles inside the turn and reports back to the model.
    def answers?(talent)
      talent.is_a?(Hash) && talent[:answers].present?
    end

    # ...and changed something while it was in there.
    def acts?(talent)
      talent.is_a?(Hash) && talent[:acts].present?
    end

    # Safe to save into a Ritual and replay later.
    def ritual_step?(talent)
      talent.is_a?(Hash) && talent[:ritual_step] != false
    end

    def speaks?(talent)
      talent.is_a?(Hash) && talent[:speaks] == true
    end

    # A talent where asking again means correcting, not repeating.
    def supersedes?(talent)
      talent.is_a?(Hash) && talent[:supersedes].present?
    end

    # Is THIS call a wait the rest of the turn has to line up behind?
    def waits?(talent, payload)
      return false unless talent.is_a?(Hash) && talent[:args].key?(WAIT_ARG)

      (payload || {})[WAIT_ARG].present?
    end

    # Marks a call as a question put to SOMEONE ELSE that the rest of the
    # sequence waits on. Same idea as WAIT_ARG, but the thing being waited for
    # is a person rather than a clock, so it can take days or never arrive at
    # all — which is why it gets its own step kind rather than reusing :timer.
    AWAIT_ARG = :await_reply

    # Marks a scheduling call as holding the REST of the reply: the calls made
    # after it are what it runs when it fires, rather than happening now. Not
    # WAIT_ARG, because that one makes ProposalBuilder treat the call as a
    # countdown gate, and a reminder or a lookout is a different thing to wait on
    # - it keeps what it holds on its own row, for as long as it takes.
    HOLD_ARG = :then_run_rest

    def holds_rest?(talent, payload)
      return false unless talent.is_a?(Hash) && talent[:args].key?(HOLD_ARG)

      ActiveModel::Type::Boolean.new.cast((payload || {})[HOLD_ARG]).present?
    end

    def awaits_reply?(talent, payload)
      return false unless talent.is_a?(Hash) && talent[:args].key?(AWAIT_ARG)

      (payload || {})[AWAIT_ARG].present?
    end

    def all
      registry.values.sort_by { |t| t[:name].to_s }
    end

    def [](name)
      registry[name.to_sym]
    end

    def known?(name)
      registry.key?(name.to_sym)
    end

    # ---- OpenAI function-calling schemas -----------------------------------
    #
    # The Responses API takes function tools FLAT — `type`, `name`,
    # `description`, `parameters`, `strict` all at the top level. (Chat
    # Completions nests them under a `function` key; that shape 400s here.)
    #
    # Strict mode demands `additionalProperties: false` and EVERY property
    # listed in `required`, so an arg that's optional to US is expressed as a
    # nullable union rather than being left out of `required`. That's safe
    # because validate_payload already treats nil as absent and applies
    # `default:` — while still rejecting a null on an arg we marked required.
    JSON_TYPES = {
      string:       :string,
      integer:      :integer,
      enum:         :string,
      boolean:      :boolean,
      iso_time:     :string,
      duration_min: :integer,
      object:       :object,
    }.freeze

    # The bare JSON type loses information the registry type carried, so hand
    # the model the format expectation in prose instead.
    # Asking for "an offset" invited the model to do the UTC arithmetic itself,
    # and it got the sign backwards: 4:45 PM at UTC-6 went out as 10:45Z, which
    # is 4:45 AM. Its own reply said "4:45 PM". So don't ask for a conversion at
    # all — the wall clock is what it already knows, and the parser applies the
    # person's zone (see cast_value's parse_iso).
    TYPE_HINTS = {
      iso_time:     "ISO8601 in the person's LOCAL wall-clock time, 24-hour, with no offset. " \
                    "Never convert to UTC and never write a Z",
      duration_min: "Whole minutes",
    }.freeze

    # `user:` drops talents belonging to a feature this person doesn't have. Not
    # offering the schema at all is the real enforcement: the model can't reach
    # for what it was never shown, so there's no refusal to write and no tokens
    # spent describing a capability that isn't there.
    # A Today briefing turn is offered no talents AT ALL, and that is decided in
    # Familiar::Oracle::Turn#tools rather than here. This used to withhold
    # `today_briefing` by name - it posts a whole message of its own, so calling
    # it on the turn that IS the briefing delivered a second one, whose turn saw
    # the same seed and the same talent and called it again; in dev that ran at a
    # turn every four seconds until it was killed. That reasoning turned out to
    # cover every talent on the registry, not one of them, so the list went away
    # rather than growing.
    def function_schemas(user: nil, conversation: nil)
      offered(user: user, conversation: conversation).map { |talent| function_schema(talent, user: user) }
    end

    # A hearth talent only on a hearth's own thread; everything else wherever the
    # person holds its feature.
    def offered(user: nil, conversation: nil)
      talents = all.reject { |talent| internal?(talent) || (hearth?(talent) && !conversation&.hearth?) }
      user ? talents.select { |talent| Familiar::Features.allows_talent?(user, talent) } : talents
    end

    def function_schema(talent, user: nil)
      properties = {}
      talent[:args].each { |key, spec| properties[key] = json_property(gate_values(talent, key, spec, user)) }
      # `count` is a registry-wide convention rather than a declared arg (see
      # validate_payload). Only advertise it on talents defining merge_label,
      # since that proc exists precisely to render a collapsed "5x Drink
      # Water" row — the other talents have no repeat semantics.
      properties[COUNT_ARG] = count_property if talent[:merge_label]
      timing_properties.each { |key, prop| properties[key] = prop } if IMMEDIATE_ACTION_TALENTS.include?(talent[:name])
      # Pass-through talents (cast_sigil) carry args that vary per target
      # spell, so they take one freeform object instead of a fixed schema.
      # A freeform object can't satisfy strict mode, hence `strict: false`.
      properties[:args] = passthrough_property if talent[:passthrough_args]

      {
        type:        :function,
        name:        talent[:name],
        description: [described(talent), roster_line(talent, user)].compact.join(" "),
        strict:      strict?(talent),
        parameters:  {
          type:                 :object,
          properties:           properties,
          required:             properties.keys,
          additionalProperties: false,
        },
      }
    end

    # Appended rather than written into each talent's own prose, so a talent added
    # to IMMEDIATE_ACTION_TALENTS is told about time by the act of being listed
    # there, the same way it gains `run_in_minutes` / `run_at`.
    def described(talent)
      text = talent[:description].strip.gsub(/\s+/, " ")
      return text unless IMMEDIATE_ACTION_TALENTS.include?(talent[:name])

      "#{text} #{IMMEDIATE_NOTE}"
    end

    # Inverse of the passthrough schema: fold the nested `args` object back
    # into a flat payload so a talent's confirm/execute procs see exactly the
    # shape they saw under the old marker protocol. Called before
    # validate_payload, which then keeps the undeclared keys via
    # :passthrough_args.
    def normalize_function_arguments(talent, parsed)
      args = (parsed || {}).transform_keys(&:to_sym)
      # Defensive since `reply` left the schema: a pass-through talent keeps every
      # undeclared key, so a stray one would be handed to a sigil as an
      # argument.
      args.delete(REPLY_ARG)
      # Read by Familiar::Oracle::Turn before this, and never the talent's business.
      TIMING_ARGS.each { |key| args.delete(key) }
      return args unless talent[:passthrough_args]

      nested = args.delete(:args)
      return args unless nested.is_a?(Hash)

      nested.transform_keys(&:to_sym).merge(args)
    end

    # Substitutes {{key}} placeholders with shell-escaped payload values.
    # This is the ONLY layer that turns a payload into shell text — no other
    # caller may hand-format bash commands from talent payloads.
    def bash_template(template, payload)
      template.gsub(/\{\{(\w+)\}\}/) { |_| Shellwords.escape(payload[Regexp.last_match(1).to_sym].to_s) }
    end

    # Runs a talent's executor once. Multi-run (count > 1) is the caller's job
    # so partial-failure state stays visible at the row level.
    #
    # Every call that changes something is recorded as a FamiliarActivity, and
    # the outcome carries its id so a checklist row can name the calls it made.
    # Each call is its own interaction, nested under whatever message or
    # press led to it, so `dispel` takes back one thing Familiar did rather than a
    # whole turn's worth.
    def dispatch(talent, payload, ctx)
      label = interaction_label(talent, payload, ctx)
      ::Interaction.start(ctx&.user, source: :familiar, label: label) { |interaction|
        outcome = run_executor(talent, payload, ctx)
        ::Dispel::Descriptors.record(interaction, outcome[:data]) if outcome[:ok]
        activity = FamiliarActivity.record!(talent, payload, ctx, outcome)
        outcome = outcome.merge(dispellable: interaction&.reversible? || false)
        activity ? outcome.merge(activity_id: activity.id) : outcome
      }
    end

    # "log Shower", "complete Dishes": the verb the talent is named for, then
    # what its own label calls the thing.
    def interaction_label(talent, payload, ctx)
      labelled = talent[:label].call(payload, ctx) if talent[:label].respond_to?(:call)
      title = labelled.to_h[:title].to_s.squish
      verb = talent[:name].to_s.split("_").first
      return talent[:name].to_s.tr("_", " ") if title.blank?
      return title if title.downcase.start_with?(verb)

      "#{verb} #{title}"
    rescue StandardError
      talent[:name].to_s.tr("_", " ")
    end

    def run_executor(talent, payload, ctx)
      exec = talent[:execute]
      if exec.respond_to?(:call)
        { ok: true, data: exec.call(payload, ctx) }
      elsif exec.is_a?(Hash) && exec[:bash]
        run_bash(exec, payload)
      elsif exec.is_a?(Hash) && exec[:invoke_scope]
        run_arcana(exec[:invoke_scope], payload, ctx)
      else
        { ok: false, error: "unknown executor shape" }
      end
    rescue StandardError => e
      { ok: false, error: "#{e.class}: #{e.message}" }
    end

    # Validate a payload hash against a talent's arg schema. Returns
    # [normalized_payload, errors]. Errors non-empty → discard the marker.
    # `zone` is the person's wall clock, and it only matters for :iso_time args
    # — pass it whenever there's a user in scope. Without it a naive ISO string
    # is read as UTC, which is a silent several-hour shift on every time the
    # model writes without an offset. Optional so the validator stays callable
    # from places that are only checking an arg's SHAPE (ritual validation).
    def validate_payload(talent, raw_payload, zone: nil)
      normalized = {}
      errors     = []
      raw_payload = (raw_payload || {}).transform_keys(&:to_sym)

      talent[:args].each do |key, spec|
        value = raw_payload[key]
        if blank_arg?(value)
          if spec[:required]
            errors << "missing required arg :#{key}"
          elsif spec.key?(:default)
            normalized[key] = spec[:default]
          end
          next
        end

        cast = cast_value(value, spec[:type], zone: zone)
        if cast.nil?
          errors << "arg :#{key} could not be coerced to #{spec[:type]}"
          next
        end

        if spec[:type] == :enum && Array(spec[:values]).map(&:to_sym).exclude?(cast)
          errors << "arg :#{key} must be one of #{spec[:values]}"
          next
        end
        if spec[:range].is_a?(Range) && !spec[:range].cover?(cast)
          errors << "arg :#{key} out of range #{spec[:range]}"
          next
        end

        normalized[key] = cast
      end

      # `count` is a first-class convention — accept it even when the talent
      # didn't declare it (default 1).
      if raw_payload.key?(COUNT_ARG)
        count = raw_payload[COUNT_ARG].to_i
        normalized[COUNT_ARG] = count if count.positive?
      end

      # Pass-through talents (cast_sigil) keep every undeclared k=v as a
      # raw string — the downstream sigil coerces per its signature.
      # Preserve marker order so positional Keyword.Item() reads line up.
      if talent[:passthrough_args]
        declared = talent[:args].keys
        raw_payload.each do |k, v|
          next if declared.include?(k) || k == COUNT_ARG
          next if v.nil? || v.to_s.empty?

          normalized[k] = v
        end
      end

      [normalized, errors]
    end

    class << self
      private

      # Absent, as far as arg validation is concerned. Nil and "" always
      # counted; an empty Hash has to as well, or a required object arg the
      # model sent as `{}` reads as supplied and sails past `required`.
      def blank_arg?(value)
        return true if value.nil?
        return value.empty? if value.respond_to?(:empty?)

        false
      end

      # One JSON Schema property from one registry arg spec. Optional args
      # become a nullable union so strict mode can still list them all in
      # `required`; the model passes null to mean "not supplied".
      # Strict mode demands a closed schema, which an open-ended object can't
      # be. Same concession pass-through talents already make, and for the same
      # reason: some args are a bag of keys we don't know until we look at what
      # they're for (a summons's own question texts, a sigil signature's params).
      def strict?(talent)
        return false if talent[:passthrough_args]

        talent[:args].values.none? { |spec| spec[:type] == :object }
      end

      # Trims an enum down to the values this person can actually use. Returns
      # the spec untouched for everyone else, which is nearly every call.
      #
      # `dig` rather than `[]` because Familiar::SideEffects hand-builds a bare
      # `{ name:, description:, args: }` hash and calls straight in here, so a
      # registry key it never heard of has to read as absent, not blow up.
      def gate_values(talent, key, spec, user)
        gates = talent[:gated_values]&.dig(key)
        return spec if user.nil? || gates.blank?

        allowed = Array(spec[:values]).select { |v| Familiar::Features.enabled?(user, gates[v.to_sym]) }
        spec.merge(values: allowed)
      end

      def json_property(spec)
        base = JSON_TYPES[spec[:type]] || :string
        prop = { type: spec[:required] ? base : [base, :null] }
        prop[:additionalProperties] = true if base == :object

        if spec[:type] == :enum
          values = Array(spec[:values])
          # A nullable enum has to admit null in the enum list too, or strict
          # mode rejects the null the model is otherwise obliged to send.
          prop[:enum] = spec[:required] ? values : values + [nil]
        end

        desc = [
          spec[:description].presence,
          TYPE_HINTS[spec[:type]],
          spec.key?(:default) ? "Defaults to #{spec[:default]} when null" : nil,
        ].compact.join(". ")
        prop[:description] = desc if desc.present?
        prop
      end

      def timing_properties
        {
          RUN_IN_ARG => {
            type:        [:integer, :null],
            description: "Only when they said to do it after a delay (\"in 30\", \"in an hour\"): the " \
                         "minutes from now. Null to do it now",
          },
          RUN_AT_ARG => {
            type:        [:string, :null],
            description: "Only when they named a clock time (\"at 11pm\"): when to do it. " \
                         "#{TYPE_HINTS[:iso_time]}. Null to do it now",
          },
        }
      end

      def count_property
        {
          type:        [:integer, :null],
          description: "How many times this repeats. Null or 1 for a single occurrence",
        }
      end

      def passthrough_property
        {
          type:                 :object,
          description:          "Function arguments as key/value pairs, keys in lowercase_snake_case " \
                                "of the signature arg names, in signature order",
          additionalProperties: true,
        }
      end

      def normalize_args(args)
        (args || {}).transform_keys(&:to_sym).transform_values { |v|
          v.transform_keys(&:to_sym)
        }
      end

      # A form exists to be reviewed and sent, so it only makes sense on a talent
      # that was already waiting on the person. Level 1 and 2 run on arrival —
      # there'd be nothing left to fill in.
      def validate_form!(form, level)
        return nil if form.nil?
        raise ArgumentError, "form: needs :arg and :fields" if form[:arg].blank? || !form[:fields].respond_to?(:call)
        raise ArgumentError, "form: only makes sense on a level-3 talent" unless level == 3

        Array(form[:actions]).each { |choice|
          if choice[:key].blank? || choice[:label].blank? || choice[:talent].blank?
            raise ArgumentError, "form action: needs :key, :label and :talent"
          end
          # "submit" names the button that sends the VALUES (see
          # Familiar::FormAction::SUBMIT_KEY, spelled out here so registration
          # doesn't depend on that constant being loaded yet). An alternate
          # taking that key would shadow it and the form could never be sent.
          raise ArgumentError, "form action: :submit is reserved" if choice[:key].to_s == "submit"
        }

        form
      end

      def validate_executor!(exec)
        return exec if exec.respond_to?(:call)
        return exec if exec.is_a?(Hash) && (exec[:bash].is_a?(String) || exec[:invoke_scope].is_a?(Hash))

        raise ArgumentError, "talent executor must be a proc, or a hash with :bash or :invoke_scope"
      end

      def cast_value(value, type, zone: nil)
        case type
        when :string       then value.to_s
        when :integer      then Integer(value.to_s, exception: false)
        when :enum         then value.to_s.to_sym
        when :boolean      then ActiveModel::Type::Boolean.new.cast(value)
        when :iso_time     then parse_iso(value.to_s, zone)
        when :duration_min then Integer(value.to_s, exception: false)
        when :object       then hashify(value)
        else value
        end
      end

      # An explicit offset is authoritative; without one the string is the
      # person's WALL CLOCK, not the server's. Time.zone is UTC app-wide, so a
      # bare "2026-08-03T16:45:00" parsed here was 10:45 AM on a UTC-6 calendar
      # — and the checklist row then displayed that shifted time, so the wrong
      # answer looked confirmed. Same rule as TalentContext#parse_in_zone, which
      # guards chore due dates; this guards every iso_time arg.
      def parse_iso(str, zone)
        return Time.zone.parse(str) if zone.nil? || str.match?(Familiar::TalentContext::HAS_OFFSET_RX)

        zone.parse(str)
      rescue ArgumentError
        nil
      end

      # An object arg arrives as a Hash from a parsed function call, but a model
      # that decides to be helpful sometimes sends the JSON as a string instead.
      # Keys stay as they came: they're the caller's own vocabulary (a summons's
      # question texts), not our symbols.
      def hashify(value)
        return value if value.is_a?(Hash)
        return nil unless value.is_a?(String)

        parsed = JSON.parse(value) rescue nil
        parsed.is_a?(Hash) ? parsed : nil
      end

      def run_bash(exec, payload)
        require "open3"

        cmd = bash_template(exec[:bash], payload)
        timeout = (exec[:timeout] || 30).to_i
        started = Time.current
        stdout, stderr, status = Timeout.timeout(timeout) {
          Open3.capture3("bash", "-lc", cmd)
        }
        {
          ok:    status.success?,
          data:  {
            stdout_tail: stdout.to_s.lines.last(20).join,
            stderr_tail: stderr.to_s.lines.last(20).join,
            exit_status: status.exitstatus,
            elapsed_ms:  ((Time.current - started) * 1000).round,
          },
          error: status.success? ? nil : "exit #{status.exitstatus}: #{stderr.to_s.lines.last}",
        }
      rescue Timeout::Error
        { ok: false, error: "timed out after #{exec[:timeout]}s" }
      end

      def run_arcana(spec, payload, ctx)
        scope = spec[:scope].to_sym
        data  = spec[:data].respond_to?(:call) ? spec[:data].call(payload) : {}
        ::Arcana.invoke(ctx.user, scope, data)
        { ok: true, data: { arcana_scope: scope, arcana_data: data } }
      end
    end
  end
end

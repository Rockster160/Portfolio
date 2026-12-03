require "shellwords"

# Buddy tool registry. Every file under app/service/buddy/tools/ registers
# a tool with `Buddy::Tools.register(...)`. The registry is the single
# source of truth for what Buddy can propose — the persona's system prompt
# is generated from it each turn so a new tool file is immediately usable.
#
# Each tool declares:
#   name        — symbol
#   summary     — one or two lines saying WHEN to reach for it. This is all the
#                 model sees of an indexed tool until it loads it (see
#                 Buddy::ToolIndex), so it has to tell the tool apart from the
#                 neighbor it gets confused with.
#   description — plain-english, the full instructions: what loading delivers
#   roster      — optional proc(user) → names: the person's own things this tool
#                 reaches (their automations), listed after the summary and the
#                 description so a request naming one finds the tool unopened
#   always      — optional; offered in full on every turn instead of indexed
#   args        — arg schema (validated before proposal creation)
#   confirm     — proc(payload, ctx) → { summary:, resolved: } — resolves fuzzy refs
#   label       — proc(payload, ctx) → per-row string, ONLY relevant details
#   execute     — one of:
#                   ->(payload, ctx) { ... }                            (Ruby-backed)
#                   { bash: "cmd {{arg}}", timeout: 20 }               (Bash-backed)
#                   { jil_trigger: { scope: :sym, data: ->(p) {...} }} (Jil-backed)
#   receipt     — proc(result, ctx) → human message after execution
#   merge_key   — optional proc(payload) → identity; matching keys collapse to one row
#   merge_label — optional proc(payload, count) → row label when count > 1
module Buddy
  module Tools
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
    # Buddy::ProposalBuilder's :timer step). Only set_timer declares the arg.
    # "Start my printer, wait a minute, then preheat it" is a real sequence, and
    # without a gate in the middle the third step fires alongside the first.
    WAIT_ARG = :then_continue

    # Tools that change the world the instant they run and carry NO notion of
    # when. That second half is what makes the list safe to key anything off: a
    # tool with its own time argument is one where "at 3" is an ARGUMENT rather
    # than a deferral, so `log_event`, `complete_chore`, `add_agenda_item` and
    # the edit tools are deliberately absent — backdating a water to 3pm is a
    # legitimate call on a sentence that names a time.
    #
    # Read in two places, which is the point of it being one list:
    # `function_schema` appends IMMEDIATE_NOTE to each of these descriptions,
    # and Buddy::GPT::Turn holds one back when the request named a time.
    #
    # The two inventory entries are here for the same reason as the two list
    # ones: neither carries a time argument anywhere, so "put the tent in the
    # tote when I get home" is a request to file it LATER, and filing it now
    # tells the inventory the tent is somewhere it isn't yet.
    IMMEDIATE_ACTION_TOOLS = %i[
      run_jil_task
      call_jil_function
      trigger_jil_task
      run_routine
      mac_command
      print_again
      add_list_item
      remove_list_item
      add_inventory_item
      remove_inventory_item
    ].freeze

    # When one of those tools is for LATER: the delay or the clock time rides
    # on the call itself. Every IMMEDIATE_ACTION_TOOLS schema carries them, and
    # Buddy::GPT::Turn takes them off before anything resolves - the tool never
    # sees them, and a pass-through tool would otherwise hand them to a Jil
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

    # Buddy USED to carry its spoken words on the tool call, to save the second
    # round trip. That's gone: the model now stays quiet on the call, we resolve
    # the tool, and it speaks on the follow-up with the outcome in hand. Writing
    # the words before knowing whether the chore even matched was the mechanism
    # behind "counted that" for a chore that resolved to nothing.
    #
    # The constant survives only to strip a stray `reply` key: `call_jil_function`
    # is a freeform pass-through, so an undeclared key there would be forwarded
    # to a Jil function as an argument.
    REPLY_ARG = :reply

    # Lazy loader guards against Rails dev-mode module reload wiping
    # the in-memory registry hash. Zeitwerk clears Buddy::Tools when
    # any file it depends on changes; @registry starts empty on the
    # next reference, and the boot-time initializer isn't going to
    # re-fire. Loading here means the registry is always populated by
    # the time anyone queries it. Idempotent - re-loading tool files
    # just re-registers the same entries into the hash.
    def registry
      @registry ||= {}
      load_tool_files! if @registry.empty? && !@loading_tools
      @registry
    end

    def load_tool_files!
      @loading_tools = true
      Rails.root.glob("app/service/buddy/tools/*.rb").each { |f| load f }
    ensure
      @loading_tools = false
    end

    def register(name:, summary:, description:, args:, confirm:, label:, execute:, receipt: nil, guard: nil, hint: nil, merge_key: nil, merge_label: nil, passthrough_args: false, auto: false, level: nil, form: nil, supersedes: false, routinable: true, answers: false, acts: false, speaks: false, feature: Buddy::Features::CORE, gated_values: {}, always: false, roster: nil, board: false, internal: false)
      # Confidence level governs how a proposal is presented (see
      # Buddy::ProposalBuilder):
      #   1 — highest confidence (reminders, car/house/light commands): fires
      #       immediately, no checkbox, just an "activity" receipt chip. Same as
      #       the legacy `auto: true`.
      #   2 — high confidence WITH undo (list add/remove, chore complete, event
      #       log): fires immediately AND shows a PRE-CHECKED row; unchecking it
      #       reverts the action. The row can be unchecked when the call
      #       changed something undo can put back (see Undo), or, for a model
      #       not on its allowlist yet, returned a `revert:` descriptor.
      #   3 — medium confidence (default): a plain pending checkbox the person
      #       must tap to run.
      resolved_level = (level || (auto ? 1 : 3)).to_i
      # Settling inside the turn means there is no row to tap, so anything but
      # level 1 is a contradiction — a checkbox asking permission to look
      # something up.
      raise ArgumentError, "answers: only makes sense on a level-1 tool" if answers && resolved_level != 1
      # A typo here is silent and widening - anything truthy that isn't
      # `:pending` retires executed rows as well.
      unless [true, false, nil, :pending].include?(supersedes)
        raise ArgumentError, "supersedes: must be true, false or :pending"
      end
      # ...and for the same reason there's nothing for ProposalBuilder to chip:
      # the tool has already run and reported by the time the reply exists. One
      # that still wants a receipt posts its own (see Buddy::ActivityChip).
      raise ArgumentError, "receipt: is required unless the tool answers in-turn" if receipt.nil? && !answers
      # The index line is the only thing that gets an unloaded tool chosen, so a
      # blank one is a tool nobody can reach, and a long one is a description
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
        # Only offered on a board's own chat (Buddy::BoardAdmin), and offered in
        # full there: a board's thread is about setting the board up.
        board:            board == true,
        # Still runs when a stored row names it - a routine step, a scheduled
        # call, a watch - but is never offered: another tool is how the model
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
        # Level 1 tools run WITHOUT a confirmation checkbox: the marker executes
        # immediately and drops a distinct "activity" receipt chip instead of a
        # pending checklist row.
        auto:             resolved_level == 1,
        # Tools whose real arg set is dynamic (e.g. call_jil_function, whose
        # params vary per target task) declare only `name` in :args and set
        # this so validate_payload keeps every OTHER k=v the marker carried
        # instead of dropping the undeclared ones on the floor.
        passthrough_args: passthrough_args,
        # This tool posts a WHOLE MESSAGE of its own. Buddy::Routines.run!
        # normally opens with a line in the pet's voice saying which routine is
        # going ("*squish* **Today**, going now."), which is right over a set of
        # checklist rows and wrong over a message that opens with its own
        # greeting - the briefing's first line is the one thing its prompt works
        # hardest to get right, and an announcement above it lands on top of
        # exactly that.
        speaks:           speaks,
        # Renders as an editable FORM in the thread instead of a checkbox row
        # (see Buddy::FormAction). `{ arg:, fields:, title:, submit:, actions: }`
        # — the collected values land on the payload under `arg`, and `fields`
        # doubles as the resolver, raising when the thing being edited is gone.
        #
        # `actions:` are the OTHER buttons in the footer, each running a tool of
        # its own against the payload the form was posted with rather than
        # against the fields: `{ key:, label:, style:, tool:, payload: }`. A
        # prompt's Skip is one. They render left of the submit, and `submit:
        # false` drops the submit entirely for a form that is only its buttons —
        # a yes/no, or one per option.
        form:             validate_form!(form, resolved_level),
        # Whether a LATER call with the same merge_key replaces an earlier one
        # instead of adding to it (see Buddy::Supersede). True only where the
        # target holds one state: an item is on a list once, a prompt has one
        # answer. Water drunk twice is two completions, so complete_chore and
        # log_event stay false even though they merge inside a single turn.
        #
        # `:pending` is the narrower kind, and the difference is what the key
        # NAMES. `true` reaches an executed row because its key names the record
        # the replacement has just rewritten, so the old row's undo would delete
        # the new one's work. Where the key names a QUESTION instead, each call
        # writes a record of its own and the first one's survives: retiring that
        # row would take away the untick that is the only way back. Only the
        # untapped ask is retired there. See Buddy::Supersede::PENDING_ONLY.
        #
        # Kept as the value rather than coerced to a boolean, so `&&` is wrong
        # here: `:pending && true` is `true`, which would silently widen it.
        supersedes:       (merge_key.nil? ? false : supersedes),
        # Whether this call still means the same thing replayed weeks later
        # inside a BuddyRoutine. False where an argument names a specific row
        # the person pointed at in the moment — a prompt id, an idea id, "the
        # last completion". Those resolve to something different or to nothing
        # at all on the next run, so they're kept out of routines entirely
        # rather than failing quietly halfway through one.
        # `!answers` covers the lookups: a saved routine that runs a search does
        # nothing on replay. An ACTING answering tool is a different thing - it
        # does real work and belongs in a routine like any other level-1 call -
        # so it stays eligible and opts out by saying so, the way anything else
        # would. Without the `acts` clause, adding `answers: true` to
        # call_jil_function would have quietly dropped every routine step that
        # fires a house command.
        routinable:       routinable && (!answers || acts),
        # A tool that reports back to the MODEL, during the turn: it runs while
        # the model is still deciding, and what it returns becomes the tool
        # output, so the reply gets written holding the outcome (see
        # Buddy::GPT::Turn.answer_output).
        #
        # Lookups need this because they have nothing else to give. They used to
        # be ordinary level-1 tools that executed after the reply and fed their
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
        # An answering tool that also CHANGES something. Most don't - they read.
        #
        # This exists for the false-claim retraction, which asks "did anything
        # actually run?" and only ever knew how to answer from ProposalBuilder.
        # An answering tool never reaches ProposalBuilder, so without this a
        # correct "Fan's on low now." after a real call reads as unbacked and
        # gets replaced by the fallback. It has to stay OFF for the lookups: a
        # search that happens to report "you logged three waters" must not
        # license a claim that anything was logged.
        acts:             acts && answers,
        # Enum values that only exist when the person has a given feature, as
        # `{ arg_name => { value => feature } }`. A tool can be core while some
        # of its options aren't: remind_when watching for an arrival is
        # everyone's, but watching for a CHORE completion would tell someone
        # without chores when other people in the household finished theirs.
        gated_values:     gated_values,
        # Which part of the app this tool belongs to (see Buddy::Features). A
        # person who doesn't have that feature is never shown the tool, and
        # can't run it if the model asks for it anyway. `core` is the default
        # and can't be switched off.
        feature:          feature.to_sym,
        # Asked AFTER confirm, on the model's own turn only, and raising is how
        # it says no. `confirm` cannot carry this: it is a RESOLVER, and it is
        # called in three roles - resolving a live call, checking a routine step
        # still points at something, and validating one at save. Only the first
        # of those is a request to DO the thing, so a "you already did this"
        # answer inside confirm refuses to save a routine for a chore the person
        # just finished. A replayed routine is deliberate and never asks.
        guard:            guard,
      }
      registry[name.to_sym] = spec
    end

    # A tool whose proposal is a form the person fills in.
    def form?(tool)
      tool.is_a?(Hash) && tool[:form].present?
    end

    # Offered in full on every turn rather than through the index.
    # The roster as a line for the model: "Theirs: HASS TV, Whisper Sound."
    # Sorted, so the same set reads the same on every turn. Nil when the tool
    # has none, there's no person to ask about, or they have nothing on it.
    def roster_line(tool, user)
      return nil if tool[:roster].nil? || user.nil?

      names = Array(tool[:roster].call(user)).map { |n| n.to_s.strip }.compact_blank.uniq.sort
      "Theirs: #{names.join(", ")}." if names.any?
    rescue StandardError => e
      Buddy::Errors.report(section: "tools.roster.#{tool[:name]}", exception: e, user: user)
      nil
    end

    # Words a Jil task uses about itself when it only reads. Only a task that
    # says so may answer a question - one that opens, sets or starts something
    # does that instead of reporting.
    JIL_READS_RX = /\b(?:check|checks|report|reports|reporting|state|status|read|reads|sensor|whether)\b/i

    # Their Jil FUNCTION tasks and their other Jil automations, by name, the
    # same rows `jil_functions` and `jil_triggers` list in the context.
    def jil_function_names(user)
      user.accessible_tasks.buddy_visible.functions.limit(80).pluck(:name)
    end

    def jil_trigger_names(user)
      rows = user.accessible_tasks.buddy_visible.where.not(listener: [nil, ""]).limit(60)
      rows.pluck(:name, :listener).reject { |_, listener| listener.to_s.match?(/(^|\s)function\(/i) }.map(&:first)
    end

    def always?(tool)
      tool.is_a?(Hash) && (tool[:always] == true || tool[:board] == true)
    end

    def board?(tool)
      tool.is_a?(Hash) && tool[:board] == true
    end

    def internal?(tool)
      tool.is_a?(Hash) && tool[:internal] == true
    end

    # A tool that settles inside the turn and reports back to the model.
    def answers?(tool)
      tool.is_a?(Hash) && tool[:answers].present?
    end

    # ...and changed something while it was in there.
    def acts?(tool)
      tool.is_a?(Hash) && tool[:acts].present?
    end

    # Safe to save into a BuddyRoutine and replay later.
    def routinable?(tool)
      tool.is_a?(Hash) && tool[:routinable] != false
    end

    def speaks?(tool)
      tool.is_a?(Hash) && tool[:speaks] == true
    end

    # A tool where asking again means correcting, not repeating.
    def supersedes?(tool)
      tool.is_a?(Hash) && tool[:supersedes].present?
    end

    # Is THIS call a wait the rest of the turn has to line up behind?
    def waits?(tool, payload)
      return false unless tool.is_a?(Hash) && tool[:args].key?(WAIT_ARG)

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
    # countdown gate, and a reminder or a watch is a different thing to wait on
    # - it keeps what it holds on its own row, for as long as it takes.
    HOLD_ARG = :then_run_rest

    def holds_rest?(tool, payload)
      return false unless tool.is_a?(Hash) && tool[:args].key?(HOLD_ARG)

      ActiveModel::Type::Boolean.new.cast((payload || {})[HOLD_ARG]).present?
    end

    def awaits_reply?(tool, payload)
      return false unless tool.is_a?(Hash) && tool[:args].key?(AWAIT_ARG)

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

    # `user:` drops tools belonging to a feature this person doesn't have. Not
    # offering the schema at all is the real enforcement: the model can't reach
    # for what it was never shown, so there's no refusal to write and no tokens
    # spent describing a capability that isn't there.
    # A Today briefing turn is offered no tools AT ALL, and that is decided in
    # Buddy::GPT::Turn#tools rather than here. This used to withhold
    # `today_briefing` by name - it posts a whole message of its own, so calling
    # it on the turn that IS the briefing delivered a second one, whose turn saw
    # the same seed and the same tool and called it again; in dev that ran at a
    # turn every four seconds until it was killed. That reasoning turned out to
    # cover every tool on the registry, not one of them, so the list went away
    # rather than growing.
    def function_schemas(user: nil, conversation: nil)
      offered(user: user, conversation: conversation).map { |tool| function_schema(tool, user: user) }
    end

    # A board tool only on a board's own thread; everything else wherever the
    # person holds its feature.
    def offered(user: nil, conversation: nil)
      tools = all.reject { |tool| internal?(tool) || (board?(tool) && !conversation&.board?) }
      user ? tools.select { |tool| Buddy::Features.allows_tool?(user, tool) } : tools
    end

    def function_schema(tool, user: nil)
      properties = {}
      tool[:args].each { |key, spec| properties[key] = json_property(gate_values(tool, key, spec, user)) }
      # `count` is a registry-wide convention rather than a declared arg (see
      # validate_payload). Only advertise it on tools defining merge_label,
      # since that proc exists precisely to render a collapsed "5x Drink
      # Water" row — the other tools have no repeat semantics.
      properties[COUNT_ARG] = count_property if tool[:merge_label]
      timing_properties.each { |key, prop| properties[key] = prop } if IMMEDIATE_ACTION_TOOLS.include?(tool[:name])
      # Pass-through tools (call_jil_function) carry args that vary per target
      # task, so they take one freeform object instead of a fixed schema.
      # A freeform object can't satisfy strict mode, hence `strict: false`.
      properties[:args] = passthrough_property if tool[:passthrough_args]

      {
        type:        :function,
        name:        tool[:name],
        description: [described(tool), roster_line(tool, user)].compact.join(" "),
        strict:      strict?(tool),
        parameters:  {
          type:                 :object,
          properties:           properties,
          required:             properties.keys,
          additionalProperties: false,
        },
      }
    end

    # Appended rather than written into each tool's own prose, so a tool added
    # to IMMEDIATE_ACTION_TOOLS is told about time by the act of being listed
    # there, the same way it gains `run_in_minutes` / `run_at`.
    def described(tool)
      text = tool[:description].strip.gsub(/\s+/, " ")
      return text unless IMMEDIATE_ACTION_TOOLS.include?(tool[:name])

      "#{text} #{IMMEDIATE_NOTE}"
    end

    # Inverse of the passthrough schema: fold the nested `args` object back
    # into a flat payload so a tool's confirm/execute procs see exactly the
    # shape they saw under the old marker protocol. Called before
    # validate_payload, which then keeps the undeclared keys via
    # :passthrough_args.
    def normalize_function_arguments(tool, parsed)
      args = (parsed || {}).transform_keys(&:to_sym)
      # Defensive since `reply` left the schema: a pass-through tool keeps every
      # undeclared key, so a stray one would be handed to a Jil function as an
      # argument.
      args.delete(REPLY_ARG)
      # Read by Buddy::GPT::Turn before this, and never the tool's business.
      TIMING_ARGS.each { |key| args.delete(key) }
      return args unless tool[:passthrough_args]

      nested = args.delete(:args)
      return args unless nested.is_a?(Hash)

      nested.transform_keys(&:to_sym).merge(args)
    end

    # Substitutes {{key}} placeholders with shell-escaped payload values.
    # This is the ONLY layer that turns a payload into shell text — no other
    # caller may hand-format bash commands from tool payloads.
    def bash_template(template, payload)
      template.gsub(/\{\{(\w+)\}\}/) { |_| Shellwords.escape(payload[Regexp.last_match(1).to_sym].to_s) }
    end

    # Runs a tool's executor once. Multi-run (count > 1) is the caller's job
    # so partial-failure state stays visible at the row level.
    #
    # Every call that changes something is recorded as a BuddyActivity, and
    # the outcome carries its id so a checklist row can name the calls it made.
    # Each call is its own interaction, nested under whatever message or
    # press led to it, so "undo" takes back one thing Buddy did rather than a
    # whole turn's worth.
    def dispatch(tool, payload, ctx)
      label = interaction_label(tool, payload, ctx)
      ::Interaction.start(ctx&.user, source: :buddy, label: label) { |interaction|
        outcome = run_executor(tool, payload, ctx)
        ::Undo::Descriptors.record(interaction, outcome[:data]) if outcome[:ok]
        activity = BuddyActivity.record!(tool, payload, ctx, outcome)
        outcome = outcome.merge(undoable: interaction&.reversible? || false)
        activity ? outcome.merge(activity_id: activity.id) : outcome
      }
    end

    # "log Shower", "complete Dishes": the verb the tool is named for, then
    # what its own label calls the thing.
    def interaction_label(tool, payload, ctx)
      labelled = tool[:label].call(payload, ctx) if tool[:label].respond_to?(:call)
      title = labelled.to_h[:title].to_s.squish
      verb = tool[:name].to_s.split("_").first
      return tool[:name].to_s.tr("_", " ") if title.blank?
      return title if title.downcase.start_with?(verb)

      "#{verb} #{title}"
    rescue StandardError
      tool[:name].to_s.tr("_", " ")
    end

    def run_executor(tool, payload, ctx)
      exec = tool[:execute]
      if exec.respond_to?(:call)
        { ok: true, data: exec.call(payload, ctx) }
      elsif exec.is_a?(Hash) && exec[:bash]
        run_bash(exec, payload)
      elsif exec.is_a?(Hash) && exec[:jil_trigger]
        run_jil(exec[:jil_trigger], payload, ctx)
      else
        { ok: false, error: "unknown executor shape" }
      end
    rescue StandardError => e
      { ok: false, error: "#{e.class}: #{e.message}" }
    end

    # Validate a payload hash against a tool's arg schema. Returns
    # [normalized_payload, errors]. Errors non-empty → discard the marker.
    # `zone` is the person's wall clock, and it only matters for :iso_time args
    # — pass it whenever there's a user in scope. Without it a naive ISO string
    # is read as UTC, which is a silent several-hour shift on every time the
    # model writes without an offset. Optional so the validator stays callable
    # from places that are only checking an arg's SHAPE (routine validation).
    def validate_payload(tool, raw_payload, zone: nil)
      normalized = {}
      errors     = []
      raw_payload = (raw_payload || {}).transform_keys(&:to_sym)

      tool[:args].each do |key, spec|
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

      # `count` is a first-class convention — accept it even when the tool
      # didn't declare it (default 1).
      if raw_payload.key?(COUNT_ARG)
        count = raw_payload[COUNT_ARG].to_i
        normalized[COUNT_ARG] = count if count.positive?
      end

      # Pass-through tools (call_jil_function) keep every undeclared k=v as a
      # raw string — the downstream Jil function coerces per its signature.
      # Preserve marker order so positional Keyword.Item() reads line up.
      if tool[:passthrough_args]
        declared = tool[:args].keys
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
      # be. Same concession pass-through tools already make, and for the same
      # reason: some args are a bag of keys we don't know until we look at what
      # they're for (a prompt's own question texts, a Jil signature's params).
      def strict?(tool)
        return false if tool[:passthrough_args]

        tool[:args].values.none? { |spec| spec[:type] == :object }
      end

      # Trims an enum down to the values this person can actually use. Returns
      # the spec untouched for everyone else, which is nearly every call.
      #
      # `dig` rather than `[]` because Buddy::SideEffects hand-builds a bare
      # `{ name:, description:, args: }` hash and calls straight in here, so a
      # registry key it never heard of has to read as absent, not blow up.
      def gate_values(tool, key, spec, user)
        gates = tool[:gated_values]&.dig(key)
        return spec if user.nil? || gates.blank?

        allowed = Array(spec[:values]).select { |v| Buddy::Features.enabled?(user, gates[v.to_sym]) }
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

      # A form exists to be reviewed and sent, so it only makes sense on a tool
      # that was already waiting on the person. Level 1 and 2 run on arrival —
      # there'd be nothing left to fill in.
      def validate_form!(form, level)
        return nil if form.nil?
        raise ArgumentError, "form: needs :arg and :fields" if form[:arg].blank? || !form[:fields].respond_to?(:call)
        raise ArgumentError, "form: only makes sense on a level-3 tool" unless level == 3

        Array(form[:actions]).each { |choice|
          if choice[:key].blank? || choice[:label].blank? || choice[:tool].blank?
            raise ArgumentError, "form action: needs :key, :label and :tool"
          end
          # "submit" names the button that sends the VALUES (see
          # Buddy::FormAction::SUBMIT_KEY, spelled out here so registration
          # doesn't depend on that constant being loaded yet). An alternate
          # taking that key would shadow it and the form could never be sent.
          raise ArgumentError, "form action: :submit is reserved" if choice[:key].to_s == "submit"
        }

        form
      end

      def validate_executor!(exec)
        return exec if exec.respond_to?(:call)
        return exec if exec.is_a?(Hash) && (exec[:bash].is_a?(String) || exec[:jil_trigger].is_a?(Hash))

        raise ArgumentError, "tool executor must be a proc, or a hash with :bash or :jil_trigger"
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
      # answer looked confirmed. Same rule as ToolContext#parse_in_zone, which
      # guards chore due dates; this guards every iso_time arg.
      def parse_iso(str, zone)
        return Time.zone.parse(str) if zone.nil? || str.match?(Buddy::ToolContext::HAS_OFFSET_RX)

        zone.parse(str)
      rescue ArgumentError
        nil
      end

      # An object arg arrives as a Hash from a parsed function call, but a model
      # that decides to be helpful sometimes sends the JSON as a string instead.
      # Keys stay as they came: they're the caller's own vocabulary (a prompt's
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

      def run_jil(spec, payload, ctx)
        scope = spec[:scope].to_sym
        data  = spec[:data].respond_to?(:call) ? spec[:data].call(payload) : {}
        ::Jil.trigger(ctx.user, scope, data)
        { ok: true, data: { jil_scope: scope, jil_data: data } }
      end
    end
  end
end

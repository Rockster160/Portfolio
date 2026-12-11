module Familiar
  # Named sequences of talent calls - "prep my printer" is power the printer
  # on, wait a minute, then preheat.
  #
  # A ritual holds nothing new: its steps are the same [{ talent_name:, payload: }]
  # markers Familiar::Oracle::Turn hands Familiar::ProposalBuilder for a live call, so
  # running one is a REPLAY through the ordinary path. The queue in
  # ProposalBuilder already orders steps, splits them at the first gate, and
  # holds the tail behind a `set_timer` wait, which is the whole reason a
  # ritual can span a delay without any machinery of its own.
  #
  # Steps store the ARGUMENTS a request became, never the ids confirm resolved
  # them to (see sanitize). Every run re-resolves "Printer - Power On" against
  # the spells that exist today.
  module Rituals
    module_function

    # The talent the model calls to run one. Its calls never reach ProposalBuilder
    # as themselves: Turn#build_proposals swaps each one for the steps it names.
    RUNNER = :run_ritual

    # How far back `capture` will look for calls to save. Generous, because
    # "save that as X" often comes a couple of messages after the thing itself.
    CAPTURE_WINDOW = 40

    def find(user, name)
      wanted = name.to_s.downcase.strip
      return nil if wanted.empty?

      rows = user.rituals.enabled.ordered.to_a
      rows.find { |r| r.name.downcase == wanted } ||
        rows.find { |r| r.name.downcase.start_with?(wanted) } ||
        rows.find { |r| r.name.downcase.include?(wanted) } ||
        rows.find { |r| wanted.include?(r.name.downcase) } ||
        by_words(rows, wanted)
    end

    # Same words, any order. People don't say a name back the way they typed it
    # - "water cup" gets asked for as "cup water" or "log cup water" - and every
    # branch above is a substring test, which a transposition slips straight
    # past.
    #
    # A ritual matches when ALL of its words are somewhere in what was asked,
    # and the one with the most words wins so a two-word name beats a one-word
    # name sitting inside the same phrase. Nothing looser than that: this runs
    # a whole saved sequence, so a wrong guess does several things nobody asked
    # for.
    def by_words(rows, wanted)
      asked = words(wanted)
      return nil if asked.empty?

      rows.select { |r|
        parts = words(r.name)
        parts.any? && (parts - asked).empty?
      }.max_by { |r| words(r.name).length }
    end

    def words(str)
      str.to_s.downcase.scan(/[a-z0-9]+/)
    end

    # Words a person wraps a ritual's name in without meaning anything else by
    # it. Deliberately tiny: every word added here is a word that stops counting
    # as content, and the whole test below is that there IS no other content.
    NAME_FILLER = %w[run please my the a do go now ok okay].freeze

    # The ritual the message IS, as opposed to the one it might be about.
    #
    # `find` above is fuzzy on purpose - by the time it runs, something has
    # already decided a ritual was meant and it only needs the row. Nothing has
    # decided anything here, so this is much stricter: drop the filler and what
    # remains must be exactly the ritual's own words, in any order and nothing
    # besides. **good night** matches "Good night" and "good night!"; it does
    # not match "have a good night" or "what does my good night ritual do",
    # because both carry content the name doesn't account for.
    #
    # "Good night" - as literal a match to a saved name as exists - otherwise
    # gets a warm goodnight and no ritual, leaving the rest of it to be asked
    # for by hand. The name is in the prompt and matching it is left entirely to
    # reading, which works right up until it doesn't.
    # People also shorten their own names for things: **Puppy Window mode**
    # asked for as "puppy mode" misses all of the above, nothing forces the run,
    # and the model writes the tool call out as prose instead.
    #
    # An abbreviation is still the name and nothing else: there is no other
    # content in it to act on, which is the entire test. So a message whose
    # words are all IN one ritual's name counts too, under two conditions that
    # keep it from becoming a guess. ONE ritual may match - "puppy" on its own
    # matches nothing here if a second ritual also carries the word - and at
    # least two words have to be doing the matching, because a single word
    # sitting inside a longer name is a topic, not a name. "Puppy" alone stays
    # out on that rule, which is right: it is also three of his chores.
    MIN_SHORTENED_WORDS = 2

    # A word one letter off still names it - "Good noght" said at bedtime is
    # good night, and nothing else in it is content. Only for words this long:
    # a short word one letter off is usually a different word.
    TYPO_MIN_LENGTH = 4

    def named_outright(user, text)
      return nil unless user.respond_to?(:rituals)

      asked = words(text) - NAME_FILLER
      return nil if asked.empty?

      rows = user.rituals.enabled.ordered.to_a
      exact = rows.find { |r| words(r.name).sort == asked.sort }
      exact || rows.find { |r| whole_name?(asked, words(r.name)) } || shortened_name(rows, asked) ||
        with_values(rows, asked)
    end

    # "Sleep timer 30" is the ritual **sleep timer**, handed 30. A ritual
    # that takes inputs is its name plus one value per input, and nothing else -
    # the same test as above, with the values set aside first.
    def with_values(rows, asked)
      values, rest = asked.partition { |word| spoken_number(word) }
      return nil if values.empty?

      rows.find { |r| r.inputs.length == values.length && whole_name?(rest, words(r.name)) }
    end

    # The values a message named a ritual with, in order - "30" off "sleep
    # timer 30" - as `run_ritual` takes them.
    def values_named(text)
      (words(text) - NAME_FILLER).filter_map { |word| spoken_number(word) }.join(" ").presence
    end

    # The one ritual this is an abbreviation of, or nil when it is nobody's or
    # more than one's.
    def shortened_name(rows, asked)
      return nil if asked.length < MIN_SHORTENED_WORDS

      matches = rows.select { |r| unmatched(asked, words(r.name)).empty? }
      matches.first if matches.one?
    end

    def whole_name?(asked, name)
      asked.length == name.length && unmatched(asked, name).empty?
    end

    # The asked words no word of the name accounts for, each name word used
    # once.
    def unmatched(asked, name)
      pool = name.dup
      asked.reject { |word|
        at = pool.index { |candidate| same_word?(word, candidate) }
        pool.delete_at(at) if at
      }
    end

    def same_word?(said, named)
      return true if said == named
      return false if [said, named].any? { |word| word.length < TYPO_MIN_LENGTH }

      Familiar::TalentContext.levenshtein(said, named) <= 1
    end

    # The markers a call expands into, or nil when the call isn't a ritual run.
    # Turn asks this in two places - once to work out which gate the turn opens
    # on, and once to build the proposals - so the lookup lives here rather than
    # being spelled out at both call sites.
    def expand(user, talent, payload)
      return nil unless runner?(talent)

      ritual = find(user, payload[:name])
      return [] if ritual.nil?

      markers_for(ritual, payload[:inputs])
    end

    def runner?(talent)
      talent.is_a?(Hash) && talent[:name] == RUNNER
    end

    # Run one directly, with no model turn - what a tap on the Quick grid does.
    # Same replay through ProposalBuilder that a spoken "run my wind-down" gets;
    # the only thing skipped is the model deciding to call `run_ritual`, which
    # on a button has already been decided.
    #
    # Nobody writes the line over it either, so it comes from Familiar::VoiceLines
    # in the pet's own register - "Running **Yoga Lamp**" was every companion
    # sounding like the same job scheduler. The face moves FIRST, so the
    # expression is already there as the words land rather than catching up a
    # beat behind them (same ordering as a `[[mood:]]` marker on a real reply).
    def run!(ritual, conversation:)
      ritual.touch_run!
      line = Familiar::VoiceLines.pick(
        conversation&.familiar_theme, :ritual_run,
        avoid: conversation&.familiar_expression, name: ritual.name
      )
      Familiar::ExpressionState.wear(conversation, line[:mood]) if line[:mood]

      Familiar::ProposalBuilder.run_markers!(
        user:         ritual.user,
        conversation: conversation,
        markers:      ritual.markers,
        body:         line[:text],
      )
    end

    # Normalize rows into storable steps, raising with a readable reason when
    # one can't run. Accepts either shape of key, since these arrive both from
    # the model (a JSON array it wrote) and from `capture` (rows we built).
    #
    # Two checks, and the second is the one that matters. validate_payload gets
    # the SHAPE right - drops undeclared keys, applies defaults, coerces types -
    # but it has no idea whether the arguments point at anything real. Shape
    # alone happily saved `complete_chore(chore: "Drink Water")` against a
    # household with no chore by that name, so "water cup" was a ritual that
    # could only ever fail, and it failed silently on every run.
    #
    # So each step is also RESOLVED through the talent's own confirm, which is the
    # thing that turns a fuzzy name into a record or raises. A name that matches
    # nothing gets caught here, while the person is still in the conversation
    # and can say which one they meant.
    # Steps as the model sends them: a JSON array, or the array itself.
    def parse_rows(value)
      rows = value.is_a?(Array) ? value : (JSON.parse(value.to_s) rescue nil)
      raise "steps needs to be a JSON array of {talent_name, payload}" unless rows.is_a?(Array)

      rows
    end

    def sanitize(rows, ctx, inputs: [])
      list = Array(rows)
      raise "a ritual needs at least one step" if list.empty?

      steps = list.each_with_index.map { |raw, i| sanitize_step(raw, i + 1, ctx) }
      check_var_flow!(steps, inputs: inputs)
      steps
    end

    # The names a ritual is GIVEN each time it runs, from what save_ritual
    # was handed: "minutes" or "minutes, room". Same rule as a `var`, because
    # a step reaches one the same way, as `{{minutes}}`.
    def input_names(value)
      names = Array(value.is_a?(Array) ? value : value.to_s.split(/[\s,]+/)).map { |n| n.to_s.strip }.compact_blank.uniq
      bad = names.grep_v(Familiar::StepVars::NAME)
      raise "#{bad.first.inspect} isn't a usable input name - letters, numbers and underscores" if bad.any?

      names
    end

    # What a run was given, against the names the ritual takes. "30" fills the
    # first one; "minutes=30, room=den" names them; a JSON object works too. A
    # spoken number ("thirty") becomes the digits a step's argument wants.
    def given_inputs(ritual, raw)
      names = ritual.inputs
      return {} if names.empty? || raw.blank?

      values = (
        if raw.is_a?(Hash)
          raw.transform_keys(&:to_s)
        elsif (parsed = (JSON.parse(raw.to_s) rescue nil)).is_a?(Hash)
          parsed.transform_keys(&:to_s)
        elsif (pairs = raw.to_s.scan(/([a-z0-9_]+)\s*[=:]\s*([^,;]+)/i)).any?
          pairs.to_h.transform_values(&:strip)
        else
          names.zip(raw.to_s.split(/\s*[,;]\s*|\s+/).compact_blank).to_h.compact
        end
      )
      values.slice(*names).transform_values { |v| spoken_number(v.to_s) || v }
    end

    def missing_inputs(ritual, values)
      ritual.inputs - values.keys
    end

    # The ritual's steps with what this run was given filled in.
    def markers_for(ritual, raw)
      values = given_inputs(ritual, raw)
      return ritual.markers if values.empty?

      ritual.markers.map { |m|
        filled, = Familiar::StepVars.fill(m[:payload], values, Familiar::Talents[m[:talent_name]])
        m.merge(payload: filled)
      }
    end

    # Words a person says a value with. Articles are left out: "a" is a number
    # to DeferredTime, and here it would turn "the sleep timer" into a value.
    VALUE_WORDS = (Familiar::DeferredTime::WORD_NUMBERS.keys - %w[a an couple a\ couple a\ couple\ of]).freeze

    def spoken_number(word)
      key = word.to_s.downcase.strip
      return key if key.match?(/\A\d+(?:\.\d+)?\z/)

      Familiar::DeferredTime::WORD_NUMBERS[key]&.to_s if VALUE_WORDS.include?(key)
    end

    # Every `{{name}}` has to be captured by a step BEFORE the one using it.
    #
    # This is the compensation for what a placeholder costs: a step holding one
    # can't be resolved at save time (see resolves!), because the value it will
    # be given doesn't exist yet. So the one thing that CAN be checked statically
    # is checked hard - a typo in a var name is caught here rather than surfacing
    # weeks later as a step that skipped itself.
    #
    # Order matters and is the whole point: a ritual that references its own
    # later answer parses perfectly and can never run.
    def check_var_flow!(steps, inputs: [])
      available = Array(inputs).map(&:to_s)
      steps.each_with_index { |step, i|
        talent  = Familiar::Talents[step["talent_name"]]
        payload = (step["payload"] || {}).transform_keys(&:to_sym)

        unmet = Familiar::StepVars.references(payload, talent) - available
        if unmet.any?
          raise "step #{i + 1} (#{step["talent_name"]}) uses #{unmet.map { |n| "{{#{n}}}" }.join(", ")}, " \
                "but nothing before it collects that"
        end

        captured = Familiar::StepVars.captured_name(talent, payload)
        available << captured if captured
      }
    end

    # Keys that name the TALENT rather than being an argument to it, in each spelling the model
    # reaches for: "tool" is the word its own training uses for one.
    TALENT_KEYS = %w[talent_name talent tool_name tool].freeze

    def sanitize_step(raw, position, ctx)
      row        = raw.respond_to?(:to_h) ? raw.to_h.transform_keys(&:to_s) : {}
      talent_key = TALENT_KEYS.find { |k| row[k].present? }
      name       = (talent_key ? row[talent_key] : row["name"]).to_s
      talent     = Familiar::Talents[name.presence || "-"]
      raise "step #{position}: there's no talent called #{name.inspect}" if talent.nil?
      raise "step #{position}: #{name} can't be saved in a ritual" unless Familiar::Talents.ritual_step?(talent)

      given = Familiar::Talents.normalize_function_arguments(talent, step_args(row, talent_key).transform_keys(&:to_sym))
      payload, errors = validate_step_payload(talent, given)
      raise "step #{position} (#{name}): #{errors.join("; ")}" if errors.any?

      resolves!(talent, payload, name, position, ctx)
      Ritual.step(name, payload)
    end

    # validate_payload, minus the arguments that are a `{{name}}`. Those can't be
    # checked until a run fills them in - "{{minutes}}" is not an integer, and
    # a required one standing in for a value is not missing - so they ride
    # through untouched and are checked when they hold something.
    def validate_step_payload(talent, given)
      tokened, plain = (given || {}).partition { |_, v| Familiar::StepVars.tokens_in(v).any? }.map(&:to_h)
      payload, errors = Familiar::Talents.validate_payload(talent, plain)
      errors = errors.reject { |e| tokened.keys.any? { |k| e.to_s.include?(k.to_s) } }
      [payload.merge(tokened), errors]
    end

    # The same question sanitize asks at SAVE time, asked again at RUN time.
    #
    # Saving only proves a ritual could run on the day it was saved. Steps store
    # names and re-resolve every run, so the chore gets renamed, the list gets
    # archived, the spell gets deleted - and the step quietly becomes a marker
    # whose confirm raises, which ProposalBuilder drops without a word. A ritual
    # is the one thing where that silence is unaffordable: nobody re-reads a
    # saved sequence, so it fails the same way every time and looks like it ran.
    #
    # Rituals saved before save-time resolution shipped never had the check at
    # all - **water cup** stored `complete_chore(chore: "Drink Water")` against a
    # household with no chore by that name - so this is also the backstop for
    # anything already sitting in the table.
    #
    # All or nothing. Half a saved sequence is worse than none of it, because
    # the half that ran looks like the whole thing worked.
    def check_runnable!(ritual, ctx)
      Array(ritual.steps).each_with_index { |raw, i|
        name = raw["talent_name"].to_s
        talent = Familiar::Talents[name.presence || "-"]
        raise "step #{i + 1} of #{ritual.name} uses #{name.inspect}, which isn't a talent any more" if talent.nil?

        resolves!(talent, (raw["payload"] || {}).transform_keys(&:to_sym), name, i + 1, ctx)
      }
    end

    # Does this step point at something that exists? A talent's confirm is its
    # resolver: it turns "8oz Water" into a chore or raises saying it couldn't.
    # Its resolved ids are deliberately THROWN AWAY here - the step stores the
    # name, and every run re-resolves it - so this is purely the question of
    # whether the ritual can run at all.
    def resolves!(talent, payload, name, position, ctx)
      return if ctx.nil?

      talent[:confirm].call(payload, ctx)
    rescue StandardError => e
      # A step holding a `{{placeholder}}` is the one thing that can't be
      # checked here: the value it will be handed doesn't exist yet, so a
      # confirm that tries to look it up is asking about a chore literally named
      # "{{dinner}}". Its other arguments are still resolved - a wrong sigil
      # name in the same step is caught exactly as before - and what's
      # lost is only the guarantee about the argument that's a placeholder,
      # which is unknowable by definition. check_var_flow! covers what remains.
      raise "step #{position} (#{name}): #{e.message}" if Familiar::StepVars.references(payload, talent).empty?

      Rails.logger.info("[Familiar::Rituals] step #{position} (#{name}) unresolved at save: #{e.message}")
    end

    # Both spellings of a step, because the model writes both and there was
    # never a way to know which one it would reach for:
    #
    #   { "talent_name": "invoke_spell", "payload": { "name": "Printer - Preheat" } }
    #   { "talent_name": "invoke_spell", "name": "Printer - Preheat" }
    #
    # The flat one used to fall through as an empty payload and come back
    # "missing required arg :name" - a baffling thing to be told about a step
    # whose name is sitting right there, and it loses the ritual entirely.
    #
    # Flat only makes sense when the talent was named by its OWN key. If `name`
    # was doing that job then there are no arguments in this row at all, and
    # treating the talent's name as its own argument would save a step that
    # invokes a spell called "invoke_spell".
    def step_args(row, talent_key)
      nested = row["payload"] || row["args"]
      nested = (JSON.parse(nested) rescue nil) if nested.is_a?(String)
      return nested.transform_keys(&:to_s) if nested.is_a?(Hash)

      talent_key ? row.except(*TALENT_KEYS) : {}
    end

    # The last `limit` talent calls this conversation actually ran, oldest first -
    # what "save that as 'prep my printer'" means.
    #
    # Read from the two places a completed call leaves a record: the activity
    # chip a level-1 talent drops, and the executed rows on a checklist. The model
    # can't do this itself - Familiar::Oracle::History deliberately keeps activity
    # chips out of the transcript, so it never sees the calls it made.
    def capture(conversation, limit: 3)
      wanted = limit.to_i.clamp(1, Ritual::MAX_STEPS)
      (chip_calls(conversation) + row_calls(conversation))
        .sort_by { |at, _, _| at }
        .last(wanted)
        .map { |_, name, args| { "talent_name" => name, "payload" => args } }
    end

    def chip_calls(conversation)
      messages = conversation.messages.chronological.last(CAPTURE_WINDOW)
      messages.filter_map { |msg|
        meta = msg.metadata
        next nil unless meta.is_a?(Hash) && meta["kind"].to_s == "familiar_activity"
        # A failed call is not a step - saving it would bake the failure in.
        next nil unless meta["ok"]

        args = meta["args"] || meta["payload"] || {}
        [msg.created_at, meta["talent_name"].to_s, args]
      }
    end

    def row_calls(conversation)
      actions = ConversationAction
        .where(conversation_id: conversation.id, talent_name: Familiar::Supersede::PROPOSALS)
        .order(created_at: :desc)
        .limit(CAPTURE_WINDOW)

      actions.flat_map { |action|
        Array(action.buttons).filter_map { |b|
          next nil unless b["status"].to_s == "executed"

          [action.created_at, b["talent_name"].to_s, row_args(b)]
        }
      }
    end

    # A row's arguments, with HOW MANY put back.
    #
    # Three `complete_chore` calls for the same chore merge into one row that
    # runs three times, and the count of three lives on the ROW - `args` keeps
    # the first call's payload, which says one. Saving that as a ritual turned
    # "cash in three waters" into a button that cashes in one, which is the same
    # failure as the ritual not running at all, only harder to notice.
    def row_args(button)
      args  = (button["args"] || button["payload"] || {}).dup
      count = button["count"].to_i
      args[Familiar::Talents::COUNT_ARG.to_s] = count if count > 1
      args
    end
  end
end

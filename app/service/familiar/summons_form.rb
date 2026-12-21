module Familiar
  # One pending Summons, hydrated the way the page hydrates it.
  #
  # The fields on screen do not exist in the database until the summons is
  # opened. SummonsController#show invokes `summons:state:load` and reloads, and
  # the attunements rewrite the question list at that moment: spell
  # 232 appends a computed shower Duration, 329 pulls Calories/Duration/Distance
  # off the linked workout event, 307 builds the filament pickers. Read
  # `summons.options` straight off the row and you get the pre-load skeleton,
  # which is how the familiar came to believe every summons was two blank text boxes.
  #
  # Every load attunement rejects-then-pushes the questions it owns, so re-firing
  # the invocation is idempotent — that's what makes it safe to hydrate from a turn
  # instead of only from a page view.
  class SummonsForm
    # Values submit as strings (the form posts strings), so the whole class
    # speaks strings; `choices` is the one multi-value type and submits an array.
    MULTI_TYPE = :choices

    # Answers `{ "id", "title" }` (or a list of them) from a search of the
    # person's records. See SummonsSearch.
    SEARCH_TYPE = :search

    # Types that carry a numeric floor, where a default sitting ON that floor is
    # the widget's resting position rather than an answer. See placeholder?.
    FLOOR_TYPES = { scale: 0, number: nil }.freeze

    # The only questions that can't go in empty, matching the page: a single
    # pick (a select offers no blank, chips are radios) and a scale, which
    # always rests somewhere. Text, notes, durations, numbers, dates and
    # multi-picks may all be left blank - a shower's "With" usually is, and a
    # day with no medicine ticks none.
    REQUIRED_TYPES = %i[select chips scale].freeze

    TRUTHY = %w[true yes y on 1 sure yep yeah yup ok okay done].freeze

    # When something happened, as opposed to what happened. See #defaulted.
    TIME_TYPES = %i[datetime date time].freeze

    def self.hydrate(summons, user:)
      new(summons).hydrate!(user)
    end

    # Reads the summons as it stands, with no load step, for as long as the block
    # runs. A load is what changes a summons, and a changed summons is what pushes
    # its form out again - so the push builds inside this, or every load
    # attunement that rewrites a question would set off the next push forever.
    def self.without_load
      was = ::Thread.current[:familiar_summons_form_without_load]
      ::Thread.current[:familiar_summons_form_without_load] = true
      yield
    ensure
      ::Thread.current[:familiar_summons_form_without_load] = was
    end

    def initialize(summons)
      @summons = summons
    end

    attr_reader :summons

    # Invoke the same load the page does, then re-read. An attunement that
    # blows up leaves the skeleton in place rather than failing the turn: a
    # partial view of the summons is worth more than none, and the unfilled
    # fields still route through the ask-don't-guess path.
    def hydrate!(user)
      return self if ::Thread.current[:familiar_summons_form_without_load]

      data = ::Tokenizing::InvokeData.parse(@summons.params || {}, as: user)
      ::Arcana.invoke(user, :summons, @summons.with_arcana_attrs(state: :load, data: data))
      @summons.reload
      self
    rescue StandardError => e
      Rails.logger.warn("[Familiar::SummonsForm] hydrate failed for summons=#{@summons.id}: #{e.class}: #{e.message}")
      self
    end

    def title
      @summons.question.to_s
    end

    # A duration still running, which the form waiting on it keeps current.
    def live?
      visible.any? { |option| type_of(option) == :duration && option[:live] }
    end

    # A summons whose `options` isn't a question array (320 rows in dev carry a
    # bare hash or nil) has nothing the familiar can fill in.
    def answerable?
      options.any?
    end

    # What the person would see on the page, in form order, each with the value
    # it would load with. This is what `read_summons` hands the model.
    def fields
      @fields ||= visible.map { |option| describe(option) }
    end

    # The question texts with nothing in them. These are the ones the familiar either
    # knows from what the person said or has to ASK about — never guess, because
    # submitting a mood survey's defaults logs a terrible day.
    def needs_value
      fields.reject { |f| f[:value].present? || f[:optional] }.pluck(:question)
    end

    # The question texts holding a value the FORM supplied rather than one the
    # person gave. Called out separately because "has a value" and "is correct"
    # are different things, and only the first is mechanical: a computed shower
    # Duration is wrong if they say it was a quick one. The familiar reads each of
    # these against what was actually said and corrects the ones that don't fit,
    # rather than waving them through because they aren't blank.
    #
    # TIME fields are deliberately excluded. A summons's Timestamp / When? /
    # Started is a RECORD of when the thing happened, written by the spell
    # that created the summons — it is the one loaded value that is already
    # authoritative. Listing it here invites a model to "check" it, and checking
    # a timestamp means changing it to now. It stays visible and editable in the
    # form, and an explicit value still overrides it; it just isn't offered up
    # for second-guessing.
    def defaulted
      fields.select { |f| f[:from] == :default && TIME_TYPES.exclude?(f[:type]) }.pluck(:question)
    end

    # The familiar's answers, keyed by question text, layered over the hidden defaults
    # and the load-time prefills. Raises on a question that doesn't exist or a
    # value the field can't take, so a model working from a stale field list is
    # told rather than silently submitting garbage.
    def build_response(answers)
      response = {}
      hidden.each { |option| response[question_of(option)] = option[:default].to_s }
      visible.each { |option|
        value = prefill(option)
        response[question_of(option)] = value if value.present?
      }

      # A blank answer is an answer: it clears whatever the field opened with.
      # Except on a slider nobody moved, where blank means it wasn't reported.
      resolve_keys(answers).each { |option, answer|
        next response.delete(question_of(option)) if blank_answer?(answer) && optional?(option)

        response[question_of(option)] = blank_answer?(answer) ? empty_for(option) : coerce(option, answer)
      }
      response
    end

    # Required questions still empty after the familiar's answers land. answer_summons
    # refuses to submit while this is non-empty.
    def missing(response)
      visible.filter_map { |option|
        q = question_of(option)
        q if required?(option) && response[q].blank?
      }
    end

    # The visible fields as Familiar::FormFields descriptors, so the summons renders
    # in the thread as the same widgets the page would show. The question text
    # doubles as the key, since that's what `response` is keyed by.
    #
    # `values` are answers to open the form holding in place of what it loads
    # with. A search pick goes out drawn the way its dropdown draws it.
    def form_fields(values={})
      switchable_fields + fields.map { |field|
        value = values[field[:question]] || field[:value]
        option = visible.find { |o| question_of(o) == field[:question] }
        {
          key:         field[:question],
          label:       field[:label] || field[:question],
          type:        field[:type],
          style:       field[:style],
          value:       field[:type] == SEARCH_TYPE ? searcher(option).present(value) : value,
          search:      (SummonsSearch.config(option) if field[:type] == SEARCH_TYPE),
          placeholder: field[:placeholder],
          choices:     field[:choices],
          colors:      field[:colors],
          labels:      field[:labels],
          min:         field[:min],
          max:         field[:max],
          step:        field[:step],
          hint:        field[:hint],
          shortcuts:   field[:shortcuts],
          inline:      field[:inline],
          required:    REQUIRED_TYPES.include?(field[:type]) && !field[:optional],
        }.compact
      }
    end

    # A hidden answer that shortcuts can change goes out as a hidden field, so a
    # shortcut button has something to answer and the form's own submit still
    # sends what it was given.
    def switchable_fields
      switchable.map { |option|
        {
          key:       question_of(option),
          label:     question_of(option),
          type:      :hidden,
          value:     option[:default].to_s,
          shortcuts: shortcuts_of(option),
          required:  false,
        }
      }
    end

    # One "Question: value" line per visible field, for the checklist row's
    # sublabel — the person is confirming a whole form on one tap, so the row
    # has to show everything it's about to submit.
    def summary_lines(response)
      visible.filter_map { |option|
        q = question_of(option)
        next if optional?(option) && !response.key?(q)

        answer = response[q]
        answer = titles_of(answer) if type_of(option) == SEARCH_TYPE
        answer = option[:labels].to_h.stringify_keys.fetch(answer.to_s, answer) if type_of(option) == :chips
        "#{q}: #{Array.wrap(answer).join(", ")}"
      }
    end

    def titles_of(answer)
      Array.wrap(answer.is_a?(Hash) ? [answer] : answer).grep(Hash).map { |pick| pick["title"] || pick[:title] }
    end

    private

    def options
      @options ||= (@summons.options.is_a?(Array) ? @summons.options : []).map(&:deep_symbolize_keys)
    end

    def visible
      @visible ||= options.reject { |o| type_of(o).in?([:hidden, :hint]) }
    end

    # A hint is small print under the field before it on the page, so it rides
    # along on that field rather than being a question of its own.
    def hint_for(option)
      after = options.drop(options.index { |o| o.equal?(option) } + 1)
      after.take_while { |o| type_of(o) == :hint }.map { |o| question_of(o) }.join("\n").presence
    end

    def hidden
      @hidden ||= options.select { |o| type_of(o) == :hidden }
    end

    # Hidden answers a shortcut can change. Answering one takes its own value or
    # a shortcut's, nothing else.
    def switchable
      @switchable ||= hidden.select { |o| shortcuts_of(o).present? }
    end

    def blank_answer?(answer)
      answer.nil? || (answer.respond_to?(:empty?) && answer.empty?) || (answer.is_a?(String) && answer.strip.empty?)
    end

    def empty_for(option)
      return [] if type_of(option) == SEARCH_TYPE && SummonsSearch.truthy?(option[:multiple])

      type_of(option) == MULTI_TYPE ? [] : ""
    end

    # A question marked optional (a slider that only answers once moved, a row
    # of chips none of which has to be picked) can be left blank.
    def required?(option)
      REQUIRED_TYPES.include?(type_of(option)) && option[:optional].blank?
    end

    # A slider that only answers once it's been touched. Its default is where
    # it waits, greyed out, and never an answer.
    def optional?(option)
      type_of(option) == :scale && option[:optional].present?
    end

    def type_of(option)
      option[:type].to_s.presence&.to_sym || :text
    end

    def question_of(option)
      option[:question].to_s
    end

    def describe(option)
      value, from = loaded(option)
      {
        question:    question_of(option),
        type:        type_of(option),
        value:       value,
        # Where the value came from, which is the whole basis for judging it.
        # Without this a computed shower Duration and a duration the person
        # actually stated look identical, and the first one gets trusted.
        from:        from,
        choices:     Array(option[:choices]).presence,
        colors:      option[:colors].presence,
        style:       option[:style].presence&.to_sym,
        labels:      option[:labels].to_h.transform_keys(&:to_s).presence,
        optional:    (true if option[:optional].present?),
        placeholder: (option[:default] if optional?(option)),
        min:         option[:min],
        max:         option[:max],
        step:        option[:step],
        hint:        hint_for(option),
        shortcuts:   shortcuts_of(option),
        label:       option[:label].to_s.presence,
        inline:      (true if option[:inline].present?),
      }.compact
    end

    # Buttons that answer this one question and send the form, leaving every
    # other question empty. Only a pick the question actually offers.
    def shortcuts_of(option)
      choices = Array(option[:choices]).map(&:to_s)
      Array(option[:shortcuts]).filter_map { |shortcut|
        shortcut = shortcut.to_h.symbolize_keys
        value = shortcut[:value].to_s
        next unless choices.include?(value)

        { label: shortcut[:label].to_s.presence || value, value: value }
      }.presence
    end

    def prefill(option)
      loaded(option).first
    end

    # What the field arrives holding, and where it came from. A prior response
    # is the person's own answer; anything else is the form's suggestion.
    def loaded(option)
      prior = @summons.response.is_a?(Hash) ? @summons.response[question_of(option)] : nil
      return [prior, :answer] if prior.present?

      value = form_default(option)
      return [nil, nil] if value.nil?

      [value, :default]
    end

    # The load-time prefill — `selected` for a multi-select, `default` for
    # everything else, and nothing at all when that default is only the widget
    # resting on its floor.
    def form_default(option)
      return Array(option[:selected]).presence if type_of(option) == MULTI_TYPE
      return nil if placeholder?(option)

      option[:default].presence
    end

    # Load-time defaults are real answers in some summons and resting positions
    # in others, and the difference matters more here than anywhere: the morning
    # survey is seven 0-100 scales that all default to 0, so treating those
    # defaults as answers would quietly log the worst possible night. The tell is
    # a default sitting exactly on the field's floor.
    def placeholder?(option)
      return true if optional?(option)

      type = type_of(option)
      return false unless FLOOR_TYPES.key?(type)

      floor = option[:min] || FLOOR_TYPES[type]
      return false if floor.nil?

      option[:default].to_s == floor.to_s
    end

    # Match the familiar's answer keys to real questions, case- and space-insensitively
    # so it doesn't have to reproduce "Sleepy | Alert" byte for byte.
    def resolve_keys(answers)
      raise "answers must be a set of question/value pairs" unless answers.is_a?(Hash)

      answers.each_with_object({}) { |(key, value), out|
        option = (visible + switchable).find { |o| normalize(question_of(o)) == normalize(key) }
        raise "no field named #{key.to_s.inspect} - it has #{visible.map { |o| question_of(o) }.inspect}" if option.nil?

        out[option] = value
      }
    end

    def normalize(text)
      text.to_s.downcase.gsub(/[^a-z0-9]/, "")
    end

    # Every branch mirrors what the matching widget in shared/_dynamic_form_fields
    # posts, so a Familiar-submitted response is indistinguishable from a tapped one.
    def coerce(option, answer)
      case type_of(option)
      when :choices then match_all(option, answer)
      when :select, :chips then match_one(option, answer)
      when :checkbox then truthy?(answer) ? "true" : "false"
      when :scale, :number then number(option, answer)
      when :datetime then time(answer, "%Y-%m-%dT%H:%M")
      when :date     then time(answer, "%Y-%m-%d")
      when :time     then time(answer, "%H:%M")
      when :color    then color(option, answer)
      # A pick from the form is checked against the search; words the familiar heard
      # are searched for and the best match taken.
      when SEARCH_TYPE then search(option, answer)
      when :hidden then switched(option, answer)
      else answer.to_s.strip
      end
    end

    # The page's colour picker only holds #rrggbb, so a colour named in words
    # would open as black. Refused rather than guessed, so the model sends the
    # shade it actually sees.
    def color(option, answer)
      text = answer.to_s.strip.delete_prefix("#")
      text = text.chars.map { |char| char * 2 }.join if text.match?(/\A\h{3}\z/)
      return "##{text.downcase}" if text.match?(/\A\h{6}\z/)

      raise "#{question_of(option).inspect} takes a colour as #rrggbb, like #1e5bd8, not " \
            "#{answer.to_s.inspect} - give the shade you actually see"
    end

    def switched(option, answer)
      wanted = answer.to_s.strip
      allowed = [option[:default].to_s, *shortcuts_of(option).pluck(:value)]
      return wanted if allowed.include?(wanted)

      raise "#{question_of(option).inspect} only takes #{allowed.inspect}, not #{wanted.inspect}"
    end

    def match_all(option, answer)
      wanted = answer.is_a?(Array) ? answer : answer.to_s.split(",")
      wanted.filter_map { |part| match_one(option, part) if part.to_s.strip.present? }
    end

    def match_one(option, answer)
      wanted  = answer.to_s.strip
      choices = Array(option[:choices])
      return wanted if choices.empty?

      found = choices.find { |c| normalize(c) == normalize(wanted) }
      return found if found

      raise "#{question_of(option).inspect} only takes #{choices.inspect}, not #{wanted.inspect}"
    end

    def search(option, answer)
      searcher(option).answer(answer)
    rescue SummonsSearch::Invalid => e
      raise "#{question_of(option).inspect}: #{e.message}"
    end

    def searcher(option)
      SummonsSearch.new(@summons.user, option)
    end

    def truthy?(answer)
      return answer if [true, false].include?(answer)

      TRUTHY.include?(answer.to_s.strip.downcase)
    end

    def number(option, answer)
      value = Float(answer.to_s.strip, exception: false)
      raise "#{question_of(option).inspect} takes a number, not #{answer.to_s.inspect}" if value.nil?

      min, max = option[:min], option[:max]
      if (min && value < min.to_f) || (max && value > max.to_f)
        raise "#{question_of(option).inspect} has to be between #{min} and #{max}"
      end

      (value % 1).zero? ? value.to_i.to_s : value.to_s
    end

    def time(answer, format)
      parsed = Time.zone.parse(answer.to_s)
      raise "couldn't read #{answer.to_s.inspect} as a time" if parsed.nil?

      parsed.strftime(format)
    end
  end
end

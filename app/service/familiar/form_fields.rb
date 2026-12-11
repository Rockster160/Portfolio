module Familiar
  # The vocabulary for an editable form rendered inside a message, and the
  # gate every submitted value passes through.
  #
  # A talent declares `form:` (see Familiar::Talents.register) and gets a real form in
  # the thread instead of a checkbox row: the person reads what Familiar filled in,
  # fixes whatever is wrong, and sends. That changes the risk arithmetic — a
  # wrong guess is now visible and one tap from corrected — which is why Familiar
  # is told to fill everything it plausibly can rather than stopping to ask.
  #
  # Types deliberately mirror shared/_dynamic_form_fields, since the app's own
  # Summons pages are the first thing this renders and a Familiar-submitted response
  # has to be indistinguishable from a tapped one.
  #
  # Descriptor:
  #   { key:, label:, type:, value:, choices:, min:, max:, step:, required:, hint:,
  #     style:, labels:, placeholder:, shortcuts: }
  #
  # `shortcuts` are `[{ label:, value: }]` on a pick: each is a footer button
  # that sends that value for this field and nothing for the rest.
  #
  # `style` draws a type differently without changing what it answers: a
  # `choices` in :toggles is a row of small buttons. `labels` is what a choice
  # shows in place of itself. `placeholder` is where a slider with no value
  # waits, greyed out, until it's touched.
  #
  # `key` is separate from `label` because the value lands in a payload under
  # `key` while the person reads `label`. For summons they happen to be the same
  # string (the question text), but nothing else has to follow that.
  module FormFields
    module_function

    TYPES = %i[
      text
      textarea
      duration
      number
      scale
      select
      chips
      choices
      checkbox
      date
      datetime
      time
      color
      hidden
      search
    ].freeze

    # The one type whose value is a list rather than a scalar.
    MULTI = :choices

    # Carried through untouched: the form posts them, the person never sees them.
    HIDDEN = :hidden

    # A box that searches records as it's typed in (SummonsSearch). `search:` on
    # the descriptor is the question's settings; the value is `{ id, title }`,
    # or a list of them.
    SEARCH = :search

    # The footer, in render order: every alternate first, the submit last, so
    # the primary action is the rightmost thing on the row and the one closest
    # to a thumb. A spec can pass `submit: false` for a form that IS its buttons
    # — a yes/no, or one per option — where a Send would have nothing to send.
    #
    # A form asking one checkbox is a yes/no, so it goes out as two buttons
    # that each send their answer. No stands in for Skip: it is the decline,
    # and a third way out would only make them pick between two.
    def buttons(spec, yes_no: nil, fields: [])
      if yes_no
        return [
          answer_button(yes_no, "No", :plain, false),
          answer_button(yes_no, "Yes", :primary, true),
        ]
      end

      alternates = Array(spec[:actions]).map { |choice|
        {
          "key"   => choice[:key].to_s,
          "label" => choice[:label].to_s,
          "style" => (choice[:style] || :plain).to_s,
          # Alternates run their own talent on the payload the form was posted
          # with; the fields are not theirs to read.
          "sends" => false,
        }
      }
      return alternates if spec[:submit] == false

      alternates + shortcut_buttons(fields) + [{
        "key"   => Familiar::FormAction::SUBMIT_KEY,
        "label" => spec[:submit].to_s.presence || "Send",
        "style" => "primary",
        "sends" => true,
      }]
    end

    # A shortcut sends its own answer and nothing else, so every other field
    # arrives empty whatever the boxes on screen hold.
    def shortcut_buttons(fields)
      normalize(fields).flat_map { |field|
        Array(field[:shortcuts]).map { |shortcut|
          answer_button(field[:key], shortcut[:label], :plain, shortcut[:value])
        }
      }
    end

    # The key of the one question a form asks when that question is a lone
    # checkbox, or nil. Hidden fields ride along unseen and don't count.
    def yes_no(fields)
      shown = normalize(fields).reject { |field| field[:type] == HIDDEN }
      shown.sole[:key] if shown.one? && shown.sole[:type] == :checkbox
    end

    # A submit that sends its own answer to the form's one question in place of
    # reading the box.
    def answer_button(key, label, style, answer)
      {
        "key"    => Familiar::FormAction::SUBMIT_KEY,
        "label"  => label,
        "style"  => style.to_s,
        "sends"  => true,
        "values" => { key => answer.to_s },
      }
    end

    def normalize(fields)
      Array(fields).filter_map { |raw|
        field = raw.respond_to?(:to_h) ? raw.to_h.symbolize_keys : nil
        next nil if field.nil?

        key = field[:key].to_s
        next nil if key.empty?

        type = field[:type].to_s.to_sym
        type = :text unless TYPES.include?(type)
        {
          key:         key,
          label:       field[:label].to_s.presence || key,
          type:        type,
          style:       field[:style].to_s.presence,
          value:       field[:value],
          placeholder: field[:placeholder],
          choices:     Array(field[:choices]).map(&:to_s).presence,
          colors:      (field[:colors].to_h.transform_keys(&:to_s).presence if field[:colors].respond_to?(:to_h)),
          labels:      (field[:labels].to_h.transform_keys(&:to_s).presence if field[:labels].respond_to?(:to_h)),
          min:         field[:min],
          max:         field[:max],
          step:        field[:step],
          required:    field.fetch(:required, true) ? true : false,
          hint:        field[:hint].to_s.presence,
          search:      (SummonsSearch.config(field[:search]) if type == SEARCH && field[:search].respond_to?(:to_h)),
          shortcuts:   shortcuts(field),
          inline:      (true if field[:inline]),
        }.compact
      }
    end

    # What a hidden field was posted with stays its own, unless a shortcut on it
    # sent one of the values it offers.
    def hidden_value(field, posted)
      offered = Array(field[:shortcuts]).pluck(:value)
      offered.include?(posted.to_s) ? posted.to_s : field[:value]
    end

    def shortcuts(field)
      Array(field[:shortcuts]).filter_map { |shortcut|
        shortcut = shortcut.to_h.symbolize_keys
        value = shortcut[:value].to_s
        { label: shortcut[:label].to_s.presence || value, value: value } if value.present?
      }.presence
    end

    # Turn what the browser posted into the values a talent's payload wants.
    # Returns [collected, errors]. Errors are written for a person to read,
    # because they render under the field that caused them.
    #
    # An optional field left empty is dropped, so the talent sees the argument as
    # not given - unless `keep_blanks`, for a form where emptying a field that
    # arrived filled IS the answer, and dropping it would put the old value back.
    #
    # Values are matched by KEY only — no fuzzy matching. The client sends back
    # the keys it was given, so anything else is a bug or a forged request, and
    # in both cases guessing is the wrong response.
    def collect(fields, values, keep_blanks: false)
      posted    = (values || {}).transform_keys(&:to_s)
      collected = {}
      errors    = []

      normalize(fields).each { |field|
        if field[:type] == HIDDEN
          collected[field[:key]] = hidden_value(field, posted[field[:key]])
          next
        end

        value, error = coerce(field, posted[field[:key]])
        if error
          errors << error
        elsif blank?(value)
          if field[:required]
            errors << "#{field[:label]} needs a value"
          elsif keep_blanks
            collected[field[:key]] = field[:type] == MULTI ? [] : ""
          end
        else
          collected[field[:key]] = value
        end
      }

      [collected, errors]
    end

    # Fold submitted values back onto the descriptors so a submitted form can be
    # re-rendered showing what was actually sent.
    #
    # With `user`, a search pick is drawn again the way its dropdown drew it,
    # so the sent form still shows the swatch or icon that was picked.
    def apply_values(fields, values, user: nil)
      posted = (values || {}).transform_keys(&:to_s)
      normalize(fields).map { |field|
        next field unless posted.key?(field[:key])

        value = posted[field[:key]]
        value = SummonsSearch.new(user, field[:search]).present(value) if user && field[:type] == SEARCH && field[:search]
        field.merge(value: value)
      }
    end

    def blank?(value)
      value.nil? || (value.respond_to?(:empty?) && value.empty?)
    end

    # Returns [value, error]. Every branch produces what the matching widget in
    # shared/_dynamic_form_fields would post.
    def coerce(field, raw)
      case field[:type]
      when MULTI              then multi(field, raw)
      when :select, :chips    then one_of(field, raw)
      when :checkbox          then [truthy?(raw) ? "true" : "false", nil]
      when :number, :scale    then number(field, raw)
      when :datetime          then time(field, raw, "%Y-%m-%dT%H:%M")
      when :date              then time(field, raw, "%Y-%m-%d")
      when :time              then time(field, raw, "%H:%M")
      when :color             then color(field, raw)
      # Passed on as picked: the talent reading it checks the picks against the
      # search itself (SummonsForm), since only it knows whose records they are.
      when SEARCH             then [search_value(raw), nil]
      # A duration posts as typed ("1h 32"), the way the page's box does; the
      # Spell reading the answer is what turns it into minutes.
      else [raw.to_s.strip, nil]
      end
    end

    def multi(field, raw)
      wanted = raw.is_a?(Array) ? raw : raw.to_s.split(",")
      picked = []
      wanted.each { |part|
        next if part.to_s.strip.empty?

        value, error = one_of(field, part)
        return [nil, error] if error

        picked << value
      }
      [picked, nil]
    end

    def one_of(field, raw)
      wanted  = raw.to_s.strip
      choices = field[:choices]
      return [wanted, nil] if choices.blank? || wanted.empty?

      found = choices.find { |c| c.casecmp?(wanted) }
      return [found, nil] if found

      [nil, "#{field[:label]}: #{wanted.inspect} isn't one of the options"]
    end

    def search_value(raw)
      picks = Array.wrap(raw.is_a?(Hash) ? [raw] : raw).filter_map { |pick|
        next unless pick.respond_to?(:to_h)

        pick = pick.to_h.stringify_keys
        title = pick["title"].to_s.strip
        next if pick["id"].blank? && title.empty?

        { "id" => pick["id"].presence, "title" => title }
      }
      raw.is_a?(Array) ? picks : picks.first
    end

    TRUTHY = %w[true yes y on 1].freeze

    def truthy?(raw)
      return raw if [true, false].include?(raw)

      TRUTHY.include?(raw.to_s.strip.downcase)
    end

    def number(field, raw)
      text = raw.to_s.strip
      return [nil, nil] if text.empty?

      value = Float(text, exception: false)
      return [nil, "#{field[:label]} takes a number"] if value.nil?

      min, max = field[:min], field[:max]
      if (min && value < min.to_f) || (max && value > max.to_f)
        return [nil, "#{field[:label]} has to be between #{min || "any"} and #{max || "any"}"]
      end

      [(value % 1).zero? ? value.to_i.to_s : value.to_s, nil]
    end

    def time(field, raw, format)
      text = raw.to_s.strip
      return [nil, nil] if text.empty?

      parsed = Time.zone.parse(text) rescue nil
      return [nil, "#{field[:label]}: couldn't read #{text.inspect} as a time"] if parsed.nil?

      [parsed.strftime(format), nil]
    end

    # A colour input always posts #rrggbb; anything else came from somewhere
    # that isn't the form.
    def color(field, raw)
      text = raw.to_s.strip
      return [nil, nil] if text.empty?
      return [text.downcase, nil] if text.match?(/\A#[0-9a-f]{6}\z/i)

      [nil, "#{field[:label]} takes a colour like #4488ff"]
    end
  end
end

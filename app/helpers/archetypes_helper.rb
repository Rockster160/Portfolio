module ArchetypesHelper
  FORM_COLORS = [
    "#fbbf24",
    "#818cf8",
    "#94a3b8",
    "#34d399",
    "#60a5fa",
    "#f87171",
    "#f472b6",
    "#a3e635",
  ].freeze
  MINUS = "−".freeze
  BLANK_OPTION = [["—", ""]].freeze
  NAME_INFO = [
    "Lowercase words joined by _.",
    "It's the exact name you use in Arcana and in attunements.",
  ].join(" ").freeze
  # The shared duration box reads s, m and h, so the note offers those.
  DURATION_INFO = "A number and s, m or h — 15s, 5m, 1h30m.".freeze
  ARMED_INFO = "It runs only while this form or sign holds; leaving it cancels the timer.".freeze
  FROM_INFO = "any = from whatever form it's in".freeze
  # What a name field shows as its example, by what it names.
  NAME_EXAMPLES = {
    trait:       "nap_length",
    enchantment: "sleep",
    form:        "napping",
    shift:       "nap_toggle",
    sign:        "around",
    timer:       "wake",
    method:      "quietFor",
  }.freeze

  TRASH_ICON = (
    '<svg width="17" height="17" viewBox="0 0 24 24" fill="none" stroke="currentColor" ' \
      'stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">' \
      '<path d="M4 7h16M10 11v6M14 11v6M6 7l1 12a2 2 0 0 0 2 2h6a2 2 0 0 0 2-2l1-12M9 7V4h6v3"></path></svg>'
  ).html_safe # rubocop:disable Rails/OutputSafety

  # Deleting lives at the top right of the header, out of the way of the work
  # on the page, and still asks first.
  def ench_delete_button(name, path, confirm:)
    button_to(
      TRASH_ICON, path,
      method:       :delete,
      class:        "ench-back ench-back-icon ench-delete",
      form:         { data: { turbo: false } },
      title:        "Delete #{name}",
      data:         { confirm: confirm },
      "aria-label": "Delete #{name}"
    )
  end

  # What sending this shift would do from where the instance stands, the way
  # the engine picks a route: one from this exact form first, else from any.
  def ench_route_now(spec, object, shift_name)
    shift = spec.shift(shift_name)
    return "" if shift.nil?

    routes_by = shift["routes"].group_by { |route| route["enchantment"] }
    routes_by.filter_map { |enchantment, routes|
      current = object.form_of(enchantment)
      route = routes.find { |item| item["from"] == current }
      route ||= routes.find { |item| item["from"] == "*" }
      next if route.nil?

      move = "#{current} → #{route["to"]}"
      spec.standalone? ? move : "#{enchantment}: #{move}"
    }.join(", ")
  end

  # A trait's current value as its closed row reads it.
  def ench_trait_text(trait)
    raw = trait[:value]
    return "—" if raw.blank?

    case trait[:type]
    when "duration" then ench_duration(raw)
    when "date" then ench_time(raw)
    when "schedule" then Array.wrap(raw).join(" · ")
    else raw.to_s
    end
  end

  # The id a field's label points at, from where it lives in the definition.
  def ench_id(path)
    "ench-#{path.to_s.tr(".", "-")}"
  end

  # A small label above its input, with an optional ⓘ beside it. The ⓘ is a
  # button, so it sits beside the <label> rather than in it.
  def ench_field(label, id: nil, info: nil, css: nil, &)
    title = (
      if id
        label_tag(id, label, class: "ench-field-label")
      else
        tag.span(label, class: "ench-field-label")
      end
    )
    note = info ? render("app_devices/info", label: label, text: info) : "".html_safe
    tag.div(class: ["ench-field", css].compact.join(" ")) {
      tag.div(title + note, class: "ench-field-head") + capture(&)
    }
  end

  # A panel setting row: its label on the left, the control on the right.
  def ench_setting(label, id: nil, info: nil, &)
    title = (
      if id
        label_tag(id, label, class: "panel-setting-title")
      else
        tag.span(label, class: "panel-setting-title")
      end
    )
    note = info ? render("app_devices/info", label: label, text: info) : "".html_safe
    tag.div(class: "panel-setting ench-setting") {
      tag.span(title + note, class: "panel-setting-text") + capture(&)
    }
  end

  # A column heading over rows of compact inputs, which carry aria-labels instead.
  def ench_heading(label, info: nil)
    note = info ? render("app_devices/info", label: label, text: info) : "".html_safe
    tag.span(class: "ench-field-head") { tag.span(label, class: "ench-field-label") + note }
  end

  def ench_color(form, index)
    form&.dig("color").presence || FORM_COLORS[index.to_i % FORM_COLORS.length]
  end

  def ench_form_colors(spec)
    spec.enchantments.each_with_object({}) { |enchantment, map|
      enchantment["forms"].each_with_index { |form, index|
        map[form["name"]] = ench_color(form, index)
      }
    }
  end

  # What a duration field shows: seconds as "1h 30m", a trait's name as itself.
  def ench_duration(raw)
    raw.is_a?(::Integer) ? ::Enchantments::Duration.format(raw) : raw.to_s
  end

  def ench_ago(time)
    time = ench_parse(time)
    return "" if time.nil?

    seconds = (::Time.current - time).to_i.clamp(0, nil)
    days, rest = seconds.divmod(86_400)
    return "#{days}d #{rest / 3_600}h".delete_suffix(" 0h") if days.positive?

    ::Enchantments::Duration.format(rest)
  end

  def ench_time(time)
    time = ench_parse(time)
    return "" if time.nil?

    clock = time.strftime("%-l:%M %p")
    time.to_date == ::Time.current.to_date ? clock : "#{time.strftime("%a")} #{clock}"
  end

  def ench_parse(time)
    return nil if time.blank?
    return time.in_time_zone unless time.is_a?(::String)

    ::Time.zone.parse(time)
  rescue ::ArgumentError
    nil
  end

  def ench_offset(sign, amount)
    "#{sign == "-" ? MINUS : "+"} #{ench_duration(amount)}"
  end

  def ench_describe_at(timer)
    at = timer["at"] || {}
    text = at["from"].to_s
    text += " #{ench_offset(at["sign"], at["amount"])}" if at["amount"]
    text += ", gap #{ench_duration(at["gap"])}" if at["gap"]
    fallback = at["fallback"]
    text += ", or entered #{ench_offset(fallback["sign"], fallback["amount"])}" if fallback
    text
  end

  def ench_describe_timer(timer)
    text = ench_describe_at(timer)
    text += ", every #{ench_duration(timer["every"])}" if timer["every"]
    text += ", each time" if timer["each_slot"]
    text += " · only when #{timer["only_when"]}" if timer["only_when"]
    text += " · sends #{timer["send"]}" if timer["send"]
    text += " · shows progress" if timer["progress"]
    text
  end

  # A schema signature with its types picked out the way the Arcana editor does.
  def ench_signature(row, archetype_name)
    owner = (
      row.singleton ? "<span class=\"ench-ty\">#{ERB::Util.html_escape(archetype_name)}</span>" : ""
    )
    call = "#{owner}.#{ERB::Util.html_escape(row.name)}"
    call += "(#{ench_args_html(row.args)})" if row.args.present?
    call.html_safe # rubocop:disable Rails/OutputSafety
  end

  def ench_arcana_lines(code)
    ::Arcana::Parser.from_code(code.to_s)
  rescue ::StandardError
    []
  end

  # An argument as the editor's input box shows it: a string without its
  # quotes, a variable's name marked as a reference.
  def ench_arcana_arg(arg)
    text = arg.is_a?(::Hash) ? arg.to_json : arg.to_s
    return [text[1..-2].gsub('\\"', '"'), false] if text.match?(/\A".*"\z/m)

    [text, text.match?(/\A[_a-z]\w*\z/) && !text.in?(["true", "false", "nil", "null"])]
  end

  def ench_form_groups(spec, target: false)
    spec.enchantments.map { |enchantment|
      forms = enchantment["forms"].pluck("name")
      [enchantment["name"], forms.map { |form| [form, target ? "is:#{form}" : form] }]
    }
  end

  def ench_sign_group(spec, prefix: "")
    ["signs", spec.signs.pluck("name").map { |name| [name, "#{prefix}#{name}"] }]
  end

  # Forms and signs, for "armed while" and "only when".
  def ench_condition_options(spec, selected)
    groups = ench_form_groups(spec)
    groups << ench_sign_group(spec) if spec.signs.any?
    options_for_select(BLANK_OPTION, "") + grouped_options_for_select(groups, selected.to_s)
  end

  # What a sign's part reads: one of this archetype's forms or signs.
  def ench_target_options(spec, part)
    selected = part && (part["is"].present? ? "is:#{part["is"]}" : "sign:#{part["sign"]}")
    groups = ench_form_groups(spec, target: true)
    groups << ench_sign_group(spec, prefix: "sign:") if spec.signs.any?
    blank = part ? "".html_safe : options_for_select(BLANK_OPTION, "")
    blank + grouped_options_for_select(groups, selected)
  end

  def ench_enchantment_forms(spec, enchantment_name)
    spec.enchantment(enchantment_name)&.dig("forms").to_a.pluck("name")
  end

  def ench_from_options(spec, enchantment_name, selected)
    forms = enchantment_name ? ench_enchantment_forms(spec, enchantment_name) : spec.form_names
    options_for_select([["any", "*"]] + forms.map { |form| [form, form] }, selected)
  end

  def ench_to_options(spec, enchantment_name, selected)
    return grouped_options_for_select(ench_form_groups(spec), selected) if enchantment_name.nil?

    options_for_select(ench_enchantment_forms(spec, enchantment_name), selected)
  end

  def ench_method_signature(spell)
    found = spell&.attunement.to_s.match(::Spell.sigil_regex)
    return ["", "Any"] if found.nil?

    [found[:args].to_s.strip, found[:into].presence || "Any"]
  end
end

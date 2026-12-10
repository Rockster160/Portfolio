# How each part of a Jil class reads as a closed row on the class and machine
# pages, before it's tapped open into its form.
module JilClassRowsHelper
  # Arguments with their types picked out: `Numeric:Minutes` shows Numeric as a type.
  def sm_args_html(args)
    ERB::Util.html_escape(args.to_s).gsub(/(?<![\w:"&])([A-Z][A-Za-z]*)/) {
      "<span class=\"sm-ty\">#{::Regexp.last_match(1)}</span>"
    }.html_safe # rubocop:disable Rails/OutputSafety
  end

  # The button that opens a section's add form.
  def sm_add_button(key, label)
    tag.button(
      label,
      type:            :button,
      class:           "sm-add",
      data:            { sm_toggle: key },
      "aria-expanded": false,
    )
  end

  # A value's default as it reads in its row.
  def sm_default_text(value)
    default = value["default"]
    case value["type"]
    when "duration" then default ? sm_duration(default) : nil
    when "schedule" then Array.wrap(default).join(" · ").presence
    when "date" then default && sm_parse(default)&.strftime("%b %-d, %-l:%M %p")
    when "boolean" then default.to_s
    else default.to_s.presence
    end
  end

  # A check's part as it reads on a chip: `sleep is napping`, `around for 2m`.
  def sm_part_text(spec, part)
    text = (
      if part["is"].present?
        owner = part["instance"].presence || (spec.standalone? ? nil : spec.machine_of(part["is"]))
        [owner, "is", part["is"]].compact.join(" ")
      else
        [part["instance"], part["check"]].compact_blank.join(" ")
      end
    )
    text = "#{text} for #{sm_duration(part["held"])}" if part["held"]
    part["not"] ? "not #{text}" : text
  end

  def sm_route_text(route)
    "#{route["from"] == "*" ? "any" : route["from"]} → #{route["to"]}"
  end

  # The app's duration box: typed shorthand with a readback under it, sent as
  # whole seconds. `names` are duration values it may name instead, sent as the
  # name so the timer follows the value.
  def sm_duration_input(id:, label:, value:, field: nil, names: [], css: nil, autosubmit: false)
    input = tag.input(
      type:           :text,
      id:             id,
      class:          ["sm-input", "sm-mono", "sm-duration-input", css].compact.join(" "),
      value:          value.is_a?(::String) ? value : nil,
      autocomplete:   :off,
      autocapitalize: :off,
      spellcheck:     false,
      list:           names.any? ? "sm-duration-names" : nil,
      "aria-label":   label,
      data:           {
        sm_field:      field,
        sm_duration:   "",
        sm_seconds:    value.is_a?(::Integer) ? value : nil,
        sm_names:      names.join(" ").presence,
        sm_autosubmit: autosubmit ? "" : nil,
      }.compact,
    )
    tag.span(class: "sm-duration") {
      input + tag.span(class: "byte-arg-read", "aria-live": "polite")
    }
  end

  def sm_duration_names(spec)
    spec.values.select { |value| value["type"] == "duration" }.pluck("name")
  end
end

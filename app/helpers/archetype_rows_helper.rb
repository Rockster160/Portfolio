# How each part of an archetype reads as a closed row on the archetype and
# enchantment pages, before it's tapped open into its form.
module ArchetypeRowsHelper
  # Arguments with their types picked out: `Numeric:Minutes` shows Numeric as a type.
  def ench_args_html(args)
    ERB::Util.html_escape(args.to_s).gsub(/(?<![\w:"&])([A-Z][A-Za-z]*)/) {
      "<span class=\"ench-ty\">#{::Regexp.last_match(1)}</span>"
    }.html_safe # rubocop:disable Rails/OutputSafety
  end

  # The button that opens a section's add form.
  def ench_add_button(key, label)
    tag.button(
      label,
      type:            :button,
      class:           "ench-add",
      data:            { ench_toggle: key },
      "aria-expanded": false,
    )
  end

  # A trait's default as it reads in its row.
  def ench_default_text(trait)
    default = trait["default"]
    case trait["type"]
    when "duration" then default ? ench_duration(default) : nil
    when "schedule" then Array.wrap(default).join(" · ").presence
    when "date" then default && ench_parse(default)&.strftime("%b %-d, %-l:%M %p")
    when "boolean" then default.to_s
    else default.to_s.presence
    end
  end

  # A sign's part as it reads on a chip: `sleep is napping`, `around for 2m`.
  def ench_part_text(spec, part)
    text = (
      if part["is"].present?
        owner = part["instance"].presence
        owner ||= spec.enchantment_of(part["is"]) unless spec.standalone?
        [owner, "is", part["is"]].compact.join(" ")
      else
        [part["instance"], part["sign"]].compact_blank.join(" ")
      end
    )
    text = "#{text} for #{ench_duration(part["held"])}" if part["held"]
    part["not"] ? "not #{text}" : text
  end

  def ench_route_text(route)
    "#{route["from"] == "*" ? "any" : route["from"]} → #{route["to"]}"
  end

  # The app's duration box: typed shorthand with a readback under it, sent as
  # whole seconds. `names` are duration traits it may name instead, sent as the
  # name so the timer follows the trait.
  def ench_duration_input(id:, label:, value:, field: nil, names: [], css: nil, autosubmit: false)
    input = tag.input(
      type:           :text,
      id:             id,
      class:          ["ench-input", "ench-mono", "ench-duration-input", css].compact.join(" "),
      value:          value.is_a?(::String) ? value : nil,
      autocomplete:   :off,
      autocapitalize: :off,
      spellcheck:     false,
      list:           names.any? ? "ench-duration-names" : nil,
      "aria-label":   label,
      data:           {
        ench_field:      field,
        ench_duration:   "",
        ench_seconds:    value.is_a?(::Integer) ? value : nil,
        ench_names:      names.join(" ").presence,
        ench_autosubmit: autosubmit ? "" : nil,
      }.compact,
    )
    tag.span(class: "ench-duration") {
      input + tag.span(class: "familiar-arg-read", "aria-live": "polite")
    }
  end

  def ench_duration_names(spec)
    spec.traits.select { |trait| trait["type"] == "duration" }.pluck("name")
  end
end

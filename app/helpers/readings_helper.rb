module ReadingsHelper
  def reading_value_text(reading)
    return "" if reading.nil?

    case reading.kind.to_sym
    when :number then reading_number_text(reading)
    when :boolean then reading.value ? "Yes" : "No"
    when :state then reading.value
    when :point then reading.value.map { |part| part.round(5) }.join(", ")
    end
  end

  def reading_number_text(reading)
    amount = reading.value.round(2).to_s.delete_suffix(".0")
    [amount, reading.reading_key.unit].compact_blank.join(" ")
  end

  # Where a key's rule comes from, when it is set on a prefix rather than on
  # the key itself.
  def reading_rule_text(key, rules)
    covering = rules.select { |candidate| candidate.covers?(key.key) }
    rule = covering.max_by { |candidate| candidate.pattern.length }
    return "Keep every reading" if rule.nil?
    return rule.label if rule.pattern == key.key

    "#{rule.label} · from #{rule.pattern}"
  end

  def reading_writer_link(key)
    case key.writer
    when ::Spell then link_to(key.writer.name, arcana_spell_path(key.writer))
    when ::ApiKey then link_to("API key: #{key.writer.name.presence || "unnamed"}", api_keys_path)
    end
  end

  # Keys grouped under their first segment, each shown by the rest of its path.
  def reading_key_groups(keys)
    keys.group_by { |key| key.key.split(".").first }
  end
end

module Familiar
  # An event's measurements, changed by name. A logged meal's Calories is the
  # total of its Items, so new items move the total with them unless a total
  # was given as well.
  module EventData
    module_function

    def merge(data, changes)
      data    = data.to_h.deep_stringify_keys
      changes = changes.to_h.deep_stringify_keys.to_h { |key, value|
        [key, data[key].is_a?(Hash) ? named(value) : value]
      }
      merged  = data.merge(changes)
      items   = merged["Items"]
      return merged unless changes.key?("Items") && !changes.key?("Calories")
      return merged unless items.is_a?(Hash) && data.key?("Calories")

      total = items.values.sum(&:to_f)
      merged.merge("Calories" => total == total.to_i ? total.to_i : total)
    end

    # Items sent as a list, `[{"name": "Salmon", "Calories": 300}]`, put back
    # in the `{"Salmon": 300}` shape the event keeps them in.
    def named(value)
      return value unless value.is_a?(Array) && value.all?(Hash)

      value.to_h { |row|
        amount = row.values.find { |part| part.is_a?(Numeric) }
        name   = row.values.find { |part| !part.is_a?(Numeric) }
        [name.to_s, amount]
      }
    end

    def phrase(value)
      value.is_a?(Hash) ? value.map { |item, amount| "#{item} #{amount}" }.join(", ") : value.to_s
    end
  end
end

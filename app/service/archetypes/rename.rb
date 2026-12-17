module Archetypes
  # Renaming a form, sign, shift, trait, timer or enchantment in the editor
  # also renames every place the definition reads it, so the definition stays
  # valid after one field changes. A part that reads another instance is left
  # alone: its names belong to that instance's archetype.
  class Rename
    KINDS = [:form, :sign, :shift, :trait, :timer, :enchantment].freeze

    def self.call(definition, kind:, from:, to:)
      new(definition, kind.to_s.to_sym, from.to_s, to.to_s).call
    end

    def initialize(definition, kind, from, to)
      @definition = definition.to_h.deep_stringify_keys.deep_dup
      @kind = kind
      @from = from
      @to = to
    end

    def call
      return @definition if @from.blank? || @to.blank? || @from == @to || !@kind.in?(KINDS)

      send(:"rename_#{@kind}")
      @definition
    end

    private

    def list(key)
      Array.wrap(@definition[key])
    end

    def swap(hash, key)
      hash[key] = @to if hash.is_a?(::Hash) && hash[key] == @from
    end

    def rename_form
      list("enchantments").each { |enchantment|
        Array.wrap(enchantment["forms"]).each { |form| swap(form, "name") }
      }
      list("shifts").each { |shift|
        Array.wrap(shift["routes"]).each { |route|
          swap(route, "from")
          swap(route, "to")
        }
      }
      local_parts.each { |part| swap(part, "is") }
      rename_condition
    end

    def rename_sign
      list("signs").each { |sign| swap(sign, "name") }
      local_parts.each { |part| swap(part, "sign") }
      rename_condition
    end

    def rename_condition
      list("timers").each { |timer|
        swap(timer, "while")
        swap(timer, "only_when")
      }
      hearth_choices.each { |choice| swap(choice, "when") }
      hearth("effects").each { |effect|
        swap(effect, "on")
        swap(effect, "off")
      }
    end

    def rename_shift
      list("shifts").each { |shift| swap(shift, "name") }
      list("timers").each { |timer| swap(timer, "send") }
      hearth_steps.each { |step| swap(step, "shift") }
    end

    def rename_trait
      list("traits").each { |trait| swap(trait, "name") }
      list("timers").each { |timer|
        at = timer["at"] || {}
        swap(at, "from")
        swap(at, "amount")
        swap(at, "gap")
        swap(at["fallback"], "amount")
        swap(timer, "every")
      }
      hearth_steps.each { |step|
        traits = step["traits"]
        next unless traits.is_a?(::Hash)

        step["traits"] = traits.to_h { |name, value|
          [name == @from ? @to : name, value == "+#{@from}" ? "+#{@to}" : value]
        }
      }
    end

    def rename_timer
      list("timers").each { |timer|
        swap(timer, "name")
        swap(timer["at"], "from")
      }
      hearth("effects").each { |effect| swap(effect, "timer") }
    end

    def rename_enchantment
      list("enchantments").each { |enchantment| swap(enchantment, "name") }
      list("shifts").each { |shift|
        Array.wrap(shift["routes"]).each { |route| swap(route, "enchantment") }
      }
    end

    # What an instance's hearth block (Enchantments::Definition, `local`)
    # names: its presses' choices, its triggers and its effects.
    def hearth(key)
      local = @definition["local"]
      local.is_a?(::Hash) ? Array.wrap(local[key]) : []
    end

    def hearth_choices
      hearth("presses").flat_map { |press| Array.wrap(press["choose"]) }
    end

    # A trigger that moves another instance names that instance's shifts.
    def hearth_steps
      hearth_choices + hearth("triggers").select { |trigger| trigger["instance"].blank? }
    end

    def local_parts
      list("signs").flat_map { |sign| Array.wrap(sign["parts"]) }.select { |part|
        part["instance"].blank?
      }
    end
  end
end

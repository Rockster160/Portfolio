module JilClasses
  # Renaming a state, check, event, value, timer or machine in the editor also
  # renames every place the definition reads it, so the definition stays valid
  # after one field changes. A part that reads another instance is left alone:
  # its names belong to that instance's class.
  class Rename
    KINDS = [:state, :check, :event, :value, :timer, :machine].freeze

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

    def rename_state
      list("machines").each { |machine|
        Array.wrap(machine["states"]).each { |state| swap(state, "name") }
      }
      list("events").each { |event|
        Array.wrap(event["routes"]).each { |route|
          swap(route, "from")
          swap(route, "to")
        }
      }
      local_parts.each { |part| swap(part, "is") }
      rename_condition
    end

    def rename_check
      list("checks").each { |check| swap(check, "name") }
      local_parts.each { |part| swap(part, "check") }
      rename_condition
    end

    def rename_condition
      list("timers").each { |timer|
        swap(timer, "while")
        swap(timer, "only_when")
      }
    end

    def rename_event
      list("events").each { |event| swap(event, "name") }
      list("timers").each { |timer| swap(timer, "send") }
    end

    def rename_value
      list("values").each { |value| swap(value, "name") }
      list("timers").each { |timer|
        at = timer["at"] || {}
        swap(at, "from")
        swap(at, "amount")
        swap(at, "gap")
        swap(at["fallback"], "amount")
        swap(timer, "every")
      }
    end

    def rename_timer
      list("timers").each { |timer|
        swap(timer, "name")
        swap(timer["at"], "from")
      }
    end

    def rename_machine
      list("machines").each { |machine| swap(machine, "name") }
      list("events").each { |event|
        Array.wrap(event["routes"]).each { |route| swap(route, "machine") }
      }
    end

    def local_parts
      list("checks").flat_map { |check| Array.wrap(check["parts"]) }.select { |part|
        part["instance"].blank?
      }
    end
  end
end

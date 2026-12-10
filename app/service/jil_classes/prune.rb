module JilClasses
  # Removing a state, check, event, value, timer or machine in the editor also
  # removes whatever only made sense with it: the routes into and out of a
  # state, the parts reading it, the timers armed while it held. A setting
  # that merely mentioned it falls back to having none.
  class Prune
    KINDS = [:state, :check, :event, :value, :timer, :machine].freeze

    def self.call(definition, kind:, name:)
      new(definition, kind.to_s.to_sym, name.to_s).call
    end

    def initialize(definition, kind, name)
      @definition = definition.to_h.deep_stringify_keys.deep_dup
      @kind = kind
      @name = name
    end

    def call
      return @definition if @name.blank? || !@kind.in?(KINDS)

      send(:"prune_#{@kind}", @name)
      @definition
    end

    private

    def list(key)
      @definition[key] = Array.wrap(@definition[key])
    end

    def prune_machine(name)
      machine = list("machines").find { |item| item["name"] == name }
      Array.wrap(machine&.dig("states")).each { |state| prune_state(state["name"]) }
      list("machines").reject! { |item| item["name"] == name }
    end

    def prune_state(name)
      list("machines").each { |machine|
        machine["states"] = Array.wrap(machine["states"]).reject { |state| state["name"] == name }
      }
      list("events").each { |event|
        event["routes"] = Array.wrap(event["routes"]).reject { |route|
          route["from"] == name || route["to"] == name
        }
      }
      list("events").reject! { |event| event["routes"].empty? }
      drop_parts { |part| part["is"] == name }
      drop_condition(name)
    end

    def prune_check(name)
      list("checks").reject! { |check| check["name"] == name }
      drop_parts { |part| part["check"] == name }
      drop_condition(name)
    end

    def prune_event(name)
      list("events").reject! { |event| event["name"] == name }
      list("timers").each { |timer| timer.delete("send") if timer["send"] == name }
    end

    def prune_value(name)
      list("values").reject! { |value| value["name"] == name }
      list("timers").each { |timer|
        at = timer["at"] ||= {}
        if at["from"] == name
          at["from"] = "entered"
          timer.delete("each_slot")
        end
        at.delete("amount") if at["amount"] == name
        at.delete("gap") if at["gap"] == name
        at.delete("fallback") if at.dig("fallback", "amount") == name
        timer.delete("every") if timer["every"] == name
      }
    end

    def prune_timer(name)
      list("timers").reject! { |timer| timer["name"] == name }
      list("timers").each { |timer|
        timer["at"]["from"] = "entered" if timer.dig("at", "from") == name
      }
    end

    # Parts reading what's gone go, and so does a check left with none.
    def drop_parts(&)
      emptied = []
      list("checks").each { |check|
        parts = Array.wrap(check["parts"])
        check["parts"] = parts.reject { |part| part["instance"].blank? && yield(part) }
        emptied << check["name"] if parts.any? && check["parts"].empty?
      }
      emptied.each { |check| prune_check(check) }
    end

    # Timers armed while it held go; one only waiting on it no longer waits.
    def drop_condition(name)
      gone = list("timers").select { |timer| timer["while"] == name }.pluck("name")
      gone.each { |timer| prune_timer(timer) }
      list("timers").each { |timer| timer.delete("only_when") if timer["only_when"] == name }
    end
  end
end

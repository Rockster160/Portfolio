module Archetypes
  # Removing a form, sign, shift, trait, timer or enchantment in the editor
  # also removes whatever only made sense with it: the routes into and out of
  # a form, the parts reading it, the timers armed while it held. A setting
  # that merely mentioned it falls back to having none.
  class Prune
    KINDS = [:form, :sign, :shift, :trait, :timer, :enchantment].freeze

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

    def prune_enchantment(name)
      enchantment = list("enchantments").find { |item| item["name"] == name }
      Array.wrap(enchantment&.dig("forms")).each { |form| prune_form(form["name"]) }
      list("enchantments").reject! { |item| item["name"] == name }
    end

    def prune_form(name)
      list("enchantments").each { |enchantment|
        enchantment["forms"] = Array.wrap(enchantment["forms"]).reject { |form|
          form["name"] == name
        }
      }
      list("shifts").each { |shift|
        shift["routes"] = Array.wrap(shift["routes"]).reject { |route|
          route["from"] == name || route["to"] == name
        }
      }
      list("shifts").reject! { |shift| shift["routes"].empty? }
      drop_parts { |part| part["is"] == name }
      drop_condition(name)
    end

    def prune_sign(name)
      list("signs").reject! { |sign| sign["name"] == name }
      drop_parts { |part| part["sign"] == name }
      drop_condition(name)
    end

    def prune_shift(name)
      list("shifts").reject! { |shift| shift["name"] == name }
      list("timers").each { |timer| timer.delete("send") if timer["send"] == name }
    end

    def prune_trait(name)
      list("traits").reject! { |trait| trait["name"] == name }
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

    # Parts reading what's gone go, and so does a sign left with none.
    def drop_parts(&)
      emptied = []
      list("signs").each { |sign|
        parts = Array.wrap(sign["parts"])
        sign["parts"] = parts.reject { |part| part["instance"].blank? && yield(part) }
        emptied << sign["name"] if parts.any? && sign["parts"].empty?
      }
      emptied.each { |sign| prune_sign(sign) }
    end

    # Timers armed while it held go; one only waiting on it no longer waits.
    def drop_condition(name)
      gone = list("timers").select { |timer| timer["while"] == name }.pluck("name")
      gone.each { |timer| prune_timer(timer) }
      list("timers").each { |timer| timer.delete("only_when") if timer["only_when"] == name }
    end
  end
end

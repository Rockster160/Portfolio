module Archetypes
  # An archetype's definition written out as Arcana-style lines, for copying
  # into a note or another account. Each enchantment holds its forms, the
  # shifts that move only it and the timers armed while one of its forms
  # holds; the rest sit on the archetype.
  class CopyText
    def initialize(archetype)
      @archetype = archetype
      @spec = archetype.spec
      @taken = ::Hash.new(0)
    end

    def text
      lines = [opening(0, @archetype.name, "Archetype.define", @archetype.name, @archetype.kind)]
      lines.concat(@spec.traits.map { |trait| trait_line(trait) })
      @spec.enchantments.each { |enchantment| lines.concat(enchantment_lines(enchantment)) }
      cross_shifts.each { |shift| lines.concat(shift_lines(1, "ArchetypeData", shift)) }
      archetype_timers.each { |timer| lines.concat(timer_lines(1, "ArchetypeData", timer)) }
      @spec.signs.each { |sign| lines.concat(sign_lines(sign)) }
      @spec.arcana_runes.each { |method|
        args = [method["name"], method["spell"], method["on"]]
        lines << line(1, method["name"], "ArchetypeData.method", *args)
      }
      lines << "})::Archetype"
      lines.join("\n")
    end

    private

    def trait_line(trait)
      args = [trait["name"], trait["type"], default_text(trait)]
      line(1, trait["name"], "ArchetypeData.trait", *args)
    end

    def enchantment_lines(enchantment)
      name = enchantment["name"]
      forms = enchantment["forms"].pluck("name")
      lines = [opening(1, name, "ArchetypeData.enchantment", name)]
      enchantment["forms"].each { |form|
        args = [form["name"], form["start"] == true]
        lines << line(2, form["name"], "EnchantmentData.form", *args, into: :EnchantmentData)
      }
      enchantment_shifts(name).each { |shift|
        lines.concat(shift_lines(2, "EnchantmentData", shift))
      }
      @spec.timers.select { |timer| timer["while"].in?(forms) }.each { |timer|
        lines.concat(timer_lines(2, "EnchantmentData", timer))
      }
      lines << "  })::ArchetypeData"
    end

    def enchantment_shifts(name)
      @spec.shifts.select { |shift| shift["routes"].pluck("enchantment").uniq == [name] }
    end

    def cross_shifts
      @spec.shifts.reject { |shift| shift["routes"].pluck("enchantment").uniq.length == 1 }
    end

    def archetype_timers
      @spec.timers.reject { |timer| @spec.form?(timer["while"]) }
    end

    def shift_lines(depth, owner, shift)
      cooldown = shift["cooldown"] ? duration(shift["cooldown"]) : nil
      lines = [opening(depth, shift["name"], "#{owner}.shift", shift["name"], cooldown)]
      shift["routes"].each { |route|
        args = [route["enchantment"], route["from"], route["to"]]
        lines << line(depth + 1, "route", "Route.new", *args, into: :Route)
      }
      lines << "#{pad(depth)}})::#{owner}"
    end

    def timer_lines(depth, owner, timer)
      at = timer["at"]
      fallback = at["fallback"]
      setting = ->(name, method, *args) {
        line(depth + 1, name, "TimerData.#{method}", *args, into: :TimerData)
      }
      lines = [opening(depth, timer["name"], "#{owner}.timer", timer["name"], timer["while"])]
      lines << setting.call("at", :at, at["from"], at["sign"], amount(at["amount"]))
      lines << setting.call("gap", :gap, amount(at["gap"])) if at["gap"]
      if fallback
        lines << setting.call("fallback", :fallback, fallback["sign"], amount(fallback["amount"]))
      end
      lines << setting.call("every", :every, amount(timer["every"])) if timer["every"]
      lines << setting.call("each", :eachSlot, true) if timer["each_slot"]
      lines << setting.call("when", :onlyWhen, timer["only_when"]) if timer["only_when"]
      lines << setting.call("send", :send, timer["send"]) if timer["send"]
      lines << setting.call("progress", :showProgress, true) if timer["progress"]
      lines << "#{pad(depth)}})::#{owner}"
    end

    def sign_lines(sign)
      lines = [opening(1, sign["name"], "ArchetypeData.sign", sign["name"], sign["mode"])]
      sign["parts"].each { |part|
        kind, target = part["is"].present? ? ["is", part["is"]] : ["sign", part["sign"]]
        held = part["held"] && duration(part["held"])
        args = [target, part["instance"], held, part["not"] == true]
        lines << line(2, "part", "Sign.#{kind}", *args, into: :Sign)
      }
      lines << "  })::ArchetypeData"
    end

    def default_text(trait)
      default = trait["default"]
      case trait["type"]
      when "duration" then default && duration(default)
      when "schedule" then Array.wrap(default).join(" ")
      else default
      end
    end

    def amount(raw)
      raw.is_a?(::Integer) ? duration(raw) : raw
    end

    def duration(seconds)
      ::Enchantments::Duration.exact(seconds)
    end

    def line(depth, name, call, *args, into: :ArchetypeData)
      "#{pad(depth)}#{var(name)} = #{call}(#{quoted(args)})::#{into}"
    end

    # The first line of a call whose last argument is a block of lines.
    def opening(depth, name, call, *args)
      "#{pad(depth)}#{var(name)} = #{call}(#{quoted(args)}, {"
    end

    def quoted(args)
      args.map { |arg| q(arg) }.join(", ")
    end

    def pad(depth)
      "  " * depth
    end

    # A camelCase variable name, numbered when one is already taken.
    def var(name)
      base = name.to_s.camelize(:lower).gsub(/\W/, "").presence || "item"
      @taken[base] += 1
      @taken[base] == 1 ? base : "#{base}#{@taken[base]}"
    end

    def q(value)
      case value
      when nil then "nil"
      when true, false, ::Numeric then value.to_s
      else value.to_s.to_json
      end
    end
  end
end

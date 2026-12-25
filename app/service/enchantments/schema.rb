module Enchantments
  # The schema.txt block for each of a person's archetypes, so the Arcana
  # editor offers `Pet.find` and `whisper.nap_toggle!` like any built-in. Every
  # line carries a `//` note saying what it reads or does and where it comes
  # from, which the editor shows beside the method.
  class Schema
    def self.for(user)
      return "" if user.nil?

      user.archetypes.order(:name).map { |archetype| new(archetype).text }.join
    end

    def initialize(archetype)
      @archetype = archetype
      @spec = archetype.spec
      @name = archetype.name
      @spells = archetype.user.spells.active.enabled.sigils.index_by(&:name)
    end

    def text
      lines = ["[#{@name}]"]
      lines.concat(finders)
      lines.concat(enchantment_lines)
      lines.concat(sign_lines)
      lines.concat(shift_lines)
      lines.concat(trait_lines)
      lines.concat(timer_lines)
      lines.concat(method_lines)
      lines << "  .name::String // This #{@name}'s name."
      lines << "  .destroy!::Boolean // Deletes this #{@name} and cancels its timers."
      "#{lines.join("\n")}\n"
    end

    private

    def finders
      [
        "  #find(String:Name)::#{@name} // The #{@name} with this name.",
        "  #create(String:Name)::#{@name} // A new #{@name}, every enchantment in its first form.",
        "  #all::Array // Every #{@name}.",
      ]
    end

    def enchantment_lines
      @spec.enchantments.flat_map { |enchantment|
        name = enchantment["name"]
        forms = enchantment["forms"].pluck("name")
        label = @spec.standalone? ? "this #{@name}" : "the #{name} enchantment"
        [
          "  .#{@spec.form_getter(name)}::String // #{label.upcase_first}'s form right now, by name: #{list(forms)}.",
          "  .#{@spec.since_getter(name)}::Date // When #{label} last changed form.",
        ] + forms.map { |form|
          "  .#{form}?::Boolean // True while #{@spec.standalone? ? "it" : name} is #{form}."
        }
      }
    end

    def sign_lines
      @spec.signs.map { |sign|
        "  .#{sign["name"]}?::Boolean // Sign #{sign["name"]}: #{describe_sign(sign)}."
      }
    end

    def shift_lines
      lines = @spec.shifts.map { |shift|
        routes = shift["routes"].map { |route|
          "#{route["from"] == "*" ? "any" : route["from"]} → #{route["to"]}"
        }
        "  .#{shift["name"]}!::Boolean // Sends #{shift["name"]}: #{routes.join(", ")}. False when it can't happen from here, and nothing changes."
      }
      if @spec.shifts.any?
        lines << "  .shift!(#{options(@spec.shifts.pluck("name"))})::Boolean // Sends the shift with this name; for when the name is in a variable."
      end
      lines
    end

    def trait_lines
      lines = @spec.traits.flat_map { |trait|
        name = trait["name"]
        type, note = arcana_type(trait)
        [
          "  .#{name}::#{type} // Trait #{name}#{note}. Default #{describe_default(trait)}.",
          "  .#{name}!(#{setter_arg(trait)})::#{@name} // Changes #{name} for this #{@name} until reset!; timers measured from it move with it.",
        ]
      }
      if @spec.traits.any?
        lines << "  .reset!(#{options(@spec.traits.pluck("name"))})::#{@name} // Puts a trait back to the archetype's default."
      end
      lines
    end

    def timer_lines
      names = @spec.timers.pluck("name")
      return [] if names.empty?

      opts = options(names)
      [
        "  .timer(#{opts})::Date // When this timer next comes due, or nothing when it isn't running.",
        "  .setTimer!(#{opts} BR Date)::Boolean // Moves this run of the timer to the given time.",
        "  .moveTimer!(#{opts} BR Numeric:Minutes)::Boolean // Moves this run of the timer later (or earlier, negative).",
        "  .skipTimer!(#{opts})::Boolean // Passes over its next time, or a scheduled one that's overdue; a timer that isn't running passes over its first.",
        "  .restartTimer!(#{opts})::Boolean // Measures the timer from now, as if what it waits on had just begun.",
      ]
    end

    def method_lines
      @spec.arcana_runes.filter_map { |method|
        spell = @spells[method["spell"]]
        next if spell.nil?

        match = spell.attunement.to_s.match(::Spell.sigil_regex)
        args = match && match[:args].to_s.strip
        cast = (match && match[:into]) || "Any"
        singleton = method["on"] == "class"
        note = spell.description.presence || (
          if singleton
            "Runs the #{spell.name} spell"
          else
            "Runs the #{spell.name} spell with Keyword Self as this #{@name}"
          end
        )
        "  #{singleton ? "#" : "."}#{method["name"]}(#{args})::#{cast} // #{note.squish}"
      }
    end

    def describe_sign(sign)
      joiner = sign["mode"] == "any" ? " or " : " and "
      sign["parts"].map { |part|
        target = part["instance"].present? ? "#{part["instance"]} " : ""
        text = part["is"].present? ? "#{target}#{part["is"]}" : "#{target}#{part["sign"]}"
        text = "#{text} for #{Duration.format(part["held"])}" if part["held"]
        part["not"] ? "not #{text}" : text
      }.join(joiner)
    end

    def arcana_type(trait)
      case trait["type"]
      when "duration" then ["Numeric", " in minutes"]
      when "schedule" then ["Array", ", times of day as HH:MM"]
      when "date" then ["Date", ""]
      when "number" then ["Numeric", ""]
      when "boolean" then ["Boolean", ""]
      else ["String", ""]
      end
    end

    def setter_arg(trait)
      case trait["type"]
      when "duration" then "Numeric|String:Minutes"
      when "schedule" then "String|Array:Times"
      when "date" then "Date"
      when "number" then "Numeric"
      when "boolean" then "Boolean"
      else "String"
      end
    end

    def describe_default(trait)
      default = trait["default"]
      return "none" if default.blank? && default != false

      case trait["type"]
      when "duration" then Duration.format(default)
      when "schedule" then Array.wrap(default).join(" ")
      else default.to_s
      end
    end

    def options(names)
      "[#{names.map { |name| "\"#{name}\"" }.join(" ")}]"
    end

    def list(names)
      names.length > 1 ? "#{names[0..-2].join(", ")} or #{names.last}" : names.first.to_s
    end
  end
end

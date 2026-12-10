module StateMachines
  # The schema.txt block for each of a person's classes, so the Jil editor
  # offers `Pet.find` and `whisper.nap_toggle!` like any built-in. Every line
  # carries a `//` note saying what it reads or does and where it comes from,
  # which the editor shows beside the method.
  class Schema
    def self.for(user)
      return "" if user.nil?

      user.jil_classes.order(:name).map { |klass| new(klass).text }.join
    end

    def initialize(klass)
      @klass = klass
      @spec = klass.spec
      @name = klass.name
      @tasks = klass.user.tasks.active.enabled.functions.index_by(&:name)
    end

    def text
      lines = ["[#{@name}]"]
      lines.concat(finders)
      lines.concat(machine_lines)
      lines.concat(check_lines)
      lines.concat(event_lines)
      lines.concat(value_lines)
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
        "  #create(String:Name)::#{@name} // A new #{@name}, every machine in its first state.",
        "  #all::Array // Every #{@name}.",
      ]
    end

    def machine_lines
      @spec.machines.flat_map { |machine|
        name = machine["name"]
        states = machine["states"].pluck("name")
        label = @spec.standalone? ? "This #{@name}" : "The #{name} machine"
        [
          "  .#{@spec.state_getter(name)}::String // #{label}'s state right now, by name: #{list(states)}.",
          "  .#{@spec.since_getter(name)}::Date // When #{label.downcase.sub(
            /\Athe /,
            "the ",
          )} last changed state.",
        ] + states.map { |state|
          "  .#{state}?::Boolean // True while #{@spec.standalone? ? "it" : name} is #{state}."
        }
      }
    end

    def check_lines
      @spec.checks.map { |check|
        "  .#{check["name"]}?::Boolean // Check #{check["name"]}: #{describe_check(check)}."
      }
    end

    def event_lines
      lines = @spec.events.map { |event|
        routes = event["routes"].map { |route|
          "#{route["from"] == "*" ? "any" : route["from"]} → #{route["to"]}"
        }
        "  .#{event["name"]}!::Boolean // Sends #{event["name"]}: #{routes.join(", ")}. False when it can't happen from here, and nothing changes."
      }
      if @spec.events.any?
        lines << "  .fire!(#{options(@spec.events.pluck("name"))})::Boolean // Sends the event with this name; for when the name is in a variable."
      end
      lines
    end

    def value_lines
      lines = @spec.values.flat_map { |value|
        name = value["name"]
        type, note = jil_type(value)
        [
          "  .#{name}::#{type} // Value #{name}#{note}. Default #{describe_default(value)}.",
          "  .#{name}!(#{setter_arg(value)})::#{@name} // Changes #{name} for this #{@name} until reset!; timers measured from it move with it.",
        ]
      }
      if @spec.values.any?
        lines << "  .reset!(#{options(@spec.values.pluck("name"))})::#{@name} // Puts a value back to the class default."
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
        "  .skipTimer!(#{opts})::Boolean // Passes over its next time; a timer that isn't running passes over its first.",
        "  .restartTimer!(#{opts})::Boolean // Measures the timer from now, as if what it waits on had just begun.",
      ]
    end

    def method_lines
      @spec.jil_methods.filter_map { |method|
        task = @tasks[method["task"]]
        next if task.nil?

        match = task.listener.to_s.match(::Task.func_regex)
        args = match && match[:args].to_s.strip
        cast = (match && match[:cast]) || "Any"
        singleton = method["on"] == "class"
        note = task.description.presence || (
          if singleton
            "Runs the #{task.name} task"
          else
            "Runs the #{task.name} task with Keyword Self as this #{@name}"
          end
        )
        "  #{singleton ? "#" : "."}#{method["name"]}(#{args})::#{cast} // #{note.squish}"
      }
    end

    def describe_check(check)
      joiner = check["mode"] == "any" ? " or " : " and "
      check["parts"].map { |part|
        target = part["instance"].present? ? "#{part["instance"]} " : ""
        text = part["is"].present? ? "#{target}#{part["is"]}" : "#{target}#{part["check"]}"
        text = "#{text} for #{Duration.format(part["held"])}" if part["held"]
        part["not"] ? "not #{text}" : text
      }.join(joiner)
    end

    def jil_type(value)
      case value["type"]
      when "duration" then ["Numeric", " in minutes"]
      when "schedule" then ["Array", ", times of day as HH:MM"]
      when "date" then ["Date", ""]
      when "number" then ["Numeric", ""]
      when "boolean" then ["Boolean", ""]
      else ["String", ""]
      end
    end

    def setter_arg(value)
      case value["type"]
      when "duration" then "Numeric|String:Minutes"
      when "schedule" then "String|Array:Times"
      when "date" then "Date"
      when "number" then "Numeric"
      when "boolean" then "Boolean"
      else "String"
      end
    end

    def describe_default(value)
      default = value["default"]
      return "none" if default.blank? && default != false

      case value["type"]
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

module JilClasses
  # StateMachines::Schema's lines for one class, read back into rows and
  # grouped by the part of the definition each one comes from, for the class
  # page's "In the Jil editor" list.
  class EditorMethods
    Row = ::Struct.new(:singleton, :name, :args, :cast, :note, keyword_init: true)
    Group = ::Struct.new(:title, :code, :rows, keyword_init: true)

    LINE_RX = /\A\s+(?<prefix>[#.])(?<name>[^(:\s]+)(?:\((?<args>.*)\))?::(?<cast>[\w|]+)\s*\z/
    FINDERS = ["find", "create", "all"].freeze
    BASICS = ["name", "destroy!"].freeze
    TIMER_METHODS = [
      "timer",
      "setTimer!",
      "moveTimer!",
      "skipTimer!",
      "restartTimer!",
      "reset!",
    ].freeze

    def initialize(klass)
      @klass = klass
      @spec = klass.spec
    end

    def rows
      @rows ||= ::StateMachines::Schema.new(@klass).text.lines.filter_map { |line|
        signature, note = line.chomp.split(" // ", 2)
        found = LINE_RX.match(signature)
        next if found.nil?

        Row.new(
          singleton: found[:prefix] == "#",
          name:      found[:name],
          args:      found[:args],
          cast:      found[:cast],
          note:      note.to_s.strip,
        )
      }
    end

    def groups
      placed = []
      take = ->(title, code=nil, &pick) {
        found = (rows - placed).select(&pick)
        placed.concat(found)
        found.any? ? Group.new(title: title, code: code, rows: found) : nil
      }
      list = []
      list << take.call("Finding one") { |row|
        (row.singleton && row.name.in?(FINDERS)) || (!row.singleton && row.name.in?(BASICS))
      }
      list << take.call("From class methods", &:singleton)
      @spec.machines.each { |machine| list << machine_group(machine, take) }
      list << take.call("From checks") { |row|
        row.name.end_with?("?") && @spec.check?(row.name.chomp("?"))
      }
      list << take.call("From events across machines") { |row|
        row.name == "fire!" || (row.name.end_with?("!") && @spec.event(row.name.chomp("!")))
      }
      list << take.call("From values and timers") { |row|
        row.name.in?(TIMER_METHODS) || @spec.value(row.name.chomp("!"))
      }
      list << take.call("From methods") { |row| @spec.jil_method(row.name) }
      list << take.call("Other") { true }
      list.compact
    end

    private

    def machine_group(machine, take)
      name = machine["name"]
      states = machine["states"].pluck("name")
      getters = [@spec.state_getter(name), @spec.since_getter(name)]
      events = @spec.events.select { |event|
        event["routes"].pluck("machine").uniq == [name]
      }.pluck("name")
      title = @spec.standalone? ? "From its states" : "From the machine"
      take.call(title, @spec.standalone? ? nil : name) { |row|
        next false if row.singleton

        row.name.in?(getters) ||
          (row.name.end_with?("?") && row.name.chomp("?").in?(states)) ||
          (row.name.end_with?("!") && row.name.chomp("!").in?(events))
      }
    end
  end
end

module Archetypes
  # Enchantments::Schema's lines for one archetype, read back into rows and
  # grouped by the part of the definition each one comes from, for the
  # archetype page's "In the Arcana editor" list.
  class EditorMethods
    Row = ::Struct.new(:singleton, :name, :args, :into, :note, keyword_init: true)
    Group = ::Struct.new(:title, :code, :rows, keyword_init: true)

    LINE_RX = /\A\s+(?<prefix>[#.])(?<name>[^(:\s]+)(?:\((?<args>.*)\))?::(?<into>[\w|]+)\s*\z/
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

    def initialize(archetype)
      @archetype = archetype
      @spec = archetype.spec
    end

    def rows
      @rows ||= ::Enchantments::Schema.new(@archetype).text.lines.filter_map { |line|
        signature, note = line.chomp.split(" // ", 2)
        found = LINE_RX.match(signature)
        next if found.nil?

        Row.new(
          singleton: found[:prefix] == "#",
          name:      found[:name],
          args:      found[:args],
          into:      found[:into],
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
      list << take.call("From archetype methods", &:singleton)
      @spec.enchantments.each { |enchantment| list << enchantment_group(enchantment, take) }
      list << take.call("From signs") { |row|
        row.name.end_with?("?") && @spec.sign?(row.name.chomp("?"))
      }
      list << take.call("From shifts across enchantments") { |row|
        row.name == "shift!" || (row.name.end_with?("!") && @spec.shift(row.name.chomp("!")))
      }
      list << take.call("From traits and timers") { |row|
        row.name.in?(TIMER_METHODS) || @spec.trait(row.name.chomp("!"))
      }
      list << take.call("From methods") { |row| @spec.arcana_method(row.name) }
      list << take.call("Other") { true }
      list.compact
    end

    private

    def enchantment_group(enchantment, take)
      name = enchantment["name"]
      forms = enchantment["forms"].pluck("name")
      getters = [@spec.form_getter(name), @spec.since_getter(name)]
      shifts = @spec.shifts.select { |shift|
        shift["routes"].pluck("enchantment").uniq == [name]
      }.pluck("name")
      title = @spec.standalone? ? "From its forms" : "From the enchantment"
      take.call(title, @spec.standalone? ? nil : name) { |row|
        next false if row.singleton

        row.name.in?(getters) ||
          (row.name.end_with?("?") && row.name.chomp("?").in?(forms)) ||
          (row.name.end_with?("!") && row.name.chomp("!").in?(shifts))
      }
    end
  end
end

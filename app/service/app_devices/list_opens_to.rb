module AppDevices
  # Where the Lists app opens from its icon: blank for wherever it was left,
  # `lists` for every list, or `list:<id>` for one. The app goes there on a
  # cold start and when it comes back after a while away, so a list left open
  # last time doesn't catch the next thing added.
  module ListOpensTo
    module_function

    INDEX = :lists
    PATTERN = /\Alist:(\d+)\z/

    # Grouped for the device page's picker: label => [[value, name], ...].
    def choices(user)
      {
        "Lists" => [["", "Where it was left"], [INDEX, "All lists"]],
        "List"  => user.ordered_lists.map { |list| ["list:#{list.id}", list.name] },
      }.compact_blank
    end

    # Only a list this person can open is kept; anything else is blank.
    def cast(user, value)
      value = value.to_s
      return value if value == INDEX.to_s

      id = value.match(PATTERN)&.captures&.first
      id && user.lists.exists?(id: id) ? value : ""
    end
  end
end

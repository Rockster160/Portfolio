module AppDevices
  # Where the Lists app opens from its icon: blank for wherever it was left,
  # `lists` for every list, or `list:<id>` for one. The app goes there on a
  # cold start and when it comes back after a while away, so a list left open
  # last time doesn't catch the next thing added.
  module ListOpensTo
    module_function

    INDEX = :lists
    PATTERN = /\Alist:(\d+)\z/
    # The choices that aren't a list, offered above every search.
    FIXED = {
      "":    "Where it was left",
      lists: "All lists",
    }.freeze

    # For the device page's search: the fixed choices, as value and name.
    def fixed_choices
      FIXED.map { |value, name| { value: value.to_s, name: name } }
    end

    # The saved value's name, for the field to show.
    def name_for(user, value)
      FIXED[value.to_s.to_sym] || list(user, value)&.name || FIXED[:""]
    end

    # Only a list this person can open is kept; anything else is blank.
    def cast(user, value)
      value = value.to_s
      return value if value == INDEX.to_s

      list(user, value) ? value : ""
    end

    def list(user, value)
      id = value.to_s.match(PATTERN)&.captures&.first
      id && user.lists.find_by(id: id)
    end
  end
end

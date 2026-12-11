module AppDevices
  # A person's hot links: one library for every phone they're signed in on.
  # Each place picks its own from it (HotLinkPlaces), each widget under Edit
  # Widget.
  module HotLinks
    module_function

    KINDS = [
      :open,
      :command,
      :log,
      :familiar,
      :spell,
      :ritual,
      :invocation,
      :check_in,
      :prompt,
      :voice,
      :list_toggle,
      :url,
      :folder,
    ].freeze
    # What holding a link on the watch can do: what runs where it is, with
    # nothing to open or ask.
    HOLD_KINDS = [:command, :familiar, :spell, :ritual, :invocation].freeze
    # What the watch can run on a hold in place of a tap.
    HOLD_TO_RUN_KINDS = [:command, :log, :familiar, :spell, :ritual, :invocation, :list_toggle].freeze
    # What a link can do in a place its own kind can't run: whatever runs on
    # a tap from a value or a question alone, so never a folder, a voice link,
    # a check-in or a list's item.
    INSTEAD_KINDS = [:command, :log, :familiar, :prompt, :spell, :ritual, :invocation, :open, :url].freeze
    # How many links a folder holds, as many as the watch's own list.
    FOLDER_MAX = 20
    # Where a voice link's words go: Familiar, a command, or a list it adds them
    # to (`list_toggle`, the kind the app already sends a list's typed item as).
    VOICE_SENDS_TO = [:familiar, :command, :list_toggle].freeze
    # A link's color until one is picked: the hearth's spell buttons' own.
    DEFAULT_COLOR = "#0EA5E9".freeze
    # What each kind has to name before it can run, and what to call it when it's missing.
    NEEDS_VALUE = {
      spell:       "a spell",
      ritual:      "a ritual",
      list_toggle: "a list",
      command:     "a command",
      log:         "an event",
      familiar:    "a message",
      invocation:  "an invocation",
      open:        "a path",
      url:         "a link",
    }.freeze
    # The app icon's long-press menu draws SF Symbols only, so a hot link's icon
    # is one of these, named for searching.
    SYMBOLS = {
      "bolt.fill"                           => "Bolt",
      "star.fill"                           => "Star",
      "heart.fill"                          => "Heart",
      "flag.fill"                           => "Flag",
      "bell.fill"                           => "Bell",
      "bookmark.fill"                       => "Bookmark",
      "tag.fill"                            => "Tag",
      "sparkles"                            => "Sparkles",
      "flame.fill"                          => "Flame",
      "bubble.left.fill"                    => "Message",
      "bubble.left.and.bubble.right.fill"   => "Conversation",
      "text.bubble.fill"                    => "Text bubble",
      "phone.fill"                          => "Phone",
      "envelope.fill"                       => "Mail",
      "paperplane.fill"                     => "Send",
      "mic.fill"                            => "Microphone",
      "questionmark.circle.fill"            => "Question",
      "checkmark.circle.fill"               => "Check",
      "plus.circle.fill"                    => "Plus",
      "list.bullet"                         => "List",
      "checklist"                           => "Checklist",
      "square.and.pencil"                   => "Note",
      "doc.text.fill"                       => "Document",
      "calendar"                            => "Calendar",
      "clock.fill"                          => "Clock",
      "timer"                               => "Timer",
      "alarm.fill"                          => "Alarm",
      "stopwatch.fill"                      => "Stopwatch",
      "hourglass"                           => "Hourglass",
      "house.fill"                          => "House",
      "building.2.fill"                     => "Office",
      "door.left.hand.open"                 => "Door",
      "door.garage.closed"                  => "Garage",
      "lock.fill"                           => "Lock",
      "lock.open.fill"                      => "Unlock",
      "key.fill"                            => "Key",
      "lightbulb.fill"                      => "Light",
      "lamp.desk.fill"                      => "Lamp",
      "fan.fill"                            => "Fan",
      "thermometer.medium"                  => "Thermometer",
      "snowflake"                           => "Snowflake",
      "sun.max.fill"                        => "Sun",
      "moon.fill"                           => "Moon",
      "cloud.rain.fill"                     => "Rain",
      "umbrella.fill"                       => "Umbrella",
      "bed.double.fill"                     => "Bed",
      "sofa.fill"                           => "Sofa",
      "tv.fill"                             => "TV",
      "washer.fill"                         => "Washer",
      "dishwasher.fill"                     => "Dishwasher",
      "trash.fill"                          => "Trash",
      "spigot.fill"                         => "Tap",
      "shower.fill"                         => "Shower",
      "car.fill"                            => "Car",
      "bus.fill"                            => "Bus",
      "bicycle"                             => "Bicycle",
      "airplane"                            => "Airplane",
      "fuelpump.fill"                       => "Fuel",
      "bolt.car.fill"                       => "Car charging",
      "map.fill"                            => "Map",
      "location.fill"                       => "Location",
      "mappin.and.ellipse"                  => "Pin",
      "signpost.right.fill"                 => "Directions",
      "figure.walk"                         => "Walking",
      "figure.run"                          => "Running",
      "figure.strengthtraining.traditional" => "Weights",
      "figure.yoga"                         => "Yoga",
      "dumbbell.fill"                       => "Dumbbell",
      "drop.fill"                           => "Water",
      "cup.and.saucer.fill"                 => "Coffee",
      "mug.fill"                            => "Mug",
      "wineglass.fill"                      => "Wine",
      "fork.knife"                          => "Food",
      "carrot.fill"                         => "Carrot",
      "birthday.cake.fill"                  => "Cake",
      "cart.fill"                           => "Cart",
      "bag.fill"                            => "Bag",
      "creditcard.fill"                     => "Card",
      "dollarsign.circle.fill"              => "Money",
      "gift.fill"                           => "Gift",
      "pills.fill"                          => "Pills",
      "cross.case.fill"                     => "First aid",
      "heart.text.square.fill"              => "Health",
      "bandage.fill"                        => "Bandage",
      "brain.head.profile"                  => "Mind",
      "face.smiling"                        => "Smile",
      "person.fill"                         => "Person",
      "person.2.fill"                       => "People",
      "figure.and.child.holdinghands"       => "Family",
      "dog.fill"                            => "Dog",
      "cat.fill"                            => "Cat",
      "pawprint.fill"                       => "Paw",
      "leaf.fill"                           => "Leaf",
      "tree.fill"                           => "Tree",
      "camera.fill"                         => "Camera",
      "photo.fill"                          => "Photo",
      "music.note"                          => "Music",
      "headphones"                          => "Headphones",
      "speaker.wave.2.fill"                 => "Speaker",
      "play.fill"                           => "Play",
      "gamecontroller.fill"                 => "Game",
      "book.fill"                           => "Book",
      "graduationcap.fill"                  => "School",
      "briefcase.fill"                      => "Work",
      "hammer.fill"                         => "Hammer",
      "wrench.and.screwdriver.fill"         => "Tools",
      "paintbrush.fill"                     => "Paint",
      "scissors"                            => "Scissors",
      "printer.fill"                        => "Printer",
      "desktopcomputer"                     => "Computer",
      "laptopcomputer"                      => "Laptop",
      "iphone"                              => "iPhone",
      "wifi"                                => "Wi-Fi",
      "battery.100"                         => "Battery",
      "power"                               => "Power",
      "gearshape.fill"                      => "Settings",
      "magnifyingglass"                     => "Search",
      "link"                                => "Link",
      "globe"                               => "Globe",
      "chart.bar.fill"                      => "Chart",
      "chart.line.uptrend.xyaxis"           => "Trend",
      "gauge.with.dots.needle.33percent"    => "Gauge",
      "shippingbox.fill"                    => "Package",
      "archivebox.fill"                     => "Archive",
      "tray.full.fill"                      => "Inbox",
    }.freeze

    # Saves the list and tells every phone to pick it up. What each place
    # does instead is set in that place's own list, so the library's rows,
    # which don't hold it, keep what each link had.
    def save!(user, list, keep_instead: false)
      if keep_instead
        kept = Array(user.hot_links).to_h { |link| [link["id"], link["instead"]] }
        list = Array(list).map { |link| link.to_h.deep_stringify_keys.merge("instead" => kept[link.to_h["id"].to_s]) }
      end
      user.update!(hot_links: clean(list))
      nudge(user)
    end

    # What one place shows or runs in place of what it can't, from its own
    # list. Blank takes it away.
    def replace!(user, id, place, instead)
      links = Array(user.hot_links)
      raise ArgumentError, "There's no hot link #{id}" if links.none? { |link| link["id"] == id.to_s }

      list = links.map { |link|
        next link unless link["id"] == id.to_s

        link.merge("instead" => link["instead"].to_h.merge(place.to_s => instead.to_h.deep_stringify_keys))
      }
      save!(user, list)
    end

    def nudge(user)
      user.app_devices.active.find_each { |device| device.nudge!(settings: true) }
    end

    # A new row without a title, or without what its kind runs, is one still
    # being filled in, and waits. A saved link losing either is refused.
    def clean(list)
      links = Array(list).map { |link| link.to_h.deep_stringify_keys }
      links = links.reject { |link| link["title"].to_s.strip.blank? }

      links = links.filter_map { |link|
        action = link["action"].to_h
        next unless KINDS.include?(action["kind"].to_s.to_sym)

        title = link["title"].to_s.strip
        next if link["id"].blank? && missing(action)

        # A link held to run has no other hold, and a log's hold takes it back.
        hold_to_run = hold_to_run?(link, action)
        {
          id:          link["id"].presence || SecureRandom.uuid,
          title:       title,
          subtitle:    link["subtitle"].to_s.strip.presence,
          icon:        icon(link, title),
          color:       link["color"].to_s[/\A#\h{6}\z/],
          action:      clean_action(action, title),
          instead:     clean_instead(link["instead"], action, icon(link, title), title),
          hold_to_run: (true if hold_to_run),
          hold:        (clean_hold(link["hold"], title) unless hold_to_run || action["kind"] == "log"),
        }.compact
      }
      fill_folders(links)
    end

    # A folder keeps only links still in the list that the watch can run, never
    # itself, in the order picked.
    def fill_folders(links)
      runnable = links.select { |link| HotLinkPlaces.runs_in?(:watch, link) }.pluck(:id)
      links.each { |link|
        next unless link.dig(:action, :kind) == "folder"

        picked = Array(link.dig(:action, :links)).map(&:to_s)
        link[:action][:links] = ((picked & runnable) - [link[:id]]).first(FOLDER_MAX)
      }
    end

    def clean_action(action, title)
      lacking = missing(action)
      raise ArgumentError, "#{title} needs #{lacking}" if lacking

      kind = action["kind"].to_s
      data = json_data(action["data"])
      data = { "item" => item(action) } if kind == "list_toggle"
      choices = kind == "voice" ? VOICE_SENDS_TO : [:familiar, :command]
      send_as = choices.find { |choice| choice.to_s == action["send_as"].to_s }
      # Only a voice link sending to a list names anything to send to.
      value = action["value"].to_s.strip.presence unless kind == "voice" && send_as != :list_toggle
      {
        kind:        kind,
        value:       value,
        send_as:     send_as&.to_s,
        prefix:      action["prefix"].to_s.presence,
        placeholder: action["placeholder"].to_s.strip.presence,
        notes:       (action["notes"].to_s.strip.presence if kind == "log"),
        data:        data,
        inline:      ActiveModel::Type::Boolean.new.cast(action["inline"]),
        links:       (Array(action["links"]) if kind == "folder"),
      }.compact
    end

    # On the watch a tap on one of these only says to hold it, so a sleeve
    # can't set it off.
    def hold_to_run?(link, action)
      HOLD_TO_RUN_KINDS.include?(action["kind"].to_s.to_sym) &&
        ActiveModel::Type::Boolean.new.cast(link["hold_to_run"]) == true
    end

    # Its own icon, picked in the square, or else its symbol. The page sends
    # the square as `image` beside the symbol it shows when the square is
    # empty.
    def icon(link, title)
      HotLinkIcons.clean!(link["image"], title) || link["icon"].to_s.strip.presence || "bolt.fill"
    end

    # The link as a place runs it: its own action where that runs there, or
    # what that place's list said to do instead, without the holds that were
    # its own action's. Nil where neither runs. `key` is the list, for a page
    # its id.
    def in_place(link, place, key=place)
      link = link.to_h.deep_stringify_keys
      kinds = HotLinkPlaces.kinds_for(place)
      shown = link.except("instead")
      return shown if kinds.include?(link.dig("action", "kind").to_s.to_sym)

      swap = link.dig("instead", key.to_s, "action")
      return unless kinds.include?(swap.to_h["kind"].to_s.to_sym)

      shown.except("hold", "hold_to_run").merge("action" => swap)
    end

    # The link as a place runs and draws it, or nil where it can't run.
    def for_place(link, place, icons, key: place)
      shown = in_place(link, place, key)
      icons.with_image(shown, place, instead: link.to_h.dig("instead", "phone_menu")) if shown
    end

    # What each list said to show or run instead, kept only while that place
    # still needs it: a symbol where only symbols draw, and an action where its
    # own kind can't run. One still being filled in waits, like a hold.
    def clean_instead(instead, action, icon, title)
      kept = instead.to_h.filter_map { |key, swap|
        swap = swap.to_h.deep_stringify_keys
        place = HotLinkPlaces.capability(key)
        symbol = swap["icon"].to_s if SYMBOLS.key?(swap["icon"].to_s) && !HotLinkIcons.draws?(icon, place)
        runs = HotLinkPlaces.kinds_for(place).include?(action["kind"].to_s.to_sym)
        swap_action = swap["action"].to_h
        usable = INSTEAD_KINDS.include?(swap_action["kind"].to_s.to_sym) && missing(swap_action).nil?
        replaced = { icon: symbol, action: (clean_action(swap_action, title) if usable && !runs) }.compact
        [key.to_s, replaced] if replaced.any?
      }
      kept.to_h.presence
    end

    # A hold picked but not yet named is still being filled in, so the link
    # saves without it until it is.
    def clean_hold(hold, title)
      hold = hold.to_h.deep_stringify_keys
      return unless HOLD_KINDS.include?(hold["kind"].to_s.to_sym)
      return if missing(hold)

      clean_action(hold, title)
    end

    # What a link of this kind still needs before it can run, or nil.
    def missing(action)
      kind = action["kind"].to_s.to_sym
      return NEEDS_VALUE[kind] if NEEDS_VALUE.key?(kind) && action["value"].to_s.strip.blank?
      return "a list" if kind == :voice && voice_to_list?(action) && action["value"].to_s.strip.blank?

      "an item" if kind == :list_toggle && item(action).blank?
    end

    def voice_to_list?(action)
      action["send_as"].to_s == "list_toggle"
    end

    # The page sends a list toggle's item on its own; a saved link keeps it in
    # its data, so saving a saved list again reads it from there.
    def item(action)
      kept = action["data"]["item"] if action["data"].is_a?(Hash)
      (action["item"].presence || kept).to_s.strip
    end

    def json_data(raw)
      return raw if raw.is_a?(Hash)
      return if raw.to_s.strip.blank?

      JSON.parse(raw)
    rescue JSON::ParserError
      raise ArgumentError, "A hot link's data isn't valid JSON: #{raw.to_s.truncate(40)}"
    end
  end
end

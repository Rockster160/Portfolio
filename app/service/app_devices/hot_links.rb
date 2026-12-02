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
      :buddy,
      :task,
      :routine,
      :trigger,
      :check_in,
      :prompt,
      :list_toggle,
      :url,
      :folder,
    ].freeze
    # What holding a link on the watch can do: what runs where it is, with
    # nothing to open or ask.
    HOLD_KINDS = [:command, :buddy, :task, :routine, :trigger].freeze
    # What the watch can run on a hold in place of a tap.
    HOLD_TO_RUN_KINDS = [:command, :log, :buddy, :task, :routine, :trigger, :list_toggle].freeze
    # How many links a folder holds, as many as the watch's own list.
    FOLDER_MAX = 20
    # A link's color until one is picked: the board's task buttons' own.
    DEFAULT_COLOR = "#0EA5E9".freeze
    # What each kind has to name before it can run, and what to call it when it's missing.
    NEEDS_VALUE = {
      task:        "a task",
      routine:     "a routine",
      list_toggle: "a list",
      command:     "a command",
      log:         "an event",
      buddy:       "a message",
      trigger:     "a trigger",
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

    # Saves the list and tells every phone to pick it up.
    def save!(user, list)
      user.update!(hot_links: clean(list))
      nudge(user)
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
          icon:        link["icon"].to_s.strip.presence || "bolt.fill",
          color:       link["color"].to_s[/\A#\h{6}\z/],
          action:      clean_action(action, title),
          hold_to_run: (true if hold_to_run),
          hold:        (clean_hold(link["hold"], title) unless hold_to_run || action["kind"] == "log"),
        }.compact
      }
      fill_folders(links)
    end

    # A folder keeps only links still in the list that the watch can run, never
    # itself, in the order picked.
    def fill_folders(links)
      kinds = HotLinkPlaces.kinds_for(:watch)
      runnable = links.select { |link| kinds.include?(link.dig(:action, :kind).to_sym) }.pluck(:id)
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
      send_as = [:buddy, :command].find { |choice| choice.to_s == action["send_as"].to_s }
      {
        kind:        kind,
        value:       action["value"].to_s.strip.presence,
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

      "an item" if kind == :list_toggle && item(action).blank?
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

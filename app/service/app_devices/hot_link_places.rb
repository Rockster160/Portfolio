module AppDevices
  # Which hot links each place shows, in its own order, picked from the
  # library on the Hot links page.
  module HotLinkPlaces
    module_function

    # How many each place holds: the app icon's menu shows what iOS draws, and
    # the watch scrolls.
    PLACES = {
      phone_menu: 4,
      watch:      20,
    }.freeze
    # The watch has no web view, so a link that opens a page can't run there.
    OPENS_A_PAGE = [:open, :url, :check_in].freeze
    # Only the watch can open a folder: the app icon's menu has no level below.
    WATCH_ONLY = [:folder].freeze

    # Each place's links in order, as ids. A place never chosen for shows the
    # first links that can run there.
    def call(user)
      links = Array(user.hot_links)
      PLACES.to_h { |place, max|
        usable = links.select { |link| runs_in?(place, link) }.pluck("id")
        chosen = user.hot_link_places[place.to_s]
        [place, (chosen.nil? ? usable : Array(chosen) & usable).first(max)]
      }
    end

    # Saves one place's links, in order, and tells every phone.
    def save!(user, place, ids)
      key = PLACES.keys.find { |name| name.to_s == place.to_s }
      raise ArgumentError, "There's no hot link place #{place}" if key.nil?

      ids = Array(ids).map(&:to_s).compact_blank.uniq
      raise ArgumentError, "That holds #{PLACES[key]} hot links" if ids.size > PLACES[key]

      user.update!(hot_link_places: user.hot_link_places.merge(key.to_s => ids))
      HotLinks.nudge(user)
    end

    def kinds_for(place)
      place.to_sym == :watch ? HotLinks::KINDS - OPENS_A_PAGE : HotLinks::KINDS - WATCH_ONLY
    end

    def runs_in?(place, link)
      kinds_for(place).include?(link.dig("action", "kind").to_s.to_sym)
    end
  end
end

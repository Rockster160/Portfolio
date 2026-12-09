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
    # Only the watch records a voice link: the phone has the Ask, then send
    # kind, which dictates in the keyboard.
    WATCH_ONLY = [:folder, :voice].freeze
    # A page is a browser, so it opens pages and links as well as running
    # what the watch runs. A check-in opens only in the app, and only the
    # watch records a voice link.
    PAGE_CANT = [:check_in, :voice].freeze

    # Each place's links in order, as ids, as the phones and the watch show
    # them: only what runs there, by itself or by what its list said to do
    # instead.
    def call(user)
      usable = runnable(user)
      picked(user).to_h { |place, ids| [place, ids & usable[place]] }
    end

    # Each place's links in order, as picked on the Hot links page, those
    # still waiting on something to do instead included. A place never chosen
    # for shows the first links that can run there.
    def picked(user)
      ids = Array(user.hot_links).pluck("id")
      usable = runnable(user)
      PLACES.to_h { |place, max|
        chosen = user.hot_link_places[place.to_s]
        [place, (chosen.nil? ? usable[place] : Array(chosen) & ids).first(max)]
      }
    end

    def runnable(user)
      links = Array(user.hot_links)
      PLACES.keys.index_with { |place| links.select { |link| runs_in?(place, link) }.pluck("id") }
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

    # What runs in each place. The phone is the menu, its widgets and
    # Shortcuts, which all run the same.
    def kinds_for(place)
      case place.to_sym
      when :watch then HotLinks::KINDS - OPENS_A_PAGE
      when :page then HotLinks::KINDS - PAGE_CANT
      else HotLinks::KINDS - WATCH_ONLY
      end
    end

    # Whether the link runs there, itself or by what that list said to do
    # instead. `key` is the list, for a page its id.
    def runs_in?(place, link, key=place)
      HotLinks.in_place(link, place, key).present?
    end

    # What a list runs and draws as: the menu, the watch, or any page.
    def capability(key)
      PLACES.key?(key.to_s.to_sym) ? key.to_s.to_sym : :page
    end
  end
end

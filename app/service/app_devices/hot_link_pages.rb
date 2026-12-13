module AppDevices
  # Pages of hot links the person names, beside the watch and the phone menu.
  # Each is a page of its own at /hot_links/<name>, drawing its links the way
  # the watch does, light enough for an old phone on a weak signal.
  module HotLinkPages
    module_function

    # A page scrolls, so it holds more than the watch.
    MAX = 40
    # What a press on a page can send: what its links run, and a log's take-back.
    PRESS_KINDS = [:command, :familiar, :invocation, :spell, :ritual, :list_toggle, :log, :unlog].freeze

    def all(user)
      Array(user.hot_link_pages)
    end

    # The page at this address, by its name or its id.
    def find(user, slug)
      slug = slug.to_s
      all(user).find { |page| page["id"] == slug || slug_for(page) == slug }
    end

    def find!(user, slug)
      find(user, slug) || raise(ArgumentError, "There's no hot link page #{slug}")
    end

    def slug_for(page)
      page["name"].to_s.parameterize
    end

    def runs?(link, page)
      HotLinkPlaces.runs_in?(:page, link, page["id"])
    end

    # Each page's links in order, as ids, as picked on the Hot links page,
    # leaving out any removed since.
    def places(user)
      ids = Array(user.hot_links).pluck("id")
      all(user).to_h { |page| [page["id"], Array(page["links"]) & ids] }
    end

    def create!(user, name)
      page = { "id" => SecureRandom.uuid, "name" => name!(user, name), "links" => [] }
      user.update!(hot_link_pages: all(user) + [page])
      page
    end

    def rename!(user, id, name)
      write!(user, id) { |page| page.merge("name" => name!(user, name, except: page["id"])) }
    end

    def save_links!(user, id, ids)
      ids = Array(ids).map(&:to_s).compact_blank.uniq
      raise ArgumentError, "A page holds #{MAX} hot links" if ids.size > MAX

      write!(user, id) { |page| page.merge("links" => ids) }
    end

    def destroy!(user, id)
      page = find!(user, id)
      user.update!(hot_link_pages: all(user).reject { |other| other["id"] == page["id"] })
    end

    # What the page draws: its own links in order, and the library it opens
    # folders from, each only once, each as a page runs and draws it.
    def view(user, page)
      icons = HotLinkIcons.new(user)
      library = Array(user.hot_links).filter_map { |link|
        HotLinks.for_place(link, :page, icons, key: page["id"])
      }
      by_id = library.index_by { |link| link["id"] }
      shown = Array(page["links"]).filter_map { |id| by_id[id] }
      inside = shown.flat_map { |link|
        link["action"]["kind"] == "folder" ? Array(link["action"]["links"]) : []
      }
      used = shown + inside.filter_map { |id| by_id[id] }
      {
        name:    page["name"],
        links:   shown.pluck("id"),
        library: used.uniq,
        logged:  logged(user, used),
      }
    end

    # When each log link's event was last logged, by its name and notes.
    def logged(user, links)
      keys = links.filter_map { |link|
        action = link["action"]
        EventLog.key(action["value"], action["notes"]) if action["kind"] == "log"
      }
      EventLog.latest(user, keys).transform_values { |at| at&.iso8601 }
    end

    # Two pages can't share an address, so a name is unique as its address is.
    def name!(user, name, except: nil)
      name = name.to_s.squish
      raise ArgumentError, "A page needs a name" if name.blank?
      raise ArgumentError, "A page's name needs a letter or a number" if name.parameterize.blank?

      taken = all(user).any? { |page| page["id"] != except && slug_for(page) == name.parameterize }
      raise ArgumentError, "There's already a page called #{name}" if taken

      name
    end

    def write!(user, id)
      page = find!(user, id)
      pages = all(user).map { |other| other["id"] == page["id"] ? yield(other) : other }
      user.update!(hot_link_pages: pages)
      pages.find { |other| other["id"] == page["id"] }
    end
  end
end

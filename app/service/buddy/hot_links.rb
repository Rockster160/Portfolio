module Buddy
  # Hot links as Buddy reaches them: found by title, built from the words of a
  # request, and described back in a phrase. Saving goes through
  # AppDevices::HotLinks and HotLinkPlaces, the same as the Hot links page.
  module HotLinks
    module_function

    PLACE_NAMES = {
      phone_menu: "the app icon's menu",
      watch:      "the watch",
    }.freeze
    # What "make it red" means, near enough to the colors the page's picker shows.
    COLORS = {
      "red"    => "#EF4444",
      "orange" => "#F97316",
      "yellow" => "#EAB308",
      "green"  => "#22C55E",
      "teal"   => "#14B8A6",
      "blue"   => "#0EA5E9",
      "purple" => "#A855F7",
      "pink"   => "#EC4899",
      "gray"   => "#6B7280",
      "grey"   => "#6B7280",
      "black"  => "#111827",
      "white"  => "#F9FAFB",
    }.freeze
    # Arguments that write straight onto the link's action, under its own name.
    ACTION_ARGS = {
      question: "placeholder",
      prefix:   "prefix",
    }.freeze

    def links(user)
      Array(user.hot_links)
    end

    # Each link with what it does, so a request naming one finds the tool.
    def roster(user)
      links(user).map { |link| "#{link["title"]} (#{phrase(user, link)})" }
    end

    # Each place's links in order, as the watch and the menu show them now.
    def places_roster(user)
      all = links(user).index_by { |link| link["id"] }
      AppDevices::HotLinkPlaces.call(user).map { |place, ids|
        titles = ids.filter_map { |id| all.dig(id, "title") }
        "#{place} shows #{titles.any? ? titles.join(" / ") : "nothing"}"
      }
    end

    def phrase(user, link)
      action = link["action"].to_h
      value = action["value"]
      case action["kind"].to_s
      when "command"     then "runs the command \"#{value}\""
      when "log"         then "logs #{value}"
      when "buddy"       then "messages Buddy \"#{value}\""
      when "prompt"      then asks(action)
      when "task"        then "runs the task #{task_name(user, value) || value}"
      when "routine"     then "runs the routine #{routine_name(user, value) || value}"
      when "trigger"     then "fires the trigger #{value}"
      when "check_in"    then "opens check-in #{value}"
      when "list_toggle" then toggles(user, action)
      when "open"        then "opens the page #{value}"
      when "url"         then "opens #{value}"
      when "folder"      then folder(user, action)
      else action["kind"].to_s
      end
    end

    def task_name(user, id)
      user.accessible_tasks.find_by(id: id.to_i)&.name if id.to_s.match?(/\A\d+\z/)
    end

    def routine_name(user, id)
      user.buddy_routines.find_by(id: id.to_i)&.name if id.to_s.match?(/\A\d+\z/)
    end

    def list_name(user, id)
      user.lists.find_by(id: id.to_i)&.name if id.to_s.match?(/\A\d+\z/)
    end

    def folder(user, action)
      inside = titles(user, action["links"])
      "a folder of #{inside.any? ? inside.join(" / ") : "nothing"}"
    end

    def toggles(user, action)
      item = action.dig("data", "item") || action["item"]
      "toggles #{item} on #{list_name(user, action["value"]) || action["value"]}"
    end

    def asks(action)
      sent = action["send_as"].to_s == "command" ? "as a command" : "to Buddy"
      prefix = " after \"#{action["prefix"]}\"" if action["prefix"].present?
      "asks \"#{action["placeholder"]}\" and sends the answer #{sent}#{prefix}"
    end

    # The words naming a saved link to change, or nil for a new one. A new one
    # often arrives naming itself, or naming nothing in quotes.
    def named(user, words, title)
      words = words.to_s.gsub(/\A["'\s]+|["'\s]+\z/, "")
      return nil if words.blank?
      return words unless words.casecmp?(title.to_s.squish)
      return nil if links(user).none? { |link| link["title"].to_s.casecmp?(words) }

      words
    end

    # The link a request names: its id, its exact title, or the one title that
    # contains the words.
    def find!(user, words)
      wanted = words.to_s.strip
      raise "say which hot link" if wanted.blank?

      all = links(user)
      found = all.find { |link| link["id"] == wanted }
      found ||= all.find { |link| link["title"].to_s.casecmp?(wanted) }
      return found if found

      close = all.select { |link| link["title"].to_s.downcase.include?(wanted.downcase) }
      return close.first if close.one?
      raise "#{wanted} could be #{either(close.pluck("title"))}" if close.many?

      named = all.pluck("title")
      have = named.any? ? "they have #{named.to_sentence}" : "they have none yet"
      raise "there's no hot link called #{wanted.inspect} (#{have}); a new one goes in `title` " \
            "alone"
    end

    def either(names)
      names.to_sentence(last_word_connector: " or ", two_words_connector: " or ")
    end

    # A list of titles as the model writes one: comma-separated, in order.
    def split(words)
      words.to_s.split(",").map(&:strip).compact_blank
    end

    def titles(user, ids)
      all = links(user).index_by { |link| link["id"] }
      Array(ids).filter_map { |id| all.dig(id, "title") }
    end

    # The link as it'll be saved: the existing one with what was asked for
    # changed, or a new one. Raises with what's wrong, in words to pass on.
    def build(user, payload, existing=nil)
      link = existing.to_h.deep_dup
      link["id"] ||= SecureRandom.uuid
      link["title"] = payload[:title].to_s.squish if payload[:title].present?
      raise "a hot link needs a title" if link["title"].blank?

      link["subtitle"] = payload[:subtitle].to_s.strip unless payload[:subtitle].nil?
      link["icon"] = icon!(payload[:icon]) if payload[:icon].present?
      link["color"] = color!(payload[:color]) if payload[:color].present?
      link["action"] = action(user, payload, link["action"].to_h)
      link
    end

    def action(user, payload, was)
      kind = (payload[:kind].presence || was["kind"].presence || :command).to_s
      unless AppDevices::HotLinks::KINDS.include?(kind.to_sym)
        raise "#{kind} isn't a kind of hot link - #{AppDevices::HotLinks::KINDS.join(", ")}"
      end

      # A kind kept keeps what it had; a kind changed starts again from what was passed.
      action = was["kind"].to_s == kind ? was.deep_dup : {}
      action["kind"] = kind
      action["item"] = action.dig("data", "item") if kind == "list_toggle"
      action["value"] = value!(user, kind, payload[:value]) if payload[:value].present?
      action["item"] = payload[:item].to_s.strip if payload[:item].present?
      ACTION_ARGS.each { |arg, key| action[key] = payload[arg].to_s unless payload[arg].nil? }
      action["send_as"] = payload[:send_as].to_s if payload[:send_as].present?
      action["data"] = payload[:data] if payload[:data].present?
      action["inline"] = payload[:wait] unless payload[:wait].nil?
      action["links"] = folder_links(user, payload[:links], was) if kind == "folder"
      action
    end

    def folder_links(user, words, was)
      return Array(was["links"]) if words.nil?

      split(words).map { |title| find!(user, title)["id"] }
    end

    # A task, routine or list is saved by its id, as the page's pickers save it.
    def value!(user, kind, words)
      words = words.to_s.strip
      case kind
      when "task"        then pick!("task", words, runnable_tasks(user))
      when "routine"     then pick!("routine", words, user.buddy_routines.where(enabled: true))
      when "list_toggle" then pick!("list", words, user.lists)
      else words
      end
    end

    def pick!(noun, words, scope)
      rows = scope.to_a
      found = rows.find { |row| row.id.to_s == words }
      found ||= rows.find { |row| row.name.to_s.casecmp?(words) }
      close = rows.select { |row| row.name.to_s.downcase.include?(words.downcase) }
      found ||= close.first if close.one?
      raise "#{words} could be #{either(close.map(&:name))}" if found.nil? && close.many?
      raise "they have no #{noun} called #{words.inspect}" if found.nil?

      found.id.to_s
    end

    def runnable_tasks(user)
      user.accessible_tasks.active.enabled.reject(&:function?)
    end

    def icon!(words)
      wanted = words.to_s.strip
      symbols = AppDevices::HotLinks::SYMBOLS
      return wanted if symbols.key?(wanted)

      found = symbols.find { |_symbol, name| name.casecmp?(wanted) }
      found ||= symbols.find { |_symbol, name| name.downcase.include?(wanted.downcase) }
      if found.nil?
        names = symbols.values.join(", ")
        raise "there's no icon called #{wanted.inspect} - the icons are #{names}"
      end

      found.first
    end

    def color!(words)
      wanted = words.to_s.strip.downcase
      digits = wanted.delete("#")
      hex = COLORS[wanted] || ("##{digits.upcase}" if digits.match?(/\A\h{6}\z/))
      raise "#{words} isn't a color - a name like red or blue, or a #hex" if hex.nil?

      hex
    end

    # The library and each place to set after one change, worked out from
    # what's saved now and checked the way saving checks it.
    def changed(user, link, remove: false, folder: nil, show_on: nil)
      list = links(user)
      if folder.present?
        into = into_folder(user, link, folder)
        list = list.map { |saved| saved["id"] == into["id"] ? into : saved }
      end
      list = with_link(list, link, remove: remove)
      return [list, {}] if remove || show_on.blank?

      saved = list.find { |row| row[:id] == link["id"] }.deep_stringify_keys
      [list, shown_on(user, saved, show_on)]
    end

    def with_link(list, link, remove: false)
      kept = list.reject { |saved| saved["id"] == link["id"] }
      unless remove
        at = list.index { |saved| saved["id"] == link["id"] }
        at ? kept.insert(at, link) : kept.push(link)
      end
      AppDevices::HotLinks.clean(kept)
    rescue ArgumentError => e
      raise e.message
    end

    def place!(words)
      key = AppDevices::HotLinkPlaces::PLACES.keys.find { |place| place.to_s == words.to_s.strip }
      raise "#{words} isn't a place - watch or phone_menu" if key.nil?

      key
    end

    # Each place a new link should show on, with the link put at its end.
    def shown_on(user, link, words)
      places = words.to_s.strip == "both" ? AppDevices::HotLinkPlaces::PLACES.keys : [place!(words)]
      now = AppDevices::HotLinkPlaces.call(user)
      places.to_h { |place|
        unless AppDevices::HotLinkPlaces.runs_in?(place, link)
          raise "#{PLACE_NAMES[place]} can't run a hot link that #{phrase(user, link)}"
        end

        [place, (now[place] - [link["id"]]) + [link["id"]]]
      }
    end

    # The folder a link goes in, with the link at its end.
    def into_folder(user, link, words)
      folder = find!(user, words)
      raise "#{folder["title"]} isn't a folder" unless folder.dig("action", "kind") == "folder"
      unless AppDevices::HotLinkPlaces.runs_in?(:watch, link)
        raise "a folder opens on the watch, which can't run a hot link that #{phrase(user, link)}"
      end

      ids = Array(folder.dig("action", "links")) - [link["id"]]
      folder.deep_merge("action" => { "links" => ids + [link["id"]] })
    end

    # Saves the list, when there's one, and each place picked, and says how to
    # put it all back.
    def save!(user, list, places={})
      before = {
        hot_links:       user.hot_links,
        hot_link_places: user.hot_link_places,
      }
      AppDevices::HotLinks.save!(user, list) unless list.nil?
      places.each { |place, ids| AppDevices::HotLinkPlaces.save!(user, place, ids) }
      {
        op:      :updated,
        model:   :HotLinks,
        id:      user.id,
        before:  before,
        summary: "put the hot links back",
      }
    end
  end
end

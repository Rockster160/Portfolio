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
      links(user).map { |link| "#{link["title"]} (#{does(user, link)})" }
    end

    # Each place's links in order, as the watch, the menu and each page show
    # them now.
    def places_roster(user)
      all = links(user).index_by { |link| link["id"] }
      shown = AppDevices::HotLinkPlaces.call(user).merge(AppDevices::HotLinkPages.places(user))
      shown.map { |place, ids|
        titles = ids.filter_map { |id| all.dig(id, "title") }
        "#{place_label(user, place)} shows #{titles.any? ? titles.join(" / ") : "nothing"}"
      }
    end

    # Each page by its name and address.
    def pages_roster(user)
      AppDevices::HotLinkPages.all(user).map { |page|
        "#{page["name"]} (#{page_url(page)}, #{Array(page["links"]).size} hot links)"
      }
    end

    def page_url(page)
      slug = AppDevices::HotLinkPages.slug_for(page)
      Rails.application.routes.url_helpers.hot_link_page_url(slug)
    end

    # What it does, and what it does instead in each list that can't run it.
    def does(user, link)
      swaps = link["instead"].to_h.filter_map { |place, swap|
        next if swap.to_h["action"].blank?

        "on #{place_name(user, place)} it #{phrase(user, link.merge("action" => swap["action"]))}"
      }
      ([phrase(user, link)] + swaps).join("; ")
    end

    def phrase(user, link)
      action = link["action"].to_h
      value = action["value"]
      case action["kind"].to_s
      when "command"     then "runs the command \"#{value}\""
      when "log"         then "logs #{value}"
      when "buddy"       then "messages Buddy \"#{value}\""
      when "prompt"      then asks(action)
      when "voice"       then listens(user, action)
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

    def listens(user, action)
      sent = (
        case action["send_as"].to_s
        when "command" then "runs it as a command"
        when "list_toggle" then "adds it to #{list_name(user, action["value"]) || action["value"]}"
        else "sends it to Buddy"
        end
      )
      prefix = " after \"#{action["prefix"]}\"" if action["prefix"].present?
      "records what's said on the watch and #{sent}#{prefix}"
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

    # One of their pages by its name, or by words in it when only one has them.
    def page!(user, words)
      wanted = words.to_s.strip
      pages = AppDevices::HotLinkPages.all(user)
      found = AppDevices::HotLinkPages.find(user, wanted.parameterize)
      close = pages.select { |page| page["name"].to_s.downcase.include?(wanted.downcase) }
      found ||= close.first if close.one?
      raise "#{wanted} could be #{either(close.pluck("name"))}" if found.nil? && close.many?
      return found if found

      have = pages.any? ? "they have #{pages.pluck("name").to_sentence}" : "they have none yet"
      raise "there's no hot link page called #{wanted.inspect} (#{have}); a new one goes in `name` alone"
    end

    # A page's links by title, in order, each one a page can run.
    def page_links!(user, words, page=nil)
      links = split(words).map { |title| find!(user, title) }.uniq
      max = AppDevices::HotLinkPages::MAX
      raise "a page holds #{max} hot links" if links.size > max

      links.each { |link|
        next if AppDevices::HotLinkPlaces.runs_in?(:page, link, page&.dig("id") || :page)

        raise "a page can't run #{link["title"]}, which #{phrase(user, link)}"
      }
      links.pluck("id")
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
      link["icon"] = look!(user, payload[:icon]) if payload[:icon].present?
      link["color"] = color!(payload[:color]) if payload[:color].present?
      link["action"] = action(user, payload, link["action"].to_h)
      menu_symbol!(link, payload[:symbol]) if payload[:symbol].present?
      instead!(user, payload, link) if payload[:instead_kind].present?
      link.compact
    end

    # The symbol the app icon's menu shows for an icon it can't draw.
    def menu_symbol!(link, words)
      if AppDevices::HotLinkIcons.draws?(link["icon"], :phone_menu)
        raise "its icon is already a symbol, which the app icon's menu shows as it is"
      end

      swaps = link["instead"].to_h
      link["instead"] = swaps.merge("phone_menu" => swaps["phone_menu"].to_h.merge("icon" => icon!(words)))
    end

    # What it does in a list that can't run its own kind: the one named, or
    # each it's in that can't. "none" takes that away.
    def instead!(user, payload, link)
      kind = payload[:instead_kind].to_s
      places = (
        if payload[:instead_on].present?
          [place!(user, payload[:instead_on])]
        else
          (lists_holding(user, link) + going_to(user, payload[:show_on])).uniq.reject { |place|
            runs_here?(place, link)
          }
        end
      )
      raise "say which list it does this in, with `instead_on`" if places.empty?

      swap = instead_action(user, kind, payload[:instead_value]) unless kind == "none"
      swaps = link["instead"].to_h
      places.each { |place|
        if swap && runs_here?(place, link)
          raise "#{place_name(user, place)} runs a hot link that #{phrase(user, link)} as it is"
        end

        kept = swaps[place.to_s].to_h.except("action")
        kept = kept.merge("action" => swap) if swap
        swaps = swaps.merge(place.to_s => kept)
      }
      link["instead"] = swaps
    end

    def instead_action(user, kind, words)
      swap = { "kind" => kind }
      if kind == "prompt"
        swap["placeholder"] = words.to_s.strip
      elsif words.present?
        swap["value"] = value!(user, kind, words)
      end
      lacking = AppDevices::HotLinks.missing(swap)
      raise "what it does instead needs #{lacking}, in `instead_value`" if lacking

      swap
    end

    # Whether a list runs the link's own kind, setting aside anything it does
    # instead.
    def runs_here?(place, link)
      AppDevices::HotLinkPlaces.kinds_for(runs_as(place)).include?(link.dig("action", "kind").to_s.to_sym)
    end

    def going_to(user, words)
      return [] if words.blank?

      words.to_s.strip == "both" ? AppDevices::HotLinkPlaces::PLACES.keys : [place!(user, words)]
    end

    # Each list the link is in: the menu, the watch, and their pages.
    def lists_holding(user, link)
      shown = AppDevices::HotLinkPlaces.picked(user).merge(AppDevices::HotLinkPages.places(user))
      shown.select { |_place, ids| ids.include?(link["id"]) }.keys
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
      action["send_as"] = sends_to(payload[:send_as]) if payload[:send_as].present?
      action["value"] = value!(user, kind, payload[:value], action["send_as"]) if payload[:value].present?
      action["item"] = payload[:item].to_s.strip if payload[:item].present?
      ACTION_ARGS.each { |arg, key| action[key] = payload[arg].to_s unless payload[arg].nil? }
      action["data"] = payload[:data] if payload[:data].present?
      action["inline"] = payload[:wait] unless payload[:wait].nil?
      action["links"] = folder_links(user, payload[:links], was) if kind == "folder"
      action
    end

    # A voice link adding to a list is saved the way the page saves it, as the
    # kind a list's typed item goes as.
    def sends_to(choice)
      choice.to_s == "list" ? "list_toggle" : choice.to_s
    end

    def folder_links(user, words, was)
      return Array(was["links"]) if words.nil?

      split(words).map { |title| find!(user, title)["id"] }
    end

    # A task, routine or list is saved by its id, as the page's pickers save it.
    def value!(user, kind, words, send_as=nil)
      words = words.to_s.strip
      kind = "list_toggle" if kind == "voice" && send_as == "list_toggle"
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

    # A symbol, by its own name or the name the picker shows.
    def icon!(words)
      found = symbol(words)
      if found.nil?
        names = AppDevices::HotLinks::SYMBOLS.values.join(", ")
        raise "there's no symbol called #{words.to_s.strip.inspect} - the symbols are #{names}"
      end

      found
    end

    def symbol(words)
      wanted = words.to_s.strip
      symbols = AppDevices::HotLinks::SYMBOLS
      return wanted if symbols.key?(wanted)
      return if wanted.blank?

      found = symbols.find { |_symbol, name| name.casecmp?(wanted) }
      found ||= symbols.find { |_symbol, name| name.downcase.include?(wanted.downcase) }
      found&.first
    end

    # What `icon` asks for: one of the household's uploads, an emoji or a
    # site icon as itself, a word naming a symbol as that symbol, and any
    # other word as the nearest emoji or site icon.
    def look!(user, words)
      wanted = words.to_s.strip
      upload = upload(user, wanted)
      return "hicon:#{upload.id}" if upload
      return wanted if wanted.start_with?("ti-") || glyph?(wanted)

      found = symbol(wanted) || IconPool.best_match_value(wanted, for_household: user.chore_household)
      return found if found

      raise "there's no icon like #{wanted.inspect} - an emoji, one of their uploaded icons by " \
            "name, or a plain word like coffee or car"
    end

    # One of the household's uploads by its name, or as Buddy writes one in
    # prose.
    def upload(user, words)
      ref = words[/\A\[hicon[:\s]\s*(.+?)\]\z/, 1] || words
      household = user.chore_household
      return if household.nil?
      return household.icons.find_by(id: ref.to_i) if ref.match?(/\A\d+\z/) && ref != words

      HouseholdIcon.lookup(user, ref)
    end

    # An emoji or any other picture of a character, rather than a word.
    def glyph?(words)
      IconPool.known?(words) || !words.match?(/[a-z0-9]/i)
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

    # A place by its name: the watch, the app icon's menu, or one of their
    # pages by its name, as its id.
    def place!(user, words)
      wanted = words.to_s.strip
      key = AppDevices::HotLinkPlaces::PLACES.keys.find { |place| place.to_s == wanted }
      return key if key

      page = AppDevices::HotLinkPages.find(user, wanted.parameterize)
      return page["id"] if page

      pages = AppDevices::HotLinkPages.all(user).pluck("name")
      raise "#{words} isn't a place - watch, phone_menu or one of their pages " \
            "(#{pages.any? ? pages.to_sentence : "they have none"})"
    end

    def page?(place)
      !AppDevices::HotLinkPlaces::PLACES.key?(place.to_s.to_sym)
    end

    # What runs and draws there: a page of any name runs as a page does.
    def runs_as(place)
      page?(place) ? :page : place.to_s.to_sym
    end

    def place_max(place)
      page?(place) ? AppDevices::HotLinkPages::MAX : AppDevices::HotLinkPlaces::PLACES[place.to_s.to_sym]
    end

    def place_name(user, place)
      return PLACE_NAMES[place.to_s.to_sym] unless page?(place)

      "the #{AppDevices::HotLinkPages.find(user, place.to_s)&.dig("name")} page"
    end

    # A place as the roster names it, so the place to pass is the name shown.
    def place_label(user, place)
      return place.to_s unless page?(place)

      page = AppDevices::HotLinkPages.find(user, place.to_s)
      "the #{page["name"]} page (#{page_url(page)})"
    end

    def placed(user, place)
      return AppDevices::HotLinkPages.places(user)[place] if page?(place)

      AppDevices::HotLinkPlaces.call(user)[place.to_s.to_sym]
    end

    # Each place a new link should show on, with the link put at its end.
    def shown_on(user, link, words)
      going_to(user, words).to_h { |place|
        unless AppDevices::HotLinkPlaces.runs_in?(runs_as(place), link, place)
          raise "#{place_name(user, place)} can't run a hot link that #{phrase(user, link)}"
        end

        [place, (placed(user, place) - [link["id"]]) + [link["id"]]]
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

    # Saves the list, when there's one, and each place picked.
    def save!(user, list, places={})
      AppDevices::HotLinks.save!(user, list) unless list.nil?
      places.each { |place, ids|
        if page?(place)
          AppDevices::HotLinkPages.save_links!(user, place.to_s, ids)
        else
          AppDevices::HotLinkPlaces.save!(user, place, ids)
        end
      }
    end
  end
end

# One search box across every area a person keeps things in.
#
# Each area already has its own way of being searched; this asks each of them
# the same question and hands back the best few from each, grouped, so the
# person does not have to know which area to open first.
#
# Every group is scoped the way its own page scopes it, so a hit always opens:
# lists through `user_lists`, chores through the household, pages owned or
# shared, and so on. A record the person could not open from its own page is
# never offered here.
#
# Name matching is one phrase, case-insensitive, ranked in SQL before the limit
# is applied: the whole name, then a prefix, then the start of a word, then
# anywhere, shorter names first within each. Emails and lore are handed to
# their own search services so the box means what it means on those pages.
#
# URLs are absolute because the box also lives in Familiar, which runs on its own
# subdomain - a relative path there would resolve against the wrong host.
class GlobalSearch
  PER_GROUP = 5
  MAX_PER_GROUP = 10

  GROUPS = {
    lists:       { label: "Lists",       icon: :list },
    list_items:  { label: "List items",  icon: :check_square_o },
    chores:      { label: "Chores",      icon: :check_circle },
    events:      { label: "Events",      icon: :bolt },
    agenda:      { label: "Calendar",    icon: :calendar },
    pages:       { label: "Pages",       icon: :file_text_o },
    recipes:     { label: "Recipes",     icon: :cutlery },
    games:       { label: "Games",       icon: :gamepad },
    timer_pages: { label: "Timer pages", icon: :th_large },
    timers:      { label: "Timers",      icon: :clock_o },
    emails:      { label: "Emails",      icon: :envelope },
    stash:       { label: "Stash",       icon: :archive },
    lore:        { label: "Lore",        icon: :lightbulb_o },
    contacts:    { label: "Contacts",    icon: :user },
    boxes:       { label: "Inventory",   icon: :cube },
    areas:       { label: "Areas",       icon: :compass },
  }.freeze

  LORE_KINDS = [:concept, :preference, :followup].freeze

  # The calendar is searched a year either side of today.
  AGENDA_DAYS = 365

  # A game is found by its name, who played and who won.
  GAME_COLUMNS = ["game_plays.name", "game_plays.players::text", "game_plays.winner_names::text"].freeze

  # `skip` leaves groups out unsearched, for a caller that searches them its own way.
  def self.call(user, query, limit: PER_GROUP, skip: [])
    new(user, query, limit: limit, skip: skip).call
  end

  # Every game the query matches, not only the few a group shows: how many,
  # and how many each winner won, most wins first.
  def self.game_tally(user, query)
    new(user, query).game_tally
  end

  def initialize(user, query, limit: PER_GROUP, skip: [])
    @user = user
    @query = query.to_s.squish
    @limit = limit.to_i.clamp(1, MAX_PER_GROUP)
    @skip = Array(skip)
  end

  def call
    return [] if @user.nil? || @query.blank?

    GROUPS.except(*@skip).filter_map { |group, config|
      hits = send(group).first(@limit)
      next if hits.empty?

      { group: group, label: config[:label], results: hits }
    }
  end

  def game_tally
    return { played: 0, wins: {} } if @user.nil? || @query.blank?

    winners = matching(games_scope, GAME_COLUMNS).pluck(:winner_names)
    wins = winners.flat_map { |names| Array(names) }.tally
    { played: winners.length, wins: wins.sort_by { |name, count| [-count, name] }.to_h }
  end

  private

  def lists
    scope = List.where(id: @user.user_lists.select(:list_id))
    named(scope, "lists.name").map { |list|
      hit(:lists, list.id, list.name, list.description, routes.list_path(list))
    }
  end

  def list_items
    scope = ListItem.where(list_id: @user.user_lists.select(:list_id)).includes(:list)
    named(scope, "list_items.name").map { |item|
      hit(:list_items, item.id, item.name, item.list.name, routes.list_path(item.list))
    }
  end

  # `accessible_chores` is the household scope every chore picker reads, and a
  # chore is called by its short name everywhere it is shown, so both names and
  # the aliases are searched.
  def chores
    scope = @user.accessible_chores
    columns = ["chores.short_name", "chores.name", "chores.aliases::text"]
    named(scope, "COALESCE(NULLIF(chores.short_name, ''), chores.name)", also: columns).map { |chore|
      title = chore.short_name.presence || chore.name
      subtitle = (chore.name if chore.name != title)
      hit(:chores, chore.id, title, subtitle, routes.chore_routes_edit_path(chore))
    }
  end

  # Events are a log, so one name comes back once with how often and how
  # recently it was logged, rather than as a page of identical rows. The notes
  # and the details logged with each one are searched as well as the name, so a
  # person who only appears in a game's scores still turns up its Game events,
  # counted by how many mention them.
  def events
    scope = ActionEvent.where(user_id: @user.id).group(:name)
    scope = scope.select("action_events.name, MAX(action_events.id) AS id, COUNT(*) AS logged, MAX(timestamp) AS last_at")
    columns = ["action_events.name", "action_events.notes", "action_events.data::text"]
    named(scope, "action_events.name", also: columns).map { |event|
      subtitle = "#{event.logged} logged, last #{event.last_at&.in_time_zone(zone)&.strftime("%b %-d, %Y")}"
      hit(:events, event.id, event.name, subtitle, routes.action_events_path(q: "name::\"#{event.name}\""))
    }
  end

  # The calendars Familiar reads (Familiar::AgendaSearch), nearest to today
  # first: what's coming, then what's been. Each opens on its own day, since a
  # repeat that hasn't happened yet has no row of its own to open.
  def agenda
    ahead = agenda_found(:upcoming)
    behind = ahead.length < @limit ? agenda_found(:past).first(@limit - ahead.length) : []
    (ahead + behind).map { |item|
      day = item.start_at.in_time_zone(zone).to_date
      location = item.location.to_s.strip.presence
      subtitle = [day.strftime("%a %b %-d, %Y"), ("at #{location}" if location)].compact.join(" · ")
      id = item.id || "#{item.agenda_schedule_id}:#{day.iso8601}"
      hit(:agenda, id, item.name, subtitle, routes.day_path(date: day.iso8601))
    }
  end

  def agenda_found(direction)
    found = Familiar::AgendaSearch.call(
      user:      @user,
      query:     @query,
      direction: direction,
      days:      AGENDA_DAYS,
      limit:     @limit,
    )
    found[:items]
  end

  def pages
    scope = Page.where(user_id: @user.id)
    scope = scope.or(Page.where(id: @user.shared_pages.select(:page_id)))
    named(scope.includes(:folder), "pages.name").map { |page|
      hit(:pages, page.id, page.name, page.folder&.name, routes.page_path(page))
    }
  end

  def timer_pages
    scope = TimerPage.where(user_id: @user.id).listed
    named(scope, "timer_pages.name").map { |page|
      hit(:timer_pages, page.id, page.name, nil, routes.timer_page_path(page.slug))
    }
  end

  # Every recipe the person can open, by its title or anything written in it,
  # the ingredients included.
  def recipes
    ids = Recipe.viewable(@user).pluck(:id)
    columns = [
      "recipes.title",
      "recipes.description",
      "recipes.ingredients",
      "recipes.notes",
      "recipes.kitchen_of",
    ]
    named(Recipe.where(id: ids), "recipes.title", also: columns).map { |recipe|
      hit(:recipes, recipe.id, recipe.title, recipe.kitchen_of.presence, routes.recipe_path(recipe))
    }
  end

  # The household's games, as the games page shows them, by the game or by who
  # played and who won. A game played many times comes back newest first.
  def games
    newest = "COALESCE(game_plays.started_at, game_plays.created_at) DESC"
    named(games_scope, "game_plays.name", also: GAME_COLUMNS, order: newest).map { |play|
      day = (play.started_at || play.created_at).in_time_zone(zone).strftime("%b %-d, %Y")
      won = Array(play.winner_names).presence
      subtitle = [day, ("won by #{won.join(" & ")}" if won)].compact.join(" · ")
      hit(:games, play.id, play.name, subtitle, routes.game_play_path(play.id))
    }
  end

  def games_scope
    GamePlay.where(user_id: @user.chore_household_user_ids).where.not(status: :active)
  end

  # A timer has no page of its own; it opens on the timer page it lives on, or
  # on the timers home when it is not on one.
  def timers
    scope = Timer.where(user_id: @user.id).live.listed.where.not(name: "").includes(:timer_page)
    named(scope, "timers.name").map { |timer|
      page = timer.timer_page
      path = page ? routes.timer_page_path(page.slug) : routes.timers_path
      hit(:timers, timer.id, timer.name, page&.name, path)
    }
  end

  def emails
    found = Familiar::EmailSearch.call(user: @user, query: @query, limit: @limit)
    found[:emails].map { |email|
      title = email.subject.presence || "(no subject)"
      hit(:emails, email.id, title, email.from_display.presence, routes.email_path(email))
    }
  end

  def stash
    lore_of(:stash, [:stash])
  end

  def lore
    lore_of(:lore, LORE_KINDS)
  end

  # Lore is only ever shown on the owner's system page, so nobody else has
  # anywhere a hit could open.
  def lore_of(group, kinds)
    return [] unless @user.me?

    found = Familiar::LoreSearch.call(user: @user, query: @query, kinds: kinds, limit: @limit)
    found[:lore].map { |entry|
      title = entry.summary.presence || entry.content.to_s.squish.truncate(80)
      path = routes.system_lore_path(q: "id:#{entry.id}")
      hit(group, entry.id, title, entry.kind_label, path)
    }
  end

  # By name, and by anything kept on the contact: notes, email, phone, address.
  def contacts
    columns = [
      "contacts.name",
      "contacts.nickname",
      "contacts.last_name",
      "contacts.notes",
      "contacts.email",
      "contacts.phone",
      "contacts.address",
    ]
    named(@user.contacts, "contacts.name", also: columns).map { |contact|
      title = [contact.name, contact.last_name].compact_blank.join(" ")
      subtitle = contact.nickname.presence || contact.phone.presence || contact.email.presence
      hit(:contacts, contact.id, title, subtitle, routes.edit_contact_path(contact))
    }
  end

  # `Box#id` is the text `param_key`. The path the box sits under is what tells
  # two boxes of the same name apart, so it is the subtitle; it is not
  # searched, because every word of every ancestor would match everything
  # beneath it.
  def boxes
    columns = ["boxes.name", "boxes.notes", "boxes.description"]
    named(@user.inventory_boxes.includes(:user), "boxes.name", also: columns).map { |box|
      subtitle = Familiar::Inventory.place_for(@user, box)
      hit(:boxes, box.param_key, box.name, subtitle, routes.box_path(box))
    }
  end

  # The app's own pages, so "chores" or "agenda" opens the place itself.
  def areas
    needle = @query.downcase
    pages = Familiar::AppPages.for_user(@user).select { |page| area_title(page).downcase.include?(needle) }
    pages.sort_by { |page| rank_of(area_title(page).downcase, needle) }.map { |page|
      { group: :areas, id: page[:name], title: area_title(page), subtitle: nil, url: page[:url], icon: :compass }
    }
  end

  def area_title(page)
    page[:name].to_s.humanize
  end

  def rank_of(text, needle)
    return [0, text.length] if text == needle
    return [1, text.length] if text.start_with?(needle)
    return [2, text.length] if text.include?(" #{needle}")

    [3, text.length]
  end

  # Matches the phrase in any of `also` (default: the ranked column itself),
  # then orders by how well `column` matches, so the limit keeps the best.
  # `order` breaks ties within a rank in place of shortest name first.
  def named(scope, column, also: [column], order: nil)
    scope = matching(scope, also)
    scope.reorder(Arel.sql(rank_sql(column, order))).limit(@limit).to_a
  end

  # The phrase anywhere in any of `columns`.
  def matching(scope, columns)
    like = "%#{sanitize_like(@query)}%"
    scope.where(columns.map { |col| "#{col} ILIKE :like" }.join(" OR "), like: like)
  end

  def zone
    ActiveSupport::TimeZone[@user.timezone.to_s] || Time.zone
  end

  def rank_sql(column, order=nil)
    escaped = sanitize_like(@query.downcase)
    binds = {
      exact:  @query.downcase,
      prefix: "#{escaped}%",
      word:   "% #{escaped}%",
      inner:  "%#{escaped}%",
    }
    sql = <<~SQL.squish
      CASE
        WHEN LOWER(#{column}) = :exact THEN 0
        WHEN LOWER(#{column}) LIKE :prefix THEN 1
        WHEN LOWER(#{column}) LIKE :word THEN 2
        WHEN LOWER(#{column}) LIKE :inner THEN 3
        ELSE 4
      END,
      #{order || "LENGTH(#{column}), #{column}"}
    SQL
    ActiveRecord::Base.sanitize_sql_array([sql, binds])
  end

  def sanitize_like(text)
    text.gsub(/[\\%_]/) { |char| "\\#{char}" }
  end

  def hit(group, id, title, subtitle, path)
    {
      group:    group,
      id:       id,
      title:    title.to_s,
      subtitle: subtitle.presence,
      url:      Familiar::AppPages.url_for(path),
      icon:     GROUPS.dig(group, :icon),
    }
  end

  def routes
    Rails.application.routes.url_helpers
  end
end

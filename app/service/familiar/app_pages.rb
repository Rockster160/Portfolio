module Familiar
  # The pages Familiar is allowed to hand somebody a link to.
  #
  # A closed list on purpose, for the same reason `cast_sigil` refuses to
  # invent a sigil name: a guessed URL fails silently. `/reminders` is not a
  # route, but a link to it looks exactly like a working one until it's tapped,
  # and then it's a 404 with no explanation. Everything here is a real path.
  #
  # URLs are ABSOLUTE. The familiar runs on its own subdomain, so a relative path
  # in a reply would resolve against `familiar.` and land nowhere.
  #
  # Owner-only pages are filtered out rather than labelled. `/system` is behind
  # `MeConstraint`, so offering it to anybody else is a link that bounces them -
  # worse than not mentioning it, because they can see it and can't use it.
  module AppPages
    module_function

    # `feature:` is not decoration. The reject below has been here since the
    # hearth arrived, and for a while only `interviews` used it - so somebody
    # without `chores` was still offered the chore grid, the pebble balance and
    # the completion history, three links to pages that can only be empty for
    # them. Tag a page with the feature its data comes
    # from, or it gets handed to people who have none of it.
    #
    # `links` is deliberately untagged: `link_records` is core, and a pairing
    # can join a list item to an agenda task without a chore anywhere in it.
    PAGES = [
      { name: :chores,         path: "/chores",          feature: :chores,     about: "The chore grid - every chore, tap to complete" },
      { name: :chores_today,   path: "/chores/today",    feature: :chores,     about: "Just today's chores" },
      { name: :chores_balance, path: "/chores/balance",  feature: :chores,     about: "Pebble balance and what's been earned" },
      { name: :chores_history, path: "/chores/history",  feature: :chores,     about: "What's been completed, and by whom" },
      { name: :links,          path: "/chores/links",    about: "Record links - which record follows which. Add, edit, and remove them here" },
      { name: :lists,          path: "/lists",           feature: :lists,      about: "The index of every list. ONE list is linked from the `lists` block instead - its `url` template with that list's id - so link that, not this" },
      { name: :agenda,         path: "/agenda",          feature: :agenda,     about: "The calendar and agenda items" },
      { name: :interviews,     path: "/interviews",      feature: :job_search, about: "The job-application board - every application and its timeline of notes. ONE application is linked from the `job_search` block instead - its `url` template with that application's id" },
      { name: :summons,        path: "/summons",         feature: :summons,    about: "Survey and question history" },
      { name: :spells,         path: "/arcana",          feature: :arcana,     about: "Arcana spells - the editor" },
      { name: :arcana_logs,    path: "/arcana/logs",     feature: :arcana,     about: "Recent Arcana spell casts" },
      { name: :boards,         path: "/quests",          feature: :events,     about: "Their boards - workout plans, workouts done in sets, and a game's daily quests. Each board they have is its own page below" },
      { name: :briefing,       path: "/app/briefing",    about: "What their Today briefing includes, and their own prompt added to every one" },
      { name: :kitchen,        path: "/kitchen",          subdomain: :familiar, about: "The kitchen screen - quick timers, recipes and its buttons" },
      { name: :kitchen_manage, path: "/kitchen/settings", subdomain: :familiar, about: "Managing the kitchen screen - what it shows and its buttons" },
      { name: :system,         path: "/system",          about: "System dashboards - connections, GPT spend, Sidekiq, PgHero", owner_only: true },
    ].freeze

    def for_user(user)
      return [] if user.nil?

      pages = PAGES.reject { |page| page[:owner_only] && !owner?(user) }
      # A page for a feature they don't hold is the same mistake as an
      # owner-only one: the talent and the context section behind it are already
      # gone, so a link to it is an invitation to a page that can only be empty.
      pages = pages.reject { |page| page[:feature] && !Familiar::Features.enabled?(user, page[:feature]) }
      pages = pages.map { |page|
        { name: page[:name], url: url_for(page[:path], subdomain: page[:subdomain]), about: page[:about] }
      }
      pages + boards(user)
    end

    # Each board under its own name, since the page people mean is the board
    # itself and its number is nothing anyone could guess.
    def boards(user)
      return [] unless Familiar::Features.enabled?(user, :events)

      planned = TrainerPlan.boards(user).to_set(&:id)
      user.quest_boards.order(:id).pluck(:id, :name, :kind).map { |id, name, kind|
        about = kind == "trainer" ? "Their workout board, done in sets" : "Their quest board"
        about = "Their workout plan - its calendar of days and videos" if planned.include?(id)
        { name: name, url: url_for("/quests/#{id}"), about: about }
      }
    end

    # A page routed only on the Familiar's own host (the kitchen) 404s on the
    # main one, so it carries its subdomain.
    def url_for(path, subdomain: nil)
      "#{host(subdomain:)}#{path}"
    end

    def owner?(user)
      user.respond_to?(:me?) && user.me?
    rescue StandardError
      false
    end

    # Built from the same options the mailers and URL helpers use, so this
    # tracks the environment rather than hardcoding a domain that would be
    # wrong in development.
    def host(subdomain: nil)
      opts = Rails.application.routes.default_url_options
      protocol = opts[:protocol].presence || "https://"
      protocol = "#{protocol}://" unless protocol.include?("//")
      port = (":#{opts[:port]}" if opts[:port].present?)
      "#{protocol}#{"#{subdomain}." if subdomain}#{opts[:host] || "ardesian.com"}#{port}"
    end
  end
end

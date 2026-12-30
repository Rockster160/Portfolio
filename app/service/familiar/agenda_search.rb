module Familiar
  # Finding something on the calendar by name, outside the window the context
  # already carries.
  #
  # `today_agenda` is today and `upcoming_agenda` is the next eight days, and
  # for a long time that was everything Familiar could see. "When is my next 1-1
  # with Eric?" is not answerable from eight days of calendar, but it LOOKS
  # answerable — there is always something in the window — so it got answered
  # from whatever was nearest. Prod Aug 3: the reply named 11:00 AM Wednesday,
  # which is a real 11:00 AM Wednesday item called "Zoom meet with Bri", and it
  # took three rounds of being told otherwise before it backed down.
  #
  # Same calendars as the briefing (Familiar::Context.agenda_source_map), so a
  # search can never surface something the rest of Familiar can't see.
  module AgendaSearch
    module_function

    DEFAULT_DAYS = 180
    MAX_DAYS     = 1_095
    LIMIT        = 12

    # Which side of now to look at. "When is my NEXT dentist" and "when did I
    # LAST see Eric" are the same lookup pointed opposite ways, and answering
    # one with the other is worse than saying nothing.
    DIRECTIONS = %i[upcoming past any].freeze

    # Words that say what KIND of thing it is rather than which one. "The pilaf
    # dinner" is a series called "Kevin's meal & pilaf".
    LOOSE_SKIP = %w[the a an my our dinner lunch breakfast event thing meeting appointment].freeze

    # The phrase as they said it first. When that finds nothing, any of its
    # telling words - so a name said differently from how it was saved still
    # turns up, rather than coming back as not on the calendar at all. Only
    # when no name has it is the phrase looked for in the notes and location,
    # so a thing called that always outranks one that merely mentions it.
    NAME_ONLY = %w[name].freeze
    WITH_DETAILS = %w[name notes location].freeze

    def call(user:, query:, direction: :upcoming, days: DEFAULT_DAYS, limit: LIMIT)
      phrase = query.to_s.strip.downcase
      found  = lookup(user, [phrase].compact_blank, direction, days, limit)
      return found if found[:items].any?

      words = phrase.scan(/[[:alnum:]']+/).reject { |w| w.length < 3 || LOOSE_SKIP.include?(w) }
      unless words.empty? || words == [phrase]
        found = lookup(user, words, direction, days, limit)
        return found if found[:items].any?
      end
      return found if phrase.empty?

      lookup(user, [phrase], direction, days, limit, columns: WITH_DETAILS)
    end

    def lookup(user, terms, direction, days, limit, columns: NAME_ONLY)
      sources = Familiar::Context.agenda_source_map(user)
      return { items: [], total: 0, sources: {} } if sources.empty?

      scope = named(on_theirs(user, sources).where.not(status: :cancelled), terms, columns)
      scope = scope.where(start_at: window(direction, days))

      # Nearest to now first, whichever way we're facing: the answer to "when's
      # my next X" is the soonest one, and to "when did I last X" the most
      # recent. Ordering by date alone gets one of those two backwards.
      order = direction.to_sym == :past ? { start_at: :desc } : { start_at: :asc }
      items = scope.includes(:agenda, :agenda_schedule).order(order).limit(limit).to_a

      phantoms = unmaterialized(user, sources, terms, direction, days, limit, columns)
      if phantoms.any?
        items = (items + phantoms).sort_by(&:start_at)
        items = items.reverse if direction.to_sym == :past
        items = items.first(limit)
      end

      { items: items, total: scope.count + phantoms.length, sources: sources }
    end

    # Everything on a calendar of theirs, and the events they were asked to elsewhere.
    def on_theirs(user, sources)
      AgendaItem.where(agenda_id: sources.keys).or(user.asked_agenda_items)
    end

    # Occurrences of a repeating series that have no row yet.
    #
    # AgendaSchedule::MATERIALIZE_WINDOW is 30 hours, so a weekly series created
    # on Sunday evening has exactly one real row and four rules. Searching
    # AgendaItem alone therefore cannot see a series Familiar itself created a
    # minute earlier: five dinners go on, and then several turns insist the
    # other four aren't there - "the others don't seem to be sitting there under
    # those exact titles". They are on the calendar the whole time; the
    # browser expands the rule (Agenda.items_for_range_in) and this didn't.
    #
    # Phantoms are unsaved AgendaItems, exactly as the calendar builds them, so
    # everything downstream reads them like any other row. They carry no `id` -
    # see `row` and TalentContext#resolve_agenda_item, both of which key off the
    # schedule for a series.
    # Any of the terms, anywhere in any of `columns`. None at all is everything.
    def named(scope, terms, columns=NAME_ONLY)
      return scope if terms.empty?

      each = columns.map { |column| "LOWER(COALESCE(#{column}, '')) LIKE ?" }.join(" OR ")
      clause = Array.new(terms.length, "(#{each})").join(" OR ")
      likes = terms.flat_map { |t| Array.new(columns.length, "%#{AgendaItem.sanitize_sql_like(t)}%") }
      scope.where(clause, *likes)
    end

    def unmaterialized(user, sources, terms, direction, days, limit, columns=NAME_ONLY)
      window = window(direction, days)
      zone   = ActiveSupport::TimeZone[user.timezone] || Time.zone
      from   = window.first.in_time_zone(zone).to_date
      to     = window.last.in_time_zone(zone).to_date

      schedules = AgendaSchedule.where(agenda_id: sources.keys).active_between(from, to)
      schedules = named(schedules, terms, columns)
      schedules = schedules.includes(:agenda, :agenda_items).limit(limit).to_a
      return [] if schedules.empty?

      dates = direction.to_sym == :past ? (from..to).to_a.reverse : (from..to).to_a
      schedules.flat_map { |schedule| occurrences_for(schedule, dates, limit) }
    end

    # Up to `limit` occurrences of one rule, skipping the dates that already
    # have a row - those came back from the AgendaItem query and a phantom
    # beside one would be the same evening listed twice.
    def occurrences_for(schedule, dates, limit)
      taken = schedule.agenda_items.reject(&:detached_at).to_set(&:occurrence_date)
      found = []
      dates.each { |date|
        break if found.length >= limit
        next if taken.include?(date) || !schedule.matches?(date)

        found << schedule.build_phantom(date)
      }
      found
    end

    def window(direction, days)
      span = days.to_i.clamp(1, MAX_DAYS).days
      case direction.to_sym
      when :past then (Time.current - span)...Time.current
      when :any  then (Time.current - span)..(Time.current + span)
      else            Time.current..(Time.current + span)
      end
    end

    # One line per hit. The id leads because edit_agenda_item takes it, and the
    # calendar name is on there because a partner's shared item is NOT theirs to
    # treat as a task — same distinction the briefing draws.
    def rows(items, user, sources=nil)
      sources ||= Familiar::Context.agenda_source_map(user)
      items.map { |item| row(item, user, sources[item.agenda_id]) }
    end

    # One handle shape for every occurrence, whether or not it has been written
    # down yet. `display_id` is `p-<schedule>-<date>` for one that hasn't, and
    # every door that takes an id — `AgendaItem.locate_for_user`,
    # `edit_agenda_item` — accepts it exactly like a number.
    #
    # It used to hand back `#s<schedule_id>` and say so, and the whole apparatus
    # around that told the model an occurrence past the materialize window
    # could only be changed as a SERIES. That is how the calendar happens to be
    # stored; the person looking at their Tuesday cannot see it and should not
    # be asked to care.
    def handle(item)
      item.display_id.present? ? "##{item.display_id}" : "#new"
    end

    def row(item, user, source=nil)
      local = item.start_at.in_time_zone(user.timezone)
      when_str = item.all_day ? local.strftime("%a %b %-e, %Y (all day)") : "#{local.strftime("%a %b %-e, %Y")} at #{Familiar::Clock.at(local)}"
      parts = [handle(item), item.name, when_str.sub(":00", "")]
      parts << "until #{clock(item.end_at, user)}" if ends_later?(item)
      # When they are back through the door, which for somebody else's item is
      # the ONLY figure on it that is about the asker's day. "I want to leave
      # once she gets back from her yoga that day" otherwise finds the yoga and
      # hands back a start time and nothing else, so Familiar asks for an end time
      # the app already has, and then for a drive home it has too.
      home_at = item.home_at(user)
      parts << "home by #{clock(home_at, user)}" if home_at
      # The FULL address, and the only place it appears. Everything ambient
      # carries `Familiar::Place.short` because a briefing reading out a ZIP is
      # the thing that got this changed - but "what's the address" is a real
      # question, and a search is how it gets asked. Rows carried no place at
      # all before this, so "where is the plunge" had nothing to answer from.
      parts << "at #{item.location.to_s.strip}" if item.location.to_s.strip.present?
      parts << Familiar::AgendaTravelBy.phrase(item.travel_mode) if item.location.to_s.strip.present? || item.by_call?
      parts << "on #{item.agenda&.name}" if item.agenda&.name.present?
      parts << "#{source[:owner]}'s, not theirs" if source && source[:mine] == false
      parts << "repeats" if item.agenda_schedule_id.present?
      guests = item.guest_list
      parts << "guest list: #{guests.map { |guest| "#{guest[:name]} (#{guest[:status]})" }.join(", ")}" if guests.any?
      parts.compact.join(" · ")
    end

    # An end worth printing: a real span, on a timed item. A task carries an
    # end equal to its start and an all-day covers the date already.
    def ends_later?(item)
      return false if item.all_day || item.end_at.blank? || item.start_at.blank?

      item.end_at > item.start_at
    end

    def clock(time, user)
      return nil if time.blank?

      Familiar::Clock.at(time, zone: user.timezone)
    end
  end
end

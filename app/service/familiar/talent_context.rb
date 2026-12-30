module Familiar
  # Passed to every talent's confirm/label/execute/receipt proc. Wraps the
  # user + current proposal state and centralizes the "resolve a fuzzy name
  # to a domain record" logic so talent files stay short.
  #
  # Resolvers return the top candidate silently; ambiguity is the persona's
  # problem (it should ask the user via a follow-up message).
  class TalentContext
    # `said` is the message being answered, for a guard whose question depends
    # on how the person put it. Empty outside a turn.
    #
    # `turn_began` is when that turn started. Steps run as the turn makes them,
    # so a guard asking "is this already recorded?" would otherwise find what
    # an earlier step of the same request just recorded.
    #
    # `called` is every talent the turn has called before this one, by name,
    # for a guard that refuses until something has been looked at first.
    attr_reader :user, :proposal, :conversation, :said, :turn_began

    def initialize(user, proposal: nil, conversation: nil, said: nil, turn_began: nil, called: nil)
      @user         = user
      @proposal     = proposal
      @conversation = conversation
      @said         = said.to_s
      @turn_began   = turn_began
      @called       = Set.new(called)
    end

    def called?(name)
      @called.include?(name.to_sym)
    end

    # The pet's display name for the thread this talent ran in ("Byte"/"Moss"/
    # "Suki"). Falls back to the user's default when a conversation isn't in scope.
    def familiar_name
      theme = conversation&.familiar_theme || Conversation.default_theme_for(user)
      Conversation.display_name_for(theme)
    end

    # ---- chores ----

    # How far a typo may be from a real chore name before we stop guessing,
    # as a share of what was typed. `complete_chore` runs the moment it
    # resolves, so a wrong guess writes a completion for a chore nobody did:
    # unbounded, the nearest-neighbour fallback answered "waters" with
    # "Shower" — the least-bad of a bad field, and 5 edits away from what was
    # asked for. Roughly a third lets ordinary typos through ("brush teth")
    # while a word that simply isn't there resolves to nothing, which raises,
    # which makes Familiar ask instead of act.
    FUZZY_TOLERANCE = 0.34

    # Edit distance, on the singleton because it belongs to nothing in
    # particular - Familiar::Inventory ranks box names with the same one, and two
    # copies of a Levenshtein is two places for a fuzzy match to drift.
    def self.levenshtein(a, b)
      m, n = a.length, b.length
      return n if m.zero?
      return m if n.zero?

      d = Array.new(m + 1) { Array.new(n + 1, 0) }
      (0..m).each { |i| d[i][0] = i }
      (0..n).each { |j| d[0][j] = j }
      (1..m).each { |i|
        (1..n).each { |j|
          cost = a[i - 1] == b[j - 1] ? 0 : 1
          d[i][j] = [d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost].min
        }
      }
      d[m][n]
    end

    # Words that say HOW MANY, not WHICH.
    #
    # "another water" is water, again - the chore is `water` and the rest is the
    # request wrapped around it. Matching runs one way only (does a chore NAME
    # contain what they said), so every one of these wrappers used to miss:
    # "water" resolved and "another water", "one more water" and "water again"
    # did not, which is the shape a person's own words arrive in.
    REPEAT_WORDS = /
      \b(?: another | again | one \s+ more | 1 \s+ more | more | extra
          | additional | an \s+ extra | a \s+ second | second )\b
    /xi

    def resolve_chore(name)
      return nil if name.blank?

      candidates = user.accessible_chores.to_a
      needle     = name.to_s.downcase.strip
      direct     = match_chore(candidates, needle)
      return direct if direct

      # Only once the name as given has failed, so a chore genuinely CALLED
      # "Second Coat" or "Extra Laundry" is still found by its own name first.
      variants(needle).each { |variant|
        found = match_chore(candidates, variant)
        return found if found
      }

      nil
    end

    # What else the same request could be called. Repeat words come off first,
    # then a plural is folded back to the singular - "waters" is the same ask as
    # "water", and it's the one the FUZZY_TOLERANCE comment records answering to
    # "Shower" back when the fallback was wide enough to reach it.
    def variants(needle)
      trimmed = needle.gsub(REPEAT_WORDS, " ").squish
      [trimmed, trimmed.singularize].uniq.reject { |v| v.blank? || v == needle }
    end

    def match_chore(candidates, needle)
      exact = candidates.find { |c| c.name.to_s.downcase == needle }
      return exact if exact

      best_contained(candidates, needle) || by_alias(candidates, needle) ||
        nearest_name(candidates, needle)
    end

    # The other names a chore goes by, which until now nothing read.
    #
    # Without it, "Mark refill drinks done an hour ago" writes a completion
    # against a chore called `Refill Item` when the one meant is `Restock Soda`,
    # whose `aliases` column holds ["refill", "drinks", "fridge"] - both of the
    # words used, in the column, verbatim. `aliases_array` has existed on the model, been
    # serialized, and been editable in the chore form the whole time; the
    # matcher only ever looked at `name`, so the one chore he could not have
    # named more clearly was the one chore that could not be found.
    #
    # BELOW `best_contained`, so nothing that resolves today changes: an alias
    # is an extra door, not a replacement for the front one. "refill" still
    # reaches `Refill Item` by its name.
    #
    # ONE match or none. "refill" alone is an alias of four different chores,
    # and picking the lowest id out of those is the false-record `FUZZY_TOLERANCE`
    # exists to prevent - so several matches declines, falls through, and comes
    # out as the disambiguation card `no_chore!` already builds.
    def by_alias(candidates, needle)
      hits = candidates.select { |c| handles_cover?(c, needle) }
      hits.one? ? hits.first : nil
    end

    # Is what they said made up ENTIRELY of this chore's own handles?
    #
    # Greedy, longest handle first, and whole-word: each one that appears in
    # what they said is struck out, and it matches only if nothing meaningful
    # survives. "refill drinks" against 42 strikes "refill" and then "drinks"
    # and comes out empty. Against 121 (`Restock Protein`, aliases "refill" and
    # "protein drinks") it strikes "refill" and leaves "drinks" standing, which
    # is the whole reason this is a covering test rather than a word-overlap
    # score - the near miss has to LOSE, not merely rank second.
    def handles_cover?(chore, needle)
      handles = (chore.aliases_array + [chore.name.to_s]).filter_map { |h| h.to_s.downcase.strip.presence }
      rest    = needle.dup
      handles.sort_by { |h| -h.length }.each { |h|
        rest = rest.gsub(/(?<![a-z0-9])#{Regexp.escape(h)}(?![a-z0-9])/, " ")
      }
      rest != needle && significant_words(rest).empty?
    end

    # Words that carry no chore in them, so a needle made only of these has
    # nothing to suggest from.
    CHORE_STOPWORDS = (
      %w[a an the one more another other some any my our it that this] +
      %w[again done did do next last of for to and or]
    ).freeze

    # What they might have meant, for when nothing resolved.
    #
    # Returning nil rather than guessing is correct and stays that way - see
    # FUZZY_TOLERANCE, where "waters" answering to "Shower" is the thing being
    # prevented, and a completion written against the wrong chore is a false
    # record nobody can see is false. What was missing is the other half: the
    # model got back the bare fact that its string missed, and nothing else.
    #
    # "Water cup yesterday" resolves when the model passes the exact name, and
    # "Add it as one more" or "mark another water done yesterday" seconds later
    # both fail, because the model passes the person's own phrasing and `resolve_chore`
    # only ever asks whether a chore NAME contains the needle - never the other
    # way round, so every superset of a real name misses. "one more water",
    # "another water" and "water cup" all resolve to nothing while bare "water"
    # resolves cleanly.
    #
    # Twice Familiar could do no better than ask which chore was meant, and the
    # third attempt gave up on chores entirely and wrote an ActionEvent instead
    # (msg 3805), reporting it as though the chore had been marked. The water
    # asked for twice was never recorded anywhere.
    #
    # So: name the near misses in the failure. A retry then picks from a list
    # instead of guessing again, and it happens inside the same turn.
    def chore_suggestions(name, limit: 4)
      words = significant_words(name)
      return [] if words.empty?

      scored = user.accessible_chores.to_a.filter_map { |c|
        # Aliases count here for the same reason they count in `by_alias`: a
        # chore whose alias list holds both of the words they used cannot be
        # allowed to sit outside the near-miss list while one sharing a single
        # word tops it: a chore unreachable from the words used by NAME leaves
        # the model picking its second guess from a list that excludes the
        # right answer.
        parts  = significant_words("#{c.name} #{c.aliases_array.join(' ')}")
        shared = words.count { |w| parts.any? { |p| p.start_with?(w) || w.start_with?(p) } }
        [shared, c.name.to_s] if shared.positive?
      }
      # Most words in common first; the shortest name breaks a tie, on the same
      # reasoning as best_contained - the least padding around the match.
      scored.sort_by { |shared, chore_name| [-shared, chore_name.length] }.first(limit).map(&:last)
    end

    # The failure `complete_chore` and `edit_chore` raise, with those near
    # misses folded in. One place, because a resolve that misses reads the same
    # whichever talent asked.
    def no_chore_error(name, suffix: nil)
      near = chore_suggestions(name)
      base = "no chore matching #{name.inspect}"
      base = "#{base} #{suffix}" if suffix.present?
      return base if near.empty?

      "#{base} - the closest names are #{near.join(", ")}. " \
        "Call again with one of those EXACTLY if one is what they meant, " \
        "or ask them which. Never substitute another talent for the chore."
    end

    # The failure to RAISE, which is the sentence above plus the candidates
    # themselves.
    #
    # "Log load dishwasher" could be `Light Load Dishes` or `Medium~Normal Load
    # Dishes`, and answering with a sentence asking which means a chore name has
    # to be typed back at it. Familiar::Disambiguation
    # puts them on screen and a tap runs the completion.
    #
    # ONE near miss gets a card too. "I couldn't find anything called X - did
    # you mean Y?" with a button under it is one tap; the same sentence without
    # one is a whole corrected message. The words still say what happened, so
    # the button adds a shortcut rather than hiding anything.
    def no_chore!(name, suffix: nil, arg: :chore)
      message = no_chore_error(name, suffix: suffix)
      near    = chore_suggestions(name)
      raise message if near.empty?

      raise ::Familiar::Ambiguous.new(
        message,
        arg:     arg,
        prompt:  chore_prompt(name, near),
        options: near.map { |chore_name| { value: chore_name, label: chore_name } },
      )
    end

    def chore_prompt(name, near)
      opener = "I couldn't find anything called #{name.to_s.strip.inspect}"
      return "#{opener} - did you mean #{near.first}?" if near.length == 1

      "#{opener}. Which one did you mean?"
    end

    # Whole words worth matching on. Short ones are dropped rather than
    # stopworded: two-letter fragments match INSIDE longer words ("as" sits in
    # "wash"), which is how "add it as one more" came back suggesting a
    # bowl-washing. Prefix comparison rather than equality so a plural or a
    # participle still counts - "waters" and "watering" are both "water".
    def significant_words(text)
      text.to_s.downcase.scan(/[a-z0-9]+/).select { |w| w.length >= 3 } - CHORE_STOPWORDS
    end

    def resolve_chore_completion(chore_or_name, hint: :last)
      resolve_chore_completions(chore_or_name, hint: hint, limit: 1).first
    end

    # Newest-first. `limit` is what "put that note on both waters" needs:
    # `complete_chore(count: 2)` writes two separate rows, so an edit aimed at
    # "the ones you just did" has to reach more than the single latest.
    def resolve_chore_completions(chore_or_name, hint: :last, limit: 1)
      chore = chore_or_name.is_a?(Chore) ? chore_or_name : resolve_chore(chore_or_name)
      return [] if chore.nil?

      # Theirs, plus any they RECORDED for a housemate. A completion credited to
      # someone else carries THAT person's user_id, so a scope of the caller's
      # own rows can't reach the one they just marked - and "no, undo that" a
      # breath later is the likeliest next thing anyone says about it.
      scope = ChoreCompletion.where(
        chore_id: chore.id,
      ).where(
        "chore_completions.user_id = :id OR chore_completions.recorded_by_user_id = :id", id: user.id
      ).order(
        completed_at: :desc,
      )
      scope = case hint.to_sym
      when :today     then scope.where(completed_at: Familiar::Day.range(user).first..)
      when :yesterday then scope.where(completed_at: yesterday_range(user))
      else                 scope
      end
      scope.limit([limit.to_i, 1].max).to_a
    end

    # ---- lists ----

    def resolve_list(name)
      found = user.list_by_name(name.to_s)
      ambiguous_list!(name) if found.nil?
      found
    end

    # A list name that MISSED, with more than one list it could have been.
    #
    # `List.by_name_for_user` matches one way only - the phrase they said has to
    # CONTAIN the list's name - so "put it on the grocery list" resolves to
    # nothing at all when the lists are called `Grocery Staples` and `Grocery
    # Costco`, and the old answer was "no list matching \"grocery\"" with both
    # of them sitting right there. Same shape as the chore resolver's near
    # misses, and the same answer: put them on screen.
    #
    # Whole words on the LEADING edge, the rule `starts_on_a_word?` exists for,
    # so `grocery` reaches `Grocery Staples` and `cery` reaches nothing.
    def ambiguous_list!(name)
      needle = name.to_s.downcase.strip
      return if needle.blank?

      hits = user.ordered_lists.select { |list| starts_on_a_word?(list.name, needle) }
      return if hits.empty?

      shown  = hits.first(::Familiar::Disambiguation::MAX_OPTIONS)
      names  = shown.map { |list| list.name.to_s }
      opener = "I couldn't find a list called #{name.to_s.strip.inspect}"
      raise ::Familiar::Ambiguous.new(
        "no list matching #{name.to_s.strip.inspect} - the closest are #{names.to_sentence}. " \
        "Call again with one of those EXACTLY if one is what they meant, or ask them which",
        arg:     :list,
        prompt:  (names.length == 1 ? "#{opener} - did you mean #{names.first}?" : "#{opener}. Which one did you mean?"),
        options: shown.map { |list| { value: list.name.to_s, label: list.name.to_s } },
      )
    end

    def resolve_list_item(list_or_name, item_name)
      list = list_or_name.is_a?(List) ? list_or_name : resolve_list(list_or_name)
      return nil if list.nil?

      list.list_items.by_formatted_name(item_name.to_s)
    end

    # ---- events ----

    def resolve_event(name, hint: :last)
      return nil if name.blank?

      scope = user.action_events.where("LOWER(name) LIKE ?", "%#{name.to_s.downcase}%")
      case hint.to_s
      when "today"        then scope.where(timestamp: Familiar::Day.range(user).first..).order(timestamp: :desc).first
      when "yesterday"    then scope.where(timestamp: yesterday_range(user)).order(timestamp: :desc).first
      when "this morning" then scope.where(timestamp: Familiar::Day.range(user).first...Familiar::Day.at(user, hour: 12)).order(timestamp: :desc).first
      when /^\d+$/        then scope.find_by(id: hint.to_i)
      else                     scope.order(timestamp: :desc).first
      end
    end

    # The perceived day before this one, as a half-open range of real Times.
    #
    # `Date#all_day` and `Date#beginning_of_day` both resolve in `Time.zone`,
    # which is UTC app-wide — so on a UTC-6 account "today" started at 6pm the
    # previous evening and "yesterday" was a window six hours out of step. Every
    # boundary here goes through Familiar::Day, which builds them in the person's
    # own zone and rolls the day at 3am like the rest of Familiar does.
    def yesterday_range(user)
      start, finish = Familiar::Day.range(user, date: user.perceived_today - 1.day)
      start...finish
    end

    # ---- agenda ----

    # How far ahead to look for the next occurrence of a rule that has no rows.
    # A weekly series answers inside a week; a monthly one needs the month.
    SERIES_LOOKAHEAD = 45.days

    # `editable: false` for a LOOK. A partner's calendar is shared in as a viewer,
    # so it is out of `editable_agendas` — correct for a write, and wrong for
    # "how long does it take her to get home from yoga", which is a question
    # about the asker's own evening. See check_travel_time.
    def resolve_agenda_item(title, hint_date: nil, editable: true)
      return nil if title.blank?

      needle = title.to_s.downcase.strip
      # Editable rather than owned: a jointly-run calendar like "Ours" belongs to
      # one of the two people, so scoping to ownership meant the other one could
      # never edit anything on it — including something they'd just moved there.
      agendas = (editable ? user.editable_agendas : user.accessible_agendas).pluck(:id)
      asked = AgendaItem.none
      asked = user.asked_agenda_items unless editable
      item = agenda_item_on(agendas, needle, title, hint_date, asked: asked)
      return item if item || hint_date.blank?

      # A DATE HINT IS A HINT. Narrowing to nothing means the date was wrong,
      # not that the thing doesn't exist, so the lookup runs again without it
      # rather than reporting "no agenda item matching X" over a row sitting
      # right there.
      #
      # The date that is wrong is usually the one they SAID: "move the plunge
      # with Wil to the 14th" is a request whose only date is the destination,
      # and passing that as the hint asks for an item already on a day it is
      # being moved off, so nothing is found and nothing is done. The talent's
      # own argument now says which date it wants, and this is the half that
      # doesn't depend on the model reading it.
      #
      # Safe because the second pass is the same lookup with one filter fewer:
      # if it now matches two different things, `ambiguous_agenda_item!` asks,
      # exactly as it would have without a hint at all.
      agenda_item_on(agendas, needle, title, nil, asked: asked)
    end

    def agenda_item_on(agendas, needle, title, hint_date, asked: AgendaItem.none)
      scope = AgendaItem.where(agenda_id: agendas).or(asked)
      scope = scope.where("LOWER(name) LIKE ?", "%#{needle}%")
      if hint_date.present?
        # Midnight to midnight in THEIR zone. Parsed in Time.zone (UTC) it named
        # the six hours either side of the wrong boundary, so "the dentist thing
        # on Tuesday" could match Monday evening's item instead.
        day = (Time.zone.parse(hint_date.to_s)&.to_date rescue nil)
        if day
          from = Familiar::Day.at(user, hour: 0, date: day)
          scope = scope.where(start_at: from...(from + 1.day))
        end
      end
      found = scope.to_a.sort_by { |item| soonest_first(item.start_at) }
      ambiguous_agenda_item!(found, title) if found.length > 1

      found.first || unmaterialized_occurrence(agendas, needle, hint_date)
    end

    # The soonest one, which is what #ambiguous_agenda_item! below is built on:
    # it only raises when the names DIFFER, so same-name rows are settled by
    # this order alone. `start_at: :asc` settled them with the OLDEST, and a
    # Shower from four months ago was rewritten three times in four minutes
    # while the Shower two hours away sat untouched.
    #
    # Upcoming first, nearest to now, and a past one only when nothing is
    # coming. Absolute distance would read yesterday's occurrence as nearer
    # than tomorrow's, and a thing that already happened is not the one they
    # are asking to move.
    def soonest_first(at)
      seconds = at.to_i - Time.current.to_i
      [seconds.negative? ? 1 : 0, seconds.abs]
    end

    # Two DIFFERENT things whose names both carry what they said, which is a
    # choice; the same thing on four dates is not - a recurring dentist matching
    # its own next four occurrences has one right answer and it is the soonest.
    # So this keys on the name, and only raises when the names actually differ.
    #
    # `edit_agenda_item` is the only caller, which is the one where landing on
    # the wrong row rewrites something nobody asked about.
    def ambiguous_agenda_item!(found, title)
      by_name = found.group_by { |i| i.name.to_s.downcase }
      return if by_name.length < 2

      shown = by_name.values.map(&:first).first(::Familiar::Disambiguation::MAX_OPTIONS)
      raise ::Familiar::Ambiguous.new(
        "more than one thing on the calendar matches #{title.to_s.strip.inspect} - " \
        "#{shown.map { |i| i.name.to_s }.to_sentence}. Ask which one",
        arg:     :item,
        prompt:  "More than one thing on the calendar matches #{title.to_s.strip.inspect}. Which one did you mean?",
        options: shown.map { |item|
          { value: item.name.to_s, label: item.name.to_s, description: agenda_when(item) }
        },
      )
    end

    # When it is, in their own words, so two items with similar names are told
    # apart by the thing that actually separates them.
    def agenda_when(item)
      return nil if item.start_at.blank?

      local = item.start_at.in_time_zone(user.timezone)
      item.all_day ? local.strftime("%a %-d %b") : local.strftime("%a %-d %b, %-l:%M %p")
    end

    # A series occurrence that has no row yet.
    #
    # AgendaSchedule::MATERIALIZE_WINDOW only reaches 30 hours ahead, so four of
    # five dinners added at once exist purely as rules - and this
    # method's AgendaItem query is why "I'd need you to point at that specific
    # row" was the answer three times running. There was no row to point at.
    #
    # Returns an UNSAVED phantom, the same one the calendar renders, carrying
    # its `agenda_schedule`. edit_agenda_item reads that: an occurrence with no
    # row can only be changed through the rule that generates it.
    def unmaterialized_occurrence(agenda_ids, needle, hint_date)
      day  = (Time.zone.parse(hint_date.to_s)&.to_date rescue nil) if hint_date.present?
      from = day || Familiar::Day.today(user)
      schedules = AgendaSchedule
        .where(agenda_id: agenda_ids)
        .where("LOWER(name) LIKE ?", "%#{needle}%")
        .active_between(from, from + SERIES_LOOKAHEAD)
        .order(:id)
        .to_a
      return nil if schedules.empty?

      dates = day ? [day] : (from..(from + SERIES_LOOKAHEAD)).to_a
      dates.each { |date|
        hit = schedules.find { |sc| sc.matches?(date) }
        return hit.build_phantom(date) if hit
      }
      nil
    rescue StandardError => e
      Rails.logger.warn("[Familiar::TalentContext] series lookup failed: #{e.class}: #{e.message}")
      nil
    end

    # An item the person already has that looks like the one being added — same
    # title, same day, starting within the hour. That combination is much more
    # often a move they phrased as an add than two real things, so add_agenda_item
    # mentions it rather than quietly making a second copy.
    def existing_agenda_twin(title, at)
      return nil if title.blank?

      start = at.respond_to?(:strftime) ? at : resolve_time(at)
      return nil if start.nil?

      AgendaItem
        .where(agenda_id: user.editable_agendas.select(:id))
        .where("LOWER(name) = ?", title.to_s.downcase.strip)
        .where(start_at: (start - 1.hour)..(start + 1.hour))
        .where.not(status: :cancelled)
        .order(:start_at)
        .first
    rescue StandardError => e
      Rails.logger.warn("[Familiar::TalentContext] twin lookup failed: #{e.class}: #{e.message}")
      nil
    end

    # How long the drive to `location` takes, for an item that does not exist
    # yet.
    #
    # AgendaTravelChain owns this once the row is there: it links the day into a
    # chain and measures each leg from the PREVIOUS stop, which is why
    # edit_agenda_item can work a leave time back off `item.travel_seconds` and
    # add_agenda_item cannot - at creation there is nothing to chain. So this
    # takes the last place they are due to be before then, falling back to home,
    # which is what the chain itself uses for the first item of a day.
    #
    # It decides the START only. The real leg is recomputed by the chain a
    # moment later (AgendaItem's after_commit enqueues it), so a wrong guess at
    # the origin moves the leave-by ping and never the row.
    def drive_seconds_to(location, at:, mode: :driving)
      return nil if location.blank? || at.blank?

      resolver = ::AgendaTravelChain::Resolver.new(user)
      # Only a drive rolls on from the stop before it; a walk leaves from home,
      # the same as the chain measures it.
      previous = previous_stop_location(at) if mode.to_s == "driving"
      from     = previous.presence || resolver.home&.street.to_s
      return nil if from.blank?

      resolver.travel_seconds(from, location, at: at, mode: mode)
    rescue StandardError => e
      Rails.logger.warn("[Familiar::TalentContext] drive lookup failed: #{e.class}: #{e.message}")
      nil
    end

    # Where they are coming FROM: the last thing on any calendar they can see
    # that starts before this and has somewhere to be. Anything without a
    # location is not a place they had to drive to, so it can't be an origin.
    def previous_stop_location(at)
      day = at.in_time_zone(user.timezone).to_date
      AgendaItem.where(
        agenda_id: user.accessible_agendas.select(:id),
        start_at:  day.in_time_zone(user.timezone)...at,
      ).where.not(
        status: :cancelled,
      ).where.not(
        location: [nil, ""],
      ).order(:start_at).last&.location
    end

    # A lookout already listening for exactly this condition. Same purpose as
    # existing_agenda_twin: surface it before Familiar speaks, so a second one is a
    # choice rather than a surprise.
    #
    # It's the invisible ones that hurt. Every deploy lookout listens on the same
    # bare `deploy`, so there is nothing in the request to tell one from another
    # - a forgotten one-shot behind a fresh repeating one pings twice for one
    # deploy. Two reminders for arriving home ("shower", "do laundry") hit this
    # too and are perfectly legitimate; the point is to mention it, never to
    # refuse. Two lookouts are twins when their attunements are the same.
    def existing_lookout_twin(scope, attunement, owner: user)
      Lookout.active.where(user_id: owner.id, invoked_scope: scope.to_s, attunement: attunement).order(:id).last
    rescue StandardError => e
      Rails.logger.warn("[Familiar::TalentContext] lookout twin lookup failed: #{e.class}: #{e.message}")
      nil
    end

    # The OTHER custom lookouts already armed on this scope.
    #
    # A twin is decided by string equality on the attunement, so it can only ever
    # catch an exact repeat — and a CORRECTION is never one. A doorbell-RING
    # lookout followed seconds later by "No, not doorbell ring - I want to know
    # the next time the doorbell SEES a person"
    # writes a second lookout with a different attunement, nothing cancels the
    # first, and 74 minutes on it delivered the exact ping he'd refused, in the
    # words he'd rejected.
    #
    # Deliberately NOT a similarity score over the attunement strings. Whether two
    # of them mean the same sensor isn't decidable from the text: a literal and
    # a regex can name one thing (`location:doorbell`, `location:/^Doorbell$/`),
    # and two attunements sharing a term can be on different ones. Guessing would
    # trade a miss for a confident wrong answer.
    #
    # Bounded by RECENT instead, which is what actually separates a correction
    # from a second opinion. Watching the Claude list and the Shopping list are
    # both `item` and have nothing to do with each other; warning on every pair
    # that shares a scope would put a cancel offer in front of lookouts nobody
    # asked about. A correction, though, lands seconds later - these two were 31
    # apart - so the window is the signal, not the string.
    RECENT_SIBLING = 10.minutes

    def sibling_lookouts(scope, attunement, owner: user, limit: 3)
      return [] if attunement.blank?

      scoped = Lookout.active.where(user_id: owner.id, invoked_scope: scope.to_s)
      scoped = scoped.where.not(attunement: [nil, "", attunement])
      scoped = scoped.where(created_at: RECENT_SIBLING.ago..)
      scoped.order(:id).last(limit)
    rescue StandardError => e
      Rails.logger.warn("[Familiar::TalentContext] sibling lookout lookup failed: #{e.class}: #{e.message}")
      []
    end

    # ---- places ----

    # Resolve a spoken place ("costco", "the gym") to its canonical known
    # name via the user's AddressBook, so a location lookout matches the
    # name the arrival invocation actually carries (contact name, e.g.
    # "Costco"). Falls back to the raw name when there's no known place.
    def resolve_place(name)
      return nil if name.blank?

      user.address_book.match_contact(name)&.name || name.to_s.strip
    end

    # ---- agendas / calendars ----

    # Pick which calendar an agenda item lands on. Considers every LOCAL agenda
    # the person can write to (their own + editor-shared, e.g. a jointly-run
    # "Ours"). Google-synced agendas are excluded here - those need the app's
    # mirror-first add flow, which this talent doesn't do. Blank name → the
    # primary local agenda (lowest id). A named calendar fuzzy-matches so
    # "our" / "ours" / "our schedule" all reach "Ours 💕"; no match falls back
    # to the primary (and the confirm card shows the name so it's catchable).
    def writable_agendas
      user.editable_agendas.reject(&:managed_externally?).sort_by(&:id)
    end

    # `strict:` governs what an unmatched NAME does: nil, for the caller to
    # raise on, rather than the default calendar.
    #
    # Both agenda talents pass it. Add used not to, on the reasoning that the
    # fallback was catchable because the confirm card names the calendar - and
    # that loses: five dinners go to the wrong calendar under a reply naming
    # the right one, because the model writes back the
    # argument it passed rather than the receipt it got. A name nobody has is a
    # question, not a default.
    #
    # A BLANK name still resolves to the default, which is what "put it on the
    # calendar" means and is unaffected by this.
    def resolve_writable_agenda(name, strict: false)
      agendas = writable_agendas
      return nil if agendas.empty?

      default = default_agenda(agendas)
      q = normalize_calendar(name)
      return default if q.blank?

      match = (
        agendas.find { |a| normalize_calendar(a.name) == q } ||
        agendas.find { |a| normalize_calendar(a.name).include?(q) || q.include?(normalize_calendar(a.name)) } ||
        agendas.find { |a| calendar_token_match?(normalize_calendar(a.name), q) }
      )
      return match if match

      strict ? nil : default
    end

    # Where an item goes when nobody names a calendar. The person's own choice
    # if they've made one (AgendaPreference), otherwise the oldest writable
    # calendar — which is how "put it on Ours by default" used to be impossible
    # to honour no matter how many times it was said.
    def default_agenda(agendas=writable_agendas)
      return nil if agendas.empty?

      preferred = AgendaPreference.for(user).default_agenda_id
      agendas.find { |a| a.id == preferred.to_i } || agendas.first
    rescue StandardError => e
      Rails.logger.warn("[Familiar::TalentContext] default agenda lookup failed: #{e.class}: #{e.message}")
      agendas.first
    end

    # Resolve a spoken place to { "name" =>, "loc" => [lat,lng] } for a
    # location lookout. `loc` is the whole point: matching is coordinate-based,
    # so the lookout fires no matter which NAME the arrival invocation resolves to
    # (one physical spot carries several names - "TMS" and "Ketamine" both
    # happen at "Serenity"). Local-first cascade:
    #   1. a contact with this name -> its address coordinates
    #   2. an agenda item with this name -> resolve ITS location to coordinates
    #      (that location is often a different contact or a street for the same
    #      spot - this is how "TMS" reaches Serenity's coords)
    #   3. name only, no coords (matching falls back to name equality)
    def resolve_place_location(name)
      name = name.to_s.strip
      return { "name" => "", "known" => false } if name.blank?

      # 1. A known contact - its coordinates if it has them; still "known" by
      #    name if it doesn't (the arrival invocation resolves to the same contact
      #    name, so name-equality matching still fires).
      #    A contact named inside a longer phrase ("Horsetail Falls, Alpine,
      #    UT", "the plunge") is that contact too.
      contact = user.address_book.match_contact(name)
      addr = contact&.primary_address
      if contact.nil?
        addr = user.address_book.address_in_phrase(name)
        contact = addr&.contact
      end
      return place_hash(contact.name, addr&.street, addr&.loc, known: true) if contact

      # 2. The person's calendar - an event with this name carries the address
      #    for the spot (this is the "TMS -> Serenity" bridge).
      location = agenda_location_for(name)
      if location.present?
        via = coords_for_location(location)
        return place_hash(name, location, via, known: valid_loc?(via))
      end

      # 3. A general place (a real spot, not a private nickname), through the
      #    resolver that already knows a bare venue name geocodes CONFIDENTLY to
      #    the wrong continent: it throws away a result further away than anyone
      #    drives and falls through to Places, biased to where they are, which
      #    is the right talent for a bare name anyway.
      #
      #    `geocode` on its own put "Slackwater" at 39.982, -76.356 - a stretch
      #    of the Susquehanna in Pennsylvania, 1,867 miles from the house - and
      #    the lookout built on it could never fire. Neither arm of
      #    Lookout#place_matches? can save it: the coordinates are nowhere
      #    they will ever be, and the name fallback compares against the arrival
      #    payload's `location`, which is a nearby contact or a reverse-geocoded
      #    CITY and never a pub. A lookout that cannot fire looks exactly like one
      #    whose condition hasn't happened yet, so it just reads as waiting.
      spot = ::AgendaTravelChain::Resolver.new(user).resolve_location(name)
      if spot
        # The resolver hands the query straight back as the address when a
        # direct geocode answered it, so only a Places hit is a street worth
        # keeping next to the name.
        street = spot[:address].to_s.strip.presence
        street = nil if street&.casecmp(name)&.zero?
        return place_hash(name, street, [spot[:lat], spot[:lng]], known: true)
      end

      # 4. Nothing resolved - we genuinely don't know where this is.
      place_hash(name, nil, nil, known: false)
    end

    # Resolve a place for a WEATHER lookup to { label, lat, lng }. Blank →
    # home. Otherwise reuse the place cascade (contact → agenda), then fall
    # back to geocoding the raw string so general places / cities that aren't
    # saved anywhere ("the Plunge in Alpine", "Moab") still resolve. Returns
    # just { label } (no coords) when nothing resolves — the talent reports that
    # it couldn't find the spot rather than guessing.
    def resolve_weather_place(name)
      name = name.to_s.strip
      if name.blank?
        return { "label" => "home", "lat" => WeatherService::HOME_LAT, "lng" => WeatherService::HOME_LNG }
      end

      # resolve_place_location already cascades contact → agenda → nearby place.
      place = resolve_place_location(name)
      label = place["name"].presence || name
      loc   = place["loc"]
      return { "label" => label, "lat" => loc[0], "lng" => loc[1] } if valid_loc?(loc)

      # A place they ASK about is not a place they are driving to, so the
      # cascade's refusal to believe a far-away geocode is the wrong answer
      # here - "what's it like in Moab" and a trip two states over are both
      # ordinary. Raw geocode, which is what the note above has always said
      # this does.
      geo = user.address_book.geocode(name)
      return { "label" => label, "lat" => geo[0], "lng" => geo[1] } if valid_loc?(geo)

      { "label" => label }
    end

    # ---- arcana ----

    # Fuzzy-match a spell this person is allowed to invoke, by name.
    # Returns { id:, name:, attunement:, scope:, plain: } or nil.
    #
    # `plain` is whether the attunement is a bare scope token. Those fire on the
    # name alone; anything with `:` filters needs a payload built to satisfy
    # them, so a caller with nowhere to supply one (a lookout action, a saved
    # button) has to refuse rather than wire up something that never fires.
    def resolve_invocation(name)
      q = name.to_s.downcase.strip
      return nil if q.blank?

      candidates = user.accessible_spells.familiar_visible.where.not(attunement: [nil, ""])
        .pluck(:id, :name, :attunement)
        .reject { |_, _, attunement| Familiar::Talents.sigil_attunement?(attunement) }

      match = candidates.find { |_, n, _| n.downcase == q }
      match ||= candidates.find { |_, n, _| n.downcase.start_with?(q) }
      match ||= candidates.find { |_, n, _| n.downcase.include?(q) }
      return nil if match.nil?

      id, spell_name, attunement = match
      {
        id:         id,
        name:       spell_name,
        attunement: attunement,
        scope:      attunement.to_s.strip.split(":").first,
        plain:      attunement.to_s.strip.match?(/\A[a-zA-Z][a-zA-Z0-9_-]*\z/),
      }
    end

    # Either kind of spell by name: `{ name:, kind: :sigil | :invocation }`,
    # or nil. Both kinds are searched together so the closest name wins
    # whichever it is - exact, then prefix, then contains. Within a tier,
    # `prefer` breaks the tie: "Whisper Quiet" is the prefix of a sigil and an
    # attuned spell both, and a call carrying arguments meant the sigil.
    def resolve_spell(name, prefer: nil)
      q = name.to_s.downcase.strip
      return nil if q.blank?

      candidates = user.accessible_spells.familiar_visible.where.not(attunement: [nil, ""]).pluck(:name, :attunement)
      candidates = candidates.map { |n, attunement|
        { name: n, kind: Familiar::Talents.sigil_attunement?(attunement) ? :sigil : :invocation }
      }
      candidates = candidates.sort_by { |c| c[:kind] == prefer ? 0 : 1 } if prefer

      candidates.find { |c| c[:name].downcase == q } ||
        candidates.find { |c| c[:name].downcase.start_with?(q) } ||
        candidates.find { |c| c[:name].downcase.include?(q) }
    end

    # ---- times ----

    # Every `iso_time` arg lands here eventually. Goes through parse_in_zone
    # rather than a bare Time.zone.parse because Time.zone is UTC app-wide: a
    # naive "2026-08-03T16:45:00" — the most natural thing for the model to
    # write — used to become 16:45 UTC, which is 10:45 AM on a UTC-6 calendar.
    def resolve_time(iso)
      return iso if iso.respond_to?(:strftime)

      parse_in_zone(iso.to_s)
    end

    # A time for something going ON the calendar, with the 12-hour slip undone.
    #
    # A calendar entry is nearly always ahead of you, and the two ways the model
    # gets a same-day time wrong both land it in the morning: writing 04:45 when
    # it means 16:45, and converting to UTC with the offset the wrong way round
    # (which, at UTC-6, is the same 12-hour error). Prod Aug 3: "move the shower
    # earlier" was answered with "Shower's now at 4:45 PM" and an `at` of
    # 10:45Z - 4:45 AM, eleven hours before the reply that announced it.
    #
    # Deliberately narrow. It can only ever touch a time that is TODAY, ALREADY
    # PAST, and still today once shifted - so a deliberate back-date to
    # yesterday, an ordinary future time, and a late-evening entry are all
    # untouched. Runs in `confirm` so the checklist row shows the corrected
    # time; a wrong guess is one untick away.
    # The END of a day named loosely - "today", "tomorrow", "3 days", "friday",
    # or a plain date. Used for bounding how long a lookout stays armed, where
    # "only today" has to mean all of today rather than this instant tomorrow.
    #
    # Returns nil for anything unreadable so the caller can say so; quietly
    # defaulting would arm a lookout forever that they asked to stop.
    RELATIVE_DAYS_RX = /\A(?:in\s+)?(\d+)\s*(day|days|week|weeks)\z/i
    WEEKDAY_NAMES    = %w[sunday monday tuesday wednesday thursday friday saturday].freeze

    # A DAY, phrased the way someone would say it out loud. The sibling of
    # `friendly_future`, which phrases a clock time; this one is for a bound
    # ("until tonight") where the hour is noise.
    def friendly_day(time)
      return "later" if time.nil?

      local = time.in_time_zone(user.timezone).to_date
      case (local - Time.current.in_time_zone(user.timezone).to_date).to_i
      when ..0   then "tonight"
      when 1     then "tomorrow"
      when 2..6  then local.strftime("%A")
      else            local.strftime("%b %-e")
      end
    end

    def end_of_day_for(phrase)
      text = phrase.to_s.strip.downcase
      return nil if text.empty?

      zone  = Familiar::Day.zone(user)
      today = Time.current.in_time_zone(zone).to_date
      date  = (
        case text
        when "today", "tonight"      then today
        when "tomorrow"              then today + 1
        when "this week", "the week" then today.end_of_week(:sunday)
        else                              relative_or_named_day(text, today)
        end
      )
      return nil if date.nil?

      zone.parse(date.iso8601)&.end_of_day
    end

    def relative_or_named_day(text, today)
      if (match = RELATIVE_DAYS_RX.match(text))
        count = match[1].to_i
        return today + (match[2].start_with?("week") ? count.weeks : count.days)
      end

      index = WEEKDAY_NAMES.index(text.delete_prefix("next ").strip)
      return next_weekday(today, index) if index

      Date.parse(text) rescue nil
    end

    def next_weekday(today, index)
      date = today + 1
      date += 1 until date.wday == index
      date
    end

    # A time already gone today lands at NOW. Nothing is nudged forward.
    #
    # This used to add 12 hours, on the theory that "4:45" written at 5 PM meant
    # 16:45. It guessed wrong far more than it guessed right, and the wrong
    # guesses were invisible: "today, finish the living room and bedroom" names
    # no hour anywhere, so the model writes the wall clock it was handed, that
    # resolves a few seconds later, and the items land twelve hours out - half a
    # day away from anything anyone said.
    #
    # An item at the current time is at worst where the conversation already is,
    # and it's visibly wrong if it's wrong. One half a day out reads as
    # deliberate and gets found at bedtime.
    def resolve_calendar_time(iso)
      time = resolve_time(iso)
      return nil if time.nil?

      now  = Time.current
      zone = Familiar::Day.zone(user)
      return time unless time < now && time.in_time_zone(zone).to_date == now.in_time_zone(zone).to_date

      now
    end

    # An explicit offset is authoritative; without one the string is their wall
    # clock, not the server's.
    HAS_OFFSET_RX = /[zZ]\z|[+-]\d{2}:?\d{2}\z/
    DATE_ONLY_RX  = /\A\d{4}-\d{2}-\d{2}\z/
    # What "no due date" looks like coming from the model.
    CLEAR_DUE     = %w[none clear never off null].freeze

    # A chore due DATE, as an instant inside the chore-day it names. Returns
    # :clear to unset one, or nil when there's nothing usable.
    #
    # Two traps here, and a bare date walks into both. Parsed in Time.zone
    # (UTC app-wide) "2026-08-05" is 6pm the previous evening locally — and the
    # chore day runs 4am to 4am, so even local midnight falls in the day BEFORE.
    # Either one marks a chore due a day early. A date on its own is therefore
    # anchored to the start of its chore day; anything naming a real clock time
    # is kept as the instant it names.
    #
    # A day said as a word ("tomorrow", "friday", "in 3 days") is counted from
    # the chore day rather than the calendar: at 12:40 AM "tomorrow" is the day
    # they wake up into, not the one after it.
    def resolve_due(text)
      str = text.to_s.strip
      return nil if str.empty?
      return :clear if CLEAR_DUE.include?(str.downcase)

      named = named_chore_day(str.downcase)
      return ChoreDay.starts_at(named, user) if named

      time = parse_in_zone(str)
      return nil if time.nil?
      return time unless str.match?(DATE_ONLY_RX)

      ChoreDay.starts_at(time.to_date, user)
    end

    def named_chore_day(text)
      today = ChoreDay.current(user)
      case text
      when "today", "tonight" then today
      when "tomorrow"         then today + 1
      else
        weekday = WEEKDAY_NAMES.include?(text.delete_prefix("next ").strip)
        relative_or_named_day(text, today) if weekday || text.match?(RELATIVE_DAYS_RX)
      end
    end

    def parse_in_zone(str)
      str.match?(HAS_OFFSET_RX) ? Time.zone.parse(str) : Familiar::Day.zone(user).parse(str)
    rescue ArgumentError
      nil
    end

    # Friendly future phrasing for a receipt/confirmation, in the user's zone:
    #   today            → "at 6:01pm"
    #   tomorrow         → "tomorrow at 6:01pm"
    #   within this week → "this Wednesday at 6:01pm"
    #   next week        → "next Wednesday at 6:01pm"
    #   further out      → "on Jul 15 at 6:01pm"
    # On-the-hour times drop the minutes ("6pm"). all_day drops the time.
    def friendly_future(time, all_day: false)
      return "later" if time.nil?

      local = time.in_time_zone(user.timezone)
      # Calendar-relative here (NOT the 3am perceived rollover the agenda uses):
      # this phrases a reminder's CLOCK time, so a 6pm reminder set at 1am should
      # read "at 6pm" (later today), never "tomorrow".
      today = Time.current.in_time_zone(user.timezone).to_date
      days  = (local.to_date - today).to_i

      day_prefix = case days
      when 0     then ""
      when 1     then "tomorrow "
      when 2..6  then "this #{local.strftime("%A")} "
      when 7..13 then "next #{local.strftime("%A")} "
      else            "on #{local.strftime("%b %-d")} "
      end

      return (day_prefix.strip.presence || "today").to_s.strip if all_day

      time_str = Familiar::Clock.at(local) # "6:01pm" / "6pm"
      "#{day_prefix}at #{time_str}"
    end

    # A chore's due stamp: a bare day is stored as the start of its chore day,
    # 4am, which is no time anyone set, so it reads as the day alone.
    def friendly_due(time)
      return friendly_future(time) if time.nil?

      day_start = ChoreDay.starts_at(ChoreDay.current(user, at: time), user)
      friendly_future(time, all_day: time.to_i == day_start.to_i)
    end

    # ---- household ----

    def resolve_household_user(name)
      return user if name.to_s.downcase.in?(%w[me myself i])
      return nil if user.chore_household_id.nil?

      user.chore_household.member_named(name)
    end

    private

    # Chores whose NAME contains what was typed, best first. Enumeration order
    # used to decide this, and enumeration order is arbitrary: "water" matches
    # both "Wash Water Bowls" (id 5) and "8oz Water" (id 9), so the lower id
    # won and someone logging that they drank something got three bowl-washings
    # marked off instead.
    #
    # Rank by how much of the name the needle accounts for. "water" is most of
    # "8oz Water" and a fifth of "Wash Water Bowls", which is the instinct a
    # person uses without thinking: the shorter name is the one that's ABOUT
    # the thing you said, the longer one merely mentions it.
    def best_contained(candidates, needle)
      hits = candidates.select { |c| starts_on_a_word?(c.name, needle) }
      return nil if hits.empty?

      hits.max_by { |c| needle.length.to_f / c.name.to_s.length }
    end

    # Does the name contain what they said STARTING at a word, rather than
    # anywhere at all?
    #
    # A bare include? lets a negating prefix disappear: "Log load dishwasher"
    # marks `Unload Dishwasher` done, because "unload dishwasher" contains
    # "load dishwasher". Loading and unloading are opposite jobs on the same
    # appliance, and the two chores plausibly meant - `Light Load Dishes` and
    # `Medium~Normal Load Dishes` -
    # were both in the roster. A completion written against the wrong chore is
    # the false record FUZZY_TOLERANCE exists to prevent, six lines up.
    #
    # The LEADING edge only. What comes after is ordinary inflection - "dish"
    # has to go on finding "Dishes" and "water" has to go on finding "Watering
    # the Beds" - and a suffix has never changed what a chore IS. A prefix does:
    # un-, re-, non-, dis- are the whole vocabulary of doing the opposite.
    def starts_on_a_word?(name, needle)
      name.to_s.downcase.match?(/(?<![a-z0-9])#{Regexp.escape(needle)}/)
    end

    # Nearest name by edit distance, but only when it's near ENOUGH to be a
    # typo of what they said rather than the closest thing in an empty field.
    #
    # The boundary rule above has to hold here too, or it changes nothing:
    # "unload dishwasher" is two edits from "load dishwasher" against a
    # tolerance of five, so the row best_contained just refused comes straight
    # back by the other route. A name carrying what they said with letters
    # glued to the front of it is not a typo of it - it is a different word.
    def nearest_name(candidates, needle)
      pool = candidates.reject { |c| glued_prefix?(c.name, needle) }
      best = pool.min_by { |c| levenshtein(c.name.to_s.downcase, needle) }
      return nil if best.nil?

      best if levenshtein(best.name.to_s.downcase, needle) <= [(needle.length * FUZZY_TOLERANCE).round, 1].max
    end

    def glued_prefix?(name, needle)
      name.to_s.downcase.include?(needle) && !starts_on_a_word?(name, needle)
    end

    # A lookout's stored place: coordinates are what matching uses; name is for
    # display; address is kept for legibility and as a human-readable record of
    # which spot the coords point at. Blank fields are dropped so the hash stays
    # tidy for name-only fallbacks.
    def place_hash(name, address, loc, known: true)
      place = { "name" => name.to_s.strip, "known" => known }
      place["address"] = address.to_s.strip if address.to_s.strip.present?
      place["loc"] = loc if valid_loc?(loc)
      place
    end

    def valid_loc?(loc)
      loc.is_a?(Array) && loc.compact.length == 2 && loc.all? { |v| v.to_f.nonzero? }
    end

    # Strip emoji/punctuation so "Ours 💕" → "ours".
    def normalize_calendar(str)
      str.to_s.downcase.gsub(/[^a-z0-9 ]+/, " ").squeeze(" ").strip
    end

    # Loose token match so "our"/"our schedule" hits "Ours": any word (3+ chars)
    # on one side is a prefix of a word on the other ("our" ⟂ "ours").
    def calendar_token_match?(agenda_name, query)
      aw = agenda_name.split.select { |w| w.length >= 3 }
      qw = query.split.select { |w| w.length >= 3 }
      aw.any? { |x| qw.any? { |y| x.start_with?(y) || y.start_with?(x) } }
    end

    # The location string of the agenda item whose name matches `name`, picking
    # the occurrence closest to now (past or future) so a recurring appointment
    # resolves to its usual spot. This is the "TMS -> Serenity" bridge: the
    # person books these as calendar events, and the event carries the address.
    def agenda_location_for(name)
      agenda_ids = Agenda.where(user_id: user.id).pluck(:id)
      return nil if agenda_ids.empty?

      AgendaItem.where(agenda_id: agenda_ids)
        .where("name ILIKE ?", name.to_s.strip)
        .where.not(location: [nil, ""])
        .order(Arel.sql("ABS(EXTRACT(EPOCH FROM (start_at - now())))"))
        .limit(1)
        .pick(:location)
    end

    # Turn an agenda location string into coordinates, local-first: it may be a
    # contact name ("Serenity") or a street ("3300 N Triumph Blvd ..."). Only
    # falls back to a (cached) geocode when neither is on file.
    # Lives on AddressBook because SuiteOnArrival needs the same answer; none
    # of it was ever about Familiar.
    def coords_for_location(location)
      user.address_book.coords_for_location(location)
    end

    def levenshtein(a, b)
      self.class.levenshtein(a, b)
    end
  end
end

module Familiar
  # Everything a Today briefing is about, gathered and decided in one place so
  # the companion's entire job is to say it well.
  #
  # One service collects every data point and hands them over; the companion
  # uses no tools and only has to phrase them.
  #
  # What that replaced: a two-thousand-word prompt describing where to look,
  # what to filter, what to drop and what not to say, plus five pre-send repairs
  # that stapled the facts back on when it didn't. Three briefings - three
  # people, three companions - would end on the same two sentences byte for
  # byte, because `with_weather` and `with_week_weather` had written them all
  # three times under the one paragraph the model actually wrote.
  #
  # So the deciding happens here, in Ruby, where it is testable and the same
  # every day. The prompt that carries this says how to SOUND, and nothing else.
  #
  # Read through Familiar::Oracle::ContextTalent on purpose. It owns the briefing
  # filters - passed items, routine reminders, another day's reminders, a
  # partner's uninvolved items, the daily chore rotation - and rebuilding any of
  # them here would mean two answers to "what's on today" that could drift.
  module BriefingFacts
    module_function

    # Everything the companion used to fetch for itself is collected here
    # instead - reminders, lore, and anything else a turn would have gone
    # looking for. Collected, judged for whether it belongs, and
    # then providing it."
    #
    # A briefing turn can no longer look anything up, so an absence here is a
    # silent decision unless it's written down. Every section Familiar can reach
    # gets a line, and a spec fails if `ContextTalent::SECTIONS` ever grows one
    # that doesn't. `nil` means it is in the briefing; a string is why it isn't.
    SECTION_DECISIONS = {
      today_notable:          nil,
      upcoming_notable:       nil,
      upcoming_reminders:     nil,
      chores_due_today:       nil,
      stashed_ideas:          nil,
      pending_relays:         nil,
      # The ordinary week rather than this day - the roster, the habits, the
      # calendar's standing repeats. Taken away rather than sorted, because
      # every attempt to describe the difference in words lost while both were
      # in front of the model (ContextTalent::BRIEFING_WITHHELD).
      today_agenda:           "the standing repeats; today_notable is the exceptions",
      upcoming_agenda:        "the standing repeats; upcoming_notable is the exceptions",
      chores_pending_today:   "their daily rotation, which is the day they already know",
      chores_done_today:      "done is not the day ahead",
      chores_hot_picks:       "the multiplier rides on the due-today row instead",
      chores_scheduled_today: "folded into chores_due_today by cadence",
      chores_overdue_backlog: "a backlog is not a today; it would lead every briefing",
      chores_all:             "the roster, which is the thing a briefing must never read out",
      # Yesterday, or the app's own furniture. A briefing is the day ahead.
      recent_events:          "yesterday",
      recent_actions:         "yesterday",
      active_proposals:       "a tap waiting in the thread, not a thing happening at a time",
      pebble_balance:         "a number they can see, and not news",
      lists:                  "a place things live, not something that happens today",
      rituals:                "things they can run, not things that are running",
      app_pages:              "navigation",
      feature_requests:       "a wishlist",
      # Machinery. A briefing that narrates Familiar's own scheduling is the
      # "I'm going to check up on you today" failure - the thing being announced
      # is Familiar, not the day.
      active_lookouts:        "the familiar's own lookouts; announcing one is announcing the familiar",
      running_timers:         "a countdown they set minutes ago and are watching",
      attuned_spells:         "automation plumbing",
      sigils:                 "automation plumbing",
      device_states:          "the house, on demand",
      invocation_shapes:      "automation plumbing",
      record_links:           "automation plumbing",
      pending_summonses:      "a form waiting in the app, which the app already badges",
      # A board, not a day. The one part of it with a CLOCK on it - a follow-up
      # they owe somebody - is already an AgendaItem (JobNote#sync_follow_up),
      # so the briefing picks it up through the calendar like any other task.
      # Carrying the board as well would say it twice and spend the budget that
      # every other section is fighting over.
      job_search:             "a board; an owed follow-up is already on the agenda",
    }.freeze

    SECTIONS = SECTION_DECISIONS.select { |_key, why| why.nil? }.keys.freeze

    # Deliberately NOT collected, and it isn't a ContextTalent section at all:
    # a lore row carrying `check_in_at` is Familiar's own plan to ASK about
    # something later (Familiar::CheckIns), and a briefing must never announce
    # that a check-in is due. The check-in speaks for itself when it fires.
    #
    # Their durable lore is not collected here either, because it is
    # already in front of the model: Familiar::Personality#lore_block puts
    # everything they ever asked to be remembered into every prompt, briefing
    # turns included. Fetching it twice would only make it a list to recite.

    # Alpine is a canyon one member of the house drives to. For everyone else
    # it is a town half an hour away whose forecast they never need, and
    # their own weather is already in the block above it.
    def alpine?(user)
      user.present? && user.me?
    end

    def build(user, conversation, now: Time.current)
      served = context_for(user, conversation)
      plan   = Familiar::BriefingPrefs.plan(user, now: now)
      parts  = plan[:order].filter_map { |line| line[:part] }
      on     = ->(part) { parts.include?(part) }
      texts  = plan[:order].filter_map { |line| line[:text] }

      {
        name:     user&.first_name,
        today:    (on[:today] ? Array(served[:today_notable]).reject { |i| i[:passed] } : []),
        due:      (on[:today] ? Array(served[:upcoming_reminders]).select { |r| r[:status].blank? } : []),
        jobs:     (on[:jobs] ? Array(served[:chores_due_today]) : []),
        week:     (on[:week] ? coming_up(user, Array(served[:upcoming_notable]), now) : []),
        stash:    (on[:stash] ? stash_due(user, Array(served[:stashed_ideas]), now) : []),
        waiting:  (on[:waiting] ? still_asking(user, Array(served[:pending_relays]), now) : []),
        weather:  (on[:weather] ? weather(user, now) : {}),
        alpine:   (on[:weather] && alpine?(user) ? alpine_lines(user, now) : {}),
        forecast: (on[:weather] ? forecast(user, now) : []),
        # What they answered before this was allowed to go out. See
        # Familiar::BriefingHold, and the `:checked_in` rule that says what to do
        # with it.
        checked:  (user && on[:checked] ? Familiar::BriefingHold.answers(user) : []),
        # The order they wrote their briefing in, their own lines among the
        # parts, already decided for today (Familiar::BriefingPrefs.plan). `custom`
        # is their own lines together, and `show` what their spells asked to
        # have put under the message.
        order:    plan[:order],
        custom:   texts.join("\n"),
        show:     plan[:show],
      }
    end

    # How far ahead a briefing looks, counting from tomorrow, and how many
    # things it carries from there. A whole week of one-offs read out every
    # morning buries the two that matter today under five that will come round
    # again before they happen.
    COMING_UP_DAYS  = 2
    COMING_UP_LIMIT = 4

    # By the label Familiar::Context#day_label wrote, which is "tomorrow" and then
    # the weekday name - and those are exact for the days this keeps.
    def coming_up(user, items, now)
      return items if items.empty? || user.nil?

      today = Familiar::Day.today(user, now: now)
      near  = (1..COMING_UP_DAYS).map { |ahead| ahead == 1 ? "tomorrow" : (today + ahead).strftime("%A") }
      items.select { |item| near.include?(item[:day].to_s) }.first(COMING_UP_LIMIT)
    end

    # A question relayed to them is about the moment it was asked - the garage
    # left open, what's for dinner. Someone who rarely types never passes one
    # over, so without this it is read out every morning as if it were still
    # happening. The briefing repeats only what arrived since yesterday began.
    def still_asking(user, relays, now)
      return relays if relays.empty?

      since = Familiar::Day.range(user, date: Familiar::Day.today(user, now: now) - 1).first
      fresh = FamiliarRelay.where(id: relays.pluck(:id))
      fresh = fresh.where("COALESCE(delivered_at, created_at) >= ?", since).pluck(:id)
      relays.select { |relay| fresh.include?(relay[:id]) }
    end

    def context_for(user, conversation)
      return {} if user.nil? || conversation.nil?

      Familiar::Oracle::ContextTalent.new(user, conversation, briefing: true).filtered(SECTIONS)
    rescue StandardError => e
      Rails.logger.warn("[Familiar::BriefingFacts] context failed: #{e.class}: #{e.message}")
      {}
    end

    # Past mid-afternoon the day's high stops being something anyone can act on,
    # so it goes and the week's outlook stays - what's coming still matters.
    def weather(user, now)
      late = late_in_day?(user, now)
      out  = { week: WeatherService.week_outlook(user: user) }
      out.merge!(WeatherService.today_figures(user: user).to_h.slice(:high, :low, :notable)) unless late
      out.compact
    rescue StandardError => e
      Rails.logger.warn("[Familiar::BriefingFacts] weather failed: #{e.class}: #{e.message}")
      {}
    end

    # The rows of the table that goes under the briefing (Familiar::ForecastTable).
    # Today's row goes once the day's high stops mattering, for the reason
    # `weather` drops it.
    def forecast(user, now)
      return [] if user.nil?

      today  = Familiar::Day.today(user, now: now)
      alpine = alpine?(user) ? Familiar::PlungeAdvisor.forecast_cells(user, now: now) : {}
      days   = WeatherService.week_days(user: user).select { |day| day[:date] >= today }
      days   = days.reject { |day| day[:date] == today } if late_in_day?(user, now)
      days.map { |day| day.merge(alpine: alpine[day[:date]]).compact }
    rescue StandardError => e
      Rails.logger.warn("[Familiar::BriefingFacts] forecast failed: #{e.class}: #{e.message}")
      []
    end

    def late_in_day?(user, now)
      return false if user.nil?

      hour = Familiar::Day.now(user, at: now).hour
      hour >= 16 || hour < Familiar::Day::ROLLOVER_HOUR
    end

    # Only the days with precipitation during the hours that matter. Included
    # every day, the block gets ignored and dropped from the prompt entirely.
    #
    # Both halves already answer with nothing on a dry day (PlungeAdvisor is
    # only ever about whether the canyon is wet), so this collapses to an empty
    # hash rather than a hash of empty lists - the key is gone from the facts,
    # the heading is gone from the seed, and the writing rule with it.
    def alpine_lines(user, now)
      today = Familiar::PlungeAdvisor.briefing_lines(user, now: now)
      week  = Familiar::PlungeAdvisor.week_rain_lines(user, now: now)
      return {} if today.compact_blank.empty? && week.compact_blank.empty?

      { today: today, week: week }
    rescue StandardError => e
      Rails.logger.warn("[Familiar::BriefingFacts] alpine failed: #{e.class}: #{e.message}")
      {}
    end

    # ---- rendering ---------------------------------------------------------
    #
    # One line per thing, in the order of the day. A time leads because that's
    # the shape a day has, and the departure rides on the item it belongs to
    # rather than arriving as its own paragraph at the end - which is exactly
    # what the leave-time repair was doing when it fired.

    def block(facts)
      parts = {
        checked: [["HOW THEY ARE", Array(facts[:checked]).map { |c| "#{c[:title]}: #{Array(c[:lines]).join("; ")}" }]],
        today:   [
          ["ON TODAY", Array(facts[:today]).map { |i| agenda_line(i) }],
          ["ALSO DUE TODAY", Array(facts[:due]).map { |r| "#{due_time(r)} · #{r[:body]}" }],
        ],
        jobs:    [["JOBS TODAY", job_lines(facts[:jobs])]],
        weather: [
          ["WEATHER", tabled?(facts) ? sky_lines(facts) : weather_lines(facts[:weather])],
          ["ALPINE", tabled?(facts) ? plunge_lines(facts) : alpine_block(facts)],
        ],
        week:    [["COMING UP", Array(facts[:week]).map { |i| week_line(i) }]],
        waiting: [["WAITING ON THEM", Array(facts[:waiting]).map { |r| "#{r[:from]} asked: #{r[:question]}" }]],
        stash:   [["ON THEIR MIND", stash_lines(facts)]],
      }
      sections = ordered(facts).flat_map { |line|
        line[:text] ? [[Familiar::TodayBriefing::CUSTOM_HEADING, [line[:text]]]] : parts.fetch(line[:part], [])
      }
      sections = sections.reject { |_title, lines| lines.compact_blank.empty? }
      # Their own lines written one after another are one section, the way
      # they read in the prompt they wrote.
      sections = sections.chunk_while { |a, b| a.first == b.first && a.first == Familiar::TodayBriefing::CUSTOM_HEADING }
      sections = sections.map { |run| [run.first.first, run.flat_map(&:last)] }
      return "" if sections.empty?

      sections.map { |title, lines|
        bullets = lines.compact_blank.map { |line| title == Familiar::TodayBriefing::CUSTOM_HEADING ? line : "- #{line}" }
        "#{title}\n#{bullets.join("\n")}"
      }.join("\n\n")
    end

    # Whether anything about the day itself is in there, as opposed to only
    # their own lines. The sky isn't something on the day: given nothing but
    # "Today: snow", the model has no day to tell them about.
    def day?(facts)
      parts = ordered(facts).reject { |line| line[:text] || line[:part] == :weather }
      # An empty order reads as the default one, which has the sky back in it.
      parts.any? && block(facts.merge(order: parts)).present?
    end

    # Facts from before the order was written down read in the default order.
    def ordered(facts)
      order = Array(facts[:order]).map { |line| line.to_h.symbolize_keys }
      return order.map { |line| line[:part] ? line.merge(part: line[:part].to_sym) : line } if order.any?

      Familiar::BriefingPrefs::PARTS.keys.map { |part| { part: part } }
    end

    # The clock time with no weekday on it, because this section is TODAY.
    #
    # `fire_at` is `Clock.day_at` - "Sat 7pm" - and that is right where it comes
    # from: `Context#upcoming_reminders` runs a 48-hour window, so a row needs to
    # say which day it is on. By the time it reaches here `without_other_days`
    # has already dropped everything that isn't today, so the weekday is the one
    # thing in the line that cannot tell them anything - and prod 7410 read it
    # straight out, on a Saturday: "Sat 7pm, check the front flower bed."
    #
    # Seed shorthand published as prose, same family as "Rain Mon this week."
    # The facts keep the full string: `DayClaim.covered_days` reads `fire_at` for
    # its day words, and this is a rendering decision, not a change to what the
    # day was.
    def due_time(reminder)
      reminder[:fire_at].to_s.sub(/\A(?:#{Date::ABBR_DAYNAMES.join("|")})\s+/o, "")
    end

    # Whose it is leads the title, because that is the order somebody says it in
    # and it is the difference between "you have yoga at 4" and "she has yoga
    # at 4" - the first being plainly wrong about whose day it is. A possessive
    # rather than a label, so a title copied into the prose brings its owner
    # with it: "Chelsea: Yoga" loses her as soon as the colon is dropped.
    def agenda_line(item)
      title = item[:title]
      title = "#{item[:owner]}'s #{title}" if item[:mine] == false && item[:owner].present?

      bits = [item[:time], title]
      bits << "with #{item[:with]}" if item[:with].present?
      bits << item[:where] if item[:where].present?
      # NOT the calendar. It sits where a place sits and gets read as one:
      # "a hair trim at 10:00 AM at Alchemibluum" names the calendar the trim
      # is written on, and that is not where anybody is
      # going. Whose item it is already leads the title, which is the only
      # thing the calendar was ever standing in for.
      bits << "cancelled" if item[:cancelled]
      bits << "all day" if item[:all_day]
      line = bits.compact_blank.join(" · ")
      return line if item[:leave_by].blank?

      drive = item[:drive_min].to_i
      "#{line} · leave by #{item[:leave_by]}#{" (#{drive} min drive)" if drive.positive?}"
    end

    # Chores that came in under one name are one job. Five bin rows on a
    # Wednesday spelled out one by one is what buried the day they belong to;
    # `group` is worked out in Familiar::Context#tag_groups.
    def job_lines(rows)
      grouped, singles = Array(rows).partition { |row| row[:group].present? }
      lines = grouped.group_by { |row| row[:group] }.map { |group, members|
        "#{group}: #{members.map { |row| job_name(row) }.join(", ")}"
      }
      lines + singles.map { |row| job_name(row) }
    end

    # The multiplier rides on the job wherever the job is written, grouped or
    # not. Which rules reach the prompt is decided on the FACTS
    # (Familiar::TodayBriefing.applicable_rules), so a multiplier sitting inside a
    # group put "tack it onto the job" in front of the model with no multiplier
    # anywhere in the lines it reads: `members.pluck(:name)` had dropped it.
    # Both trash-day briefings on 30 Sep named the three trash chores and
    # neither could say that one of them paid double.
    def job_name(row)
      # `points`, because `2x` on its own was read as a count: three of four
      # briefings in one window turned a double-POINT mail run into a mail run
      # that happens twice, and a trash day into gathering the trash twice.
      [row[:name], row[:hot].presence && "#{row[:hot]} points"].compact_blank.join(" · ")
    end

    # Whether the forecast goes under the briefing as a table, in which case the
    # seed carries only what the table can't say.
    def tabled?(facts)
      Array(facts[:forecast]).any?
    end

    # Today's sky in a word, so the companion knows what kind of day it is
    # without being handed figures to read out.
    def sky_lines(facts)
      notable = facts.dig(:weather, :notable).presence
      notable ? ["Today: #{notable}"] : []
    end

    def alpine_block(facts)
      Array(facts.dig(:alpine, :today)) + Array(facts.dig(:alpine, :week))
    end

    # The plunge call is a judgement the table has no column for.
    def plunge_lines(facts)
      Array(facts.dig(:alpine, :today)).select { |line| line.to_s.start_with?(Familiar::PlungeAdvisor::PLUNGE_PREFIX) }
    end

    def weather_lines(weather)
      return [] if weather.blank?

      [
        ("High #{weather[:high]}°F, low #{weather[:low]}°F" if weather[:high].present?),
        weather[:notable].presence,
        ("This week: #{weather[:week]}" if weather[:week].present?),
      ]
    end

    def week_line(item)
      bits = [item[:day], item[:time], item[:title]]
      bits << "with #{item[:with]}" if item[:with].present?
      bits << item[:where] if item[:where].present?
      bits << "cancelled" if item[:cancelled]
      bits.compact_blank.join(" · ")
    end

    # ONE, because the rule that reads this section asks for one.
    #
    # `Familiar::Context#stashed_ideas` caps at 12 for the chat context, where a
    # list is a list and the model picks off it on demand. A briefing is not
    # that: the section arrives with "float one of the things on their mind,
    # light, one at a time" written under it, and three bullets above that the
    # same prompt says "All of it reaches them". Handed twelve lines, a
    # companion read out all twelve, in order, as one paragraph - and with no
    # agenda, no chores and no reminders that day, twelve idle thoughts WERE
    # the briefing, arriving as a list of assigned tasks.
    #
    # There is no wording that satisfies both readings, so the count is settled
    # here instead, the way `facts[:week]` is narrowed by `notable?` before the
    # model ever sees it. One line in the section and one line asked for.
    STASH_FLOAT = 1

    # The key is `idea` - Familiar::Context#stashed_ideas builds it, and neither
    # `summary` nor `body` is on those hashes. Shared with
    # Familiar::TodayBriefing#applicable_rules so the section and the rule asking
    # for it are decided by one expression: a rule that ships without its
    # section sends the model looking for a list it was never handed, and it
    # reaches into the lore instead.
    #
    # How long it has been sitting rides on the line for the same reason it
    # does in the always-loaded block - a stashed thought read out with no age
    # on it comes back as if it were said this morning.
    #
    # The oldest of them, because `stashed_ideas` hands them over oldest-first
    # and says why: this list is what keeps a loose end from going quietly
    # missing, so the one at most risk of that is the one worth floating.
    def stash_lines(facts)
      stash_floated(facts).map { |idea|
        [idea[:idea], ("(#{idea[:waiting]})" if idea[:waiting].present?)].compact_blank.join(" ")
      }
    end

    # How long a floated thought stays quiet afterwards.
    #
    # "Occasionally, and not most days" is what the rule asks for, and the rarity
    # was the one part of this section still left to the model. The COUNT moved
    # into Ruby as STASH_FLOAT on 21 Sep and the rarity did not - so from then on
    # the model was handed the same single line under the same heading every
    # morning, which reads as an instruction to say it. It said it on ten of the
    # next eleven mornings, eight of them unbroken, and always the SAME thought:
    # the pick is the oldest, and the oldest does not change until it is settled.
    #
    # The comment that used to stand here had already named this - "the same
    # thought is picked every morning until it is settled, so floating it daily
    # is nagging" - and then left it to a sentence in a prompt.
    #
    # Three days. Turn this one number to change how often he hears about them;
    # it is the whole control.
    STASH_SPACING = 3.days

    # The `max` on their `[stashed]` line sets it (Familiar::BriefingPrefs).
    def stash_spacing(user)
      Familiar::BriefingPrefs.stash_spacing(user) || STASH_SPACING
    end

    # The thought to float this morning, or nothing at all.
    #
    # Nothing is the ordinary answer, and it has to be NOTHING rather than a line
    # the model is told to use sparingly: `applicable_rules` adds the stash rule
    # off `stash_lines`, so the section and the instruction asking for it come off
    # together and there is nothing left to be tempted by.
    #
    # Ordered so a thought that has never been raised goes first - oldest of
    # those, the one most at risk of going quietly missing, which is the call
    # `stashed_ideas` already makes - and then the one raised longest ago. That
    # rotates through the pile instead of returning to the top of it, so the same
    # idea comes round every eight floats rather than every morning.
    #
    # Reads `surfaced_at`, which has been a column on this table since the
    # FamiliarIdea merge with nothing using it.
    def stash_due(user, ideas, now)
      return [] if user.nil? || ideas.empty?

      ids = ideas.filter_map { |idea| idea[:id] }
      return ideas.first(STASH_FLOAT) if ids.empty?

      rows = Lore.kind_stash.where(user: user, id: ids)
      # One raised inside the window is still warm, whichever one it was.
      return [] if rows.exists?(surfaced_at: (now - stash_spacing(user))..)

      pick = rows.order(Arel.sql("surfaced_at ASC NULLS FIRST, created_at ASC")).first
      return [] if pick.nil?

      ideas.select { |idea| idea[:id] == pick.id }
    end

    # Written when the briefing actually SAID it - see
    # Familiar::Oracle::Turn#stamp_floated_stash for why that and not the seed.
    #
    # `surfaced_at` alone. `updated_at` is what the daily audit reads to tell an
    # edit from an untouched row, so stamping it every time a briefing mentioned
    # something would put a false edit on the record every few days.
    def mark_floated!(user, idea, now: Time.current)
      id = idea.is_a?(::Hash) ? idea[:id] : nil
      return if user.nil? || id.blank?

      Lore.where(user: user, id: id)
        .update_all(surfaced_at: now) # rubocop:disable Rails/SkipsModelValidations
    end

    # WHICH of them the briefing was handed, as the rows themselves.
    #
    # Familiar::StashClaim needs the thought without its age on it: the bracket
    # renders as "(11 days)", which puts `day` into the line's vocabulary, and
    # `day` is a word every briefing ever written contains.
    def stash_floated(facts)
      Array(facts[:stash]).select { |idea| idea[:idea].to_s.present? }.first(STASH_FLOAT)
    end
  end
end

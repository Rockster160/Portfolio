module Familiar
  # Snapshot injected into the system prompt each turn so Familiar can reference
  # today's agenda, recent events, chore state, etc. Kept intentionally small
  # (target < 1.5 KB) — this ships with every turn.
  module Context
    module_function

    RECENT_EVENT_WINDOW = 24.hours
    # A whole day's log, not a sample: a day's total is summed from it, and a
    # cap that drops the morning still reads as the whole day.
    RECENT_EVENTS_LIMIT = 60
    # Rest-of-week lookahead (past today). 8 days so "exactly a week from now"
    # still lands in the window.
    UPCOMING_WEEK_WINDOW = 8.days

    # Cadences frequent enough that the person knows them cold. An agenda item
    # repeating on one of these is the shape of an ordinary week, not news about
    # this particular day — see notable?.
    ROUTINE_CADENCES = ["daily", "every weekday"].freeze

    # What a chore's name has to share with another before the two count as one
    # job — see `tag_groups`. VERBS are not jobs: "take out the trash" and "take
    # the dog out" share nothing but the taking, and grouping on that puts the
    # bins and the dog in one sentence.
    GROUP_STOPWORDS = <<~WORDS.split.to_set.freeze
      and are back down for from get into off out over the this with your
      bring brush check clean empty gather make put read refill replace
      spray take trim wash
    WORDS
    GROUP_MIN = 2

    # One link for the whole `lists` section, filled in per row from `id`. See
    # `lists` below for why it is one template rather than a url on every row,
    # and why it carries the host.
    LIST_URL_TEMPLATE = "%<host>s/lists/{id}".freeze

    # Sections belonging to a feature this person doesn't have are dropped
    # rather than returned empty — an empty `chores_pending_today` reads as "you
    # have nothing due today", which is a different (and wrong) statement from
    # "chores aren't part of your setup".
    def build(user, conversation)
      full(user, conversation).except(*Familiar::Features.hidden_sections(user))
    end

    def full(user, conversation)
      tz = user.timezone
      now = Time.current.in_time_zone(tz)

      # The CHORE day, not the perceived day. They disagree for an hour every
      # morning: User#perceived_today rolls at 3am and ChoreDay at 4am, and
      # everything the chore buckets touch - completion `day_key`, hot pick
      # `day_key`, the marked-due window - is keyed the ChoreDay way. Handed the
      # perceived date between 3 and 4am, the lookups all missed by a day: a
      # chore finished in that hour read as still pending, that morning's hot
      # picks vanished, and anything stamped due read as overdue backlog.
      chore_buckets = build_chore_buckets(user, ChoreDay.current(user))
      today         = today_agenda(user, now)
      upcoming      = upcoming_agenda(user, now)

      {
        now_local:              "#{now.strftime("%a %Y-%m-%d")} #{Familiar::Clock.at(now)} #{now.strftime("%Z")}",
        timezone:               tz,
        user_first_name:        user.first_name,
        emotional_state:        emotional_state(conversation, now),  # current mood + pet expression
        today_agenda:           today,
        upcoming_agenda:        upcoming,                            # rest-of-week, unusual-first
        # The same items with the ordinary week taken out - see notable?. A
        # briefing gets these INSTEAD of the two above, because what it's for is
        # the part of the day that isn't like every other day.
        today_notable:          today.select { |i| notable?(i) },
        upcoming_notable:       upcoming.select { |i| notable?(i) },
        # Two explicit lists per bucket - PENDING and DONE_TODAY - so
        # Familiar can never confuse "what's left" with "what's finished".
        # The previous mixed-list-with-done_today-flag was getting
        # glossed over (LLM reads the list, ignores the flag).
        chores_due_today:       chore_buckets[:due_today],        # due TODAY and not a daily - the short list a briefing names from
        chores_pending_today:   chore_buckets[:pending_today],
        chores_done_today:      chore_buckets[:done_today],
        chores_hot_picks:       chore_buckets[:hot_picks],       # attention items
        chores_scheduled_today: chore_buckets[:scheduled_today], # recurring chores landing today but NOT in the user's intentional list
        chores_overdue_backlog: chore_buckets[:overdue_backlog], # long-term todo, NOT all-must-do-today
        chores_all:             chore_buckets[:all_names],       # EVERY active chore name - the match roster for complete_chore
        pebble_balance:         user.chore_balance,              # spendable pebbles, for "how many do I have" and withdraw_pebbles
        recent_events:          recent_events(user, now),
        lists:                  lists(user),                    # the person's lists + each one's sections, and their Stock and Meals pages by name
        active_proposals:       active_proposals(conversation),
        recent_actions:         recent_actions(conversation, now),    # what actually RAN, for "did you do that?"
        upcoming_reminders:     upcoming_reminders(conversation, now),
        running_timers:         running_timers(user),                # countdowns on the clock right now, for "how long left" and cancel_timer
        active_lookouts:        active_lookouts(conversation, now),
        conversation_notes:     conversation.lore,         # this thread's own notes ("keep this strictly work")
        pending_relays:         pending_relays(user, conversation),                # open questions from a partner, awaiting THIS user's answer
        pending_summonses:      pending_summonses(user),               # app surveys/questions Familiar can answer or skip on demand
        stashed_ideas:          stashed_ideas(user),                 # brain-dump ideas to occasionally resurface
        feature_requests:       Familiar::FeatureRequests.context_for(user), # things a companion couldn't do, written down
        attuned_spells:         attuned_spells(user),
        sigils:                 sigils(user),
        device_states:          device_states(user),          # last known state of every sensor in the house
        invocation_shapes:      invocation_shapes(user),         # what a payload actually looks like when it fires
        record_links:           record_links(user),           # chore <-> event / list item / agenda pairings
        app_pages:              Familiar::AppPages.for_user(user), # real URLs, for when they ask where something is managed
        rituals:                rituals(user),                      # saved sequences one phrase runs end to end
        job_search:             Familiar::JobHunt.context_for(user),    # live applications + the mail about them, for add_job_note
      }
    end

    # Publicly-callable helper. Both this module (for emotional_state)
    # and Familiar::QuickActionsController (for the check-in prompt) call
    # it - keep them in sync by owning the map in one place.
    def mood_vibe_for(mood)
      case mood.to_s
      when "great" then "energized, in a solid headspace, up-and-forward."
      when "good"  then "steady, no complaints and no big highs."
      when "okay"  then "middling, neither up nor down."
      when "low"   then "worn down, tired in a way sleep may not fix."
      when "rough" then "genuinely having a hard time. Heavy."
      else              "somewhere in the middle."
      end
    end

    # Agendas the person can see, mapped to whether they're the person's OWN
    # (their events + agendas they own, like a jointly-run "Ours" calendar) vs
    # merely SHARED to them by someone else (a partner's PERSONAL calendar).
    # Both are worth being aware of, but a partner's personal items are NOT
    # the person's own tasks — they get tagged so Familiar treats them as
    # awareness-only, not "your agenda".
    #
    # Public for the same reason as mood_vibe_for: Familiar::AgendaSearch looks at
    # exactly the same set of calendars, and two answers to "which calendars
    # count" is how a search starts reaching somewhere the briefing doesn't.
    # What the person has already switched OFF in the agenda's own filters.
    #
    # Familiar has never looked at this. `AgendaPreference` holds four hide lists -
    # whole calendars, recurring series, single items, and name patterns - and
    # every screen in the app honours them; the briefing did not, so a series
    # deliberately hidden months ago still went out loud every morning.
    #
    # The case: "Tomorrow's got a couple birthday all-days" is two rows for the
    # same person on two calendars, one of them coming off a schedule that IS in
    # `hidden_schedule_ids` - put there by
    # `BirthdaySync` itself, precisely so the gmail copy wouldn't double the
    # Birthdays calendar. The app had already solved it. Twenty-four series and
    # one item are hidden on that account and every one of them was reaching the
    # model.
    #
    # Only what Familiar VOLUNTEERS. Asking for a hidden thing by name still finds
    # it (`TalentContext#agenda_item_named`, `AgendaSearch`) - hiding it from the
    # calendar view is not the same as saying it doesn't exist.
    def visible_only(scope, user)
      ::AgendaPreference.for(user).apply_visible_scope(scope)
    rescue StandardError => e
      Familiar::Errors.report(section: "context.visible_only", exception: e, user: user)
      scope
    end

    def agenda_source_map(user)
      map = {}
      Agenda.where(user_id: user.id).pluck(:id).each { |id| map[id] = { mine: true } }
      # A share at :owner IS ownership — the same rule Agenda#owned_by? and
      # #subject_users already apply, and the reason the comment above says
      # "agendas they own, like a jointly-run 'Ours' calendar". Without this,
      # every co-owned calendar reached the non-primary owner's briefing tagged
      # as the OTHER person's, which the seed reads as "leave it out entirely" -
      # so a joint dinner gets announced to one owner as the other owner's.
      # Their own joint calendar is not somebody else's news.
      AgendaShare.where(user_id: user.id, permission: :owner).pluck(:agenda_id).each { |id|
        map[id] ||= { mine: true }
      }
      user.shared_agendas.includes(:user).find_each { |ag|
        next if map.key?(ag.id)  # if they own it too, owned wins

        map[ag.id] = { mine: false, owner: ag.user&.first_name.presence || "someone" }
      }
      map
    rescue StandardError => e
      Familiar::Errors.report(section: "context.agenda_source_map", exception: e, user: user)
      Agenda.where(user_id: user.id).pluck(:id).index_with { { mine: true } }
    end

    # Is this reminder one of the everyday rhythms a briefing leaves out?
    #
    # Takes the RECORD, because the two places that need the answer reach it
    # from opposite ends: Familiar::Oracle::ContextTalent already holds the payload row
    # and its `cadence` label, while Familiar::Oracle::History has nothing but a
    # `reminder_id` off a fired bubble. `cadence_label` is the one mapping
    # either way.
    def routine_reminder?(reminder)
      ROUTINE_CADENCES.include?(cadence_label(reminder.normalized_recurrence))
    end

    class << self
      private

      # Tag an item hash with ownership. Owned items carry no marker (the
      # default is "mine"); a shared-in item is stamped mine:false + owner so
      # the briefing can hold it at arm's length.
      #
      # And a shared-in item loses its DEPARTURE TIME here, which is the half
      # that has never held. `leave_by` is an instruction to walk out of the
      # door, and on somebody else's calendar it is an instruction to go to
      # their appointment — the clearest possible sign the item was read as
      # theirs. Three rules have been written into the briefing prompt against
      # exactly this, and the morning after the last of them it went out again:
      # "<partner>'s board meeting at 4:00 PM. It's a drive one too, so you'd
      # want to leave around 3:28 PM".
      #
      # A fourth rule was not going to be the one that worked. A number the
      # model is never shown is a number it cannot hand over.
      #
      # Only viewer shares. A JOINT calendar comes back mine: true from
      # agenda_source_map's co-owner pass and keeps its leave_by, because a
      # dinner they are both going to is one they both leave for.
      #
      # `home_by` and `drive_home_min` deliberately SURVIVE. They are the exact
      # opposite case: her drive home is a fact about when she is back, which is
      # a fact about HIS day, and it is the thing people plan around out loud.
      # Without them, "I want to leave only once she gets back from yoga that
      # day" is unanswerable and Familiar asks for a time the app already has.
      # Stripping a partner's `leave_by` stops Familiar sending someone to their
      # partner's appointment; stripping the arrival home would only stop it
      # answering the question he actually asked.
      def tag_ownership(hash, source)
        return hash if source.nil? || source[:mine] != false

        hash.except(:leave_by, :drive_min).merge(mine: false, owner: source[:owner])
      end

      # Which shared-in items actually touch the person's own day.
      #
      # `tag_ownership` already takes the departure time off a partner's item,
      # because a number the model is never shown is a number it cannot hand
      # over. This is the same lever one level up: the briefing prompt spends
      # three paragraphs saying a partner's calendar is NEVER the briefing and
      # to default to leaving it out, and briefings still open "the calendar's
      # busy around you" and then name five of the partner's items and none of
      # the reader's own.
      #
      # So the ones with no effect on his day stop being shown at all (see
      # ContextTalent#without_uninvolved_partner_items), and a collision is what
      # "an effect" means in data. A hand-off isn't computable and the prompt's
      # own default for those is to leave them out.
      #
      # Timed items only. An all-day thing on either side would otherwise
      # collide with the whole day, which would keep everything and mean
      # nothing.
      # Answers with the NAME of the thing it runs into, not a bare yes. The
      # overlap is worked out here either way, and throwing it away costs: a
      # partner's item arrives tagged `collides` and leads the briefing as the
      # reader's own, because the one sentence the prompt asks for - whose it is
      # and what it clashes with - has to be reassembled from two other entries
      # in the same list. What it clashes with is knowable right here and
      # nowhere cheaper.
      def collisions(items, sources)
        mine, theirs = items.partition { |i| sources[i.agenda_id]&.dig(:mine) != false }
        spans = mine.filter_map { |i| ([i, span_for(i)] if span_for(i)) }
        return {} if spans.empty?

        theirs.each_with_object({}) { |i, found|
          span = span_for(i)
          next if span.nil?

          hit = spans.find { |_item, m| m.first < span.last && span.first < m.last }
          found[i.id] = hit.first.name if hit
        }
      end

      # One thing on two calendars is still one thing.
      #
      # "Tomorrow's got a couple birthday all-days" when there is ONE birthday:
      # `Marcos' Birthday` on one calendar and `Marcos Jones's Birthday` on
      # another are the same person twice. The count is then a count of ROWS,
      # and the name - the one thing a birthday mention exists to carry - is
      # gone, because
      # "a couple birthday all-days" is a fair reading of what it was handed.
      # Every birthday that sits on both the Birthdays calendar and the gmail
      # one has this shape.
      #
      # Deliberately narrow, because folding two real things into one loses
      # more than a clumsy sentence does. All-day only, one date only, one
      # ownership only - a partner's copy is a fact about a different person's
      # day - and one title's words have to sit INSIDE the other's. Two
      # all-days that merely fall on the same date stay two.
      #
      # The first one wins, which is the earlier id: both titles carry the
      # name, and the shorter is the one a person would say out loud. The
      # queries feeding this tie-break on `:id` for that reason — two all-days
      # share a `start_at` exactly, so ordering on the timestamp alone leaves
      # Postgres to pick, and which name survived changed between runs.
      def fold_duplicate_all_days(items, sources)
        items.each_with_object([]) { |item, kept|
          kept << item unless kept.any? { |k| same_occasion?(k, item, sources) }
        }
      end

      # One interview is two rows, on purpose: the job note writes its own, and
      # the company's invite syncs in beside it (see JobNote#follow_up_item).
      # The day view keeps both; what gets SAID keeps one, or a briefing reads
      # "Onsite Interview with Neighbor at 10am, Interview: Neighbor at 10am"
      # as two interviews.
      #
      # The note's row is the one kept - it carries the application link and
      # the real address, where the invite's location is often a meeting link.
      # The invite goes only when it starts the same minute, has the same
      # ownership, and names the note's company in its title.
      def fold_interview_twins(items, sources)
        job_notes = JobNote.where(agenda_item_id: items.map(&:id)).includes(:job_application)
        companies = job_notes.to_h { |n| [n.agenda_item_id, title_words(n.job_application&.company)] }
        companies = companies.reject { |_id, words| words.empty? }
        return items if companies.empty?

        notes = items.select { |i| companies.key?(i.id) }
        items.reject { |item|
          item.external_uid.present? && notes.any? { |n| interview_twin?(n, item, companies[n.id], sources) }
        }
      end

      def interview_twin?(note_item, item, company_words, sources)
        return false unless note_item.start_at == item.start_at
        return false unless sources[note_item.agenda_id]&.dig(:mine) == sources[item.agenda_id]&.dig(:mine)

        company_words.subset?(title_words(item.name))
      end

      def same_occasion?(a, b, sources)
        return false unless a.all_day && b.all_day
        return false if a.start_at.blank? || b.start_at.blank?
        return false unless a.start_at.to_date == b.start_at.to_date
        return false unless sources[a.agenda_id]&.dig(:mine) == sources[b.agenda_id]&.dig(:mine)

        x = title_words(a.name)
        y = title_words(b.name)
        return false if x.empty? || y.empty?

        x.subset?(y) || y.subset?(x)
      end

      # Short tokens dropped so the "s" left behind by "Jones's" doesn't count
      # as a word one title has and the other doesn't.
      def title_words(name)
        name.to_s.downcase.scan(/[a-z0-9]+/).select { |w| w.length >= 3 }.to_set
      end

      def span_for(item)
        return nil if item.all_day || item.start_at.blank?

        [item.start_at, item.end_at.presence || (item.start_at + 1.minute)]
      end

      def today_agenda(user, now)
        sources = agenda_source_map(user)
        return [] if sources.empty?

        # Bounded on the PERCEIVED day: the 3am rollover picks WHICH date is
        # "today" (so it matches the Dailies overnight), and the window is that
        # date's midnight→midnight. Midnight bounds keep timed + all-day events
        # consistent and keep a tomorrow all-day event (a birthday, stored at
        # local midnight) out of today. See Familiar::Day.
        day_start = Familiar::Day.at(user, hour: 0, now: now)
        day_end   = day_start + 1.day
        # A cancelled RECURRING instance is kept, the same way the week view
        # keeps one: a standing thing not happening today is a real heads-up,
        # and usually a more useful one than anything that is. A cancelled
        # one-off is just gone and stays out.
        # A chore's calendar entry is left to the chores, which the briefing
        # reads by their own rules.
        scope = Familiar::AgendaSearch.on_theirs(user, sources).where(chore_id: nil)
          .where("status != ? OR agenda_schedule_id IS NOT NULL", AgendaItem.statuses[:cancelled])
          .where(start_at: day_start.utc...day_end.utc)
          .includes(:agenda, :agenda_schedule, guests: :contact)
          .order(:start_at, :id)
        items = visible_only(scope, user).limit(20).to_a
        items    = fold_duplicate_all_days(items, sources)
        items    = fold_interview_twins(items, sources)
        collides = collisions(items, sources)

        items.map { |i|
          tag_ownership(
            {
              id:             i.id,
              # "all day" was the value here, and a briefing reads it straight
              # back as a predicate: "Marcos Jones's birthday is all day". It
              # is a duration where the sentence wanted a day. Everything in
              # this list IS today, so that's what the field says, and the flag
              # below is where "no clock time" lives now.
              time:           (i.all_day ? "today" : Familiar::Clock.at(i.start_at, zone: user.timezone)),
              all_day:        (true if i.all_day),
              title:          i.name,
              with:           invite_with(i),
              guests:         guest_line(i),
              # The BASIC form, which is what gets said: "Horsetail Falls",
              # not "Horsetail Falls, Alpine, UT". The full address is a
              # deliberate question and goes through `search_agenda`.
              where:          Familiar::Place.short(i.location),
              # Only a choice somebody made: by bike, walking, no travel, or a call.
              travel_by:      (Familiar::AgendaTravelBy.phrase(i.travel_mode) if i.location.present? || i.by_call?),
              cancelled:      (true if i.cancelled?),
              cal:            i.agenda&.name,
              kind:           i.kind,
              cadence:        schedule_cadence(i),  # nil = one-off; "every weekday" / "monthly" / ...
              drive_min:      drive_minutes(i),     # known travel time, for a soon "leave by" nudge
              leave_by:       leave_by(i, user, now: now), # the clock time to walk out, already worked out
              # The way back. Kept on a PARTNER's item where leave_by is not —
              # see tag_ownership.
              home_by:        home_by(i, user),
              drive_home_min: drive_home_minutes(i),
              # Already happened — a forward-looking briefing skips these
              # instead of recapping a day that's mostly over. `past?` is
              # kind-aware: an event with hours left on it is NOT news that
              # already broke just because it started.
              passed:         (!i.all_day && i.past?(now: now) ? true : nil),
              # Only ever set on a partner's item, and only when it runs into
              # something of theirs. It is both the reason to raise one and
              # the thing a briefing filters on, and it carries the name of
              # what it runs into so that can be said without looking it up.
              collides_with:  collides[i.id],
            }.compact, sources[i.agenda_id]
          )
        }
      rescue StandardError => e
        Familiar::Errors.report(section: "context.today_agenda", exception: e, user: user)
        []
      end

      # The rest of the week (tomorrow through ~a week out). Skews to what's
      # UNUSUAL: each item is tagged `recurring` (routine repeat) vs one-off,
      # and `status` so a cancelled routine ("your standup is off Thursday")
      # can be called out. Day labels are relative so proximity is obvious.
      # Cancelled ONE-OFFs are dropped (noise); cancelled RECURRING are kept
      # (a normally-happening thing not happening is worth a mention).
      def upcoming_agenda(user, now)
        sources = agenda_source_map(user)
        return [] if sources.empty?

        # Rest of the week starts at the end of the perceived today (its
        # midnight), so tomorrow's items don't leak into "today" overnight.
        day_start = Familiar::Day.at(user, hour: 0, now: now)
        cancelled = AgendaItem.statuses[:cancelled]

        scope = Familiar::AgendaSearch.on_theirs(user, sources).where(chore_id: nil)
          .where(start_at: (day_start + 1.day).utc...(day_start + UPCOMING_WEEK_WINDOW).utc)
          .where("status != ? OR agenda_schedule_id IS NOT NULL", cancelled)
          .includes(:agenda, :agenda_schedule, guests: :contact)
          .order(:start_at, :id)
        items = visible_only(scope, user).limit(25).to_a
        items             = fold_duplicate_all_days(items, sources)
        items             = fold_interview_twins(items, sources)
        upcoming_collides = collisions(items, sources)

        items.map { |i|
          local = i.start_at.in_time_zone(user.timezone)
          tag_ownership(
            {
              day:           day_label(local, user, now),
              time:          (i.all_day ? "all day" : Familiar::Clock.at(local)),
              title:         i.name,
              with:          invite_with(i),
              guests:        guest_line(i),
              # Often the difference between a mention that means something
              # and one that doesn't: "a pickup Saturday" was `Pickup B and
              # Saya`, 4pm, at the airport.
              where:         Familiar::Place.short(i.location),
              travel_by:     (Familiar::AgendaTravelBy.phrase(i.travel_mode) if i.location.present? || i.by_call?),
              cadence:       schedule_cadence(i),  # nil = one-off
              cancelled:     i.cancelled?,
              cal:           i.agenda&.name,
              # No `leave_by` out here — a departure time five days out is noise
              # in a week list. `home_by` earns its place because it is what
              # somebody schedules AROUND: "leave once she's back from yoga
              # Tuesday" is a question about a day this list covers and nothing
              # else in the context can answer it. Dropped by `.compact` on
              # everything without a drive, which is most of it.
              home_by:       home_by(i, user),
              collides_with: upcoming_collides[i.id],
            }.compact, sources[i.agenda_id]
          )
        }
      rescue StandardError => e
        Familiar::Errors.report(section: "context.upcoming_agenda", exception: e, user: user)
        []
      end

      # Relative day label so proximity is obvious at a glance. "today" is the
      # perceived date (3am rollover) so labels line up with the Dailies and the
      # midnight-bounded agenda windows above.
      def day_label(local, user, now)
        days = (local.to_date - Familiar::Day.today(user, now: now)).to_i
        case days
        when 0    then "today"
        when 1    then "tomorrow"
        when 2..6 then local.strftime("%A")           # Mon, Tue, ...
        when 7    then "next #{local.strftime("%A")}"  # a week out
        else           local.strftime("%a %-m/%-d")
        end
      end

      # Human cadence label for a recurring item, nil for a one-off. Lets the
      # briefing tell the "every weekday" stuff it knows cold (gloss it) from
      # a monthly/yearly/every-few-days repeat it may NOT have top of mind
      # (worth a light touch).
      # Is this item something about TODAY, rather than something about every
      # week? A one-off is. So is a rarely-recurring thing, and so is a routine
      # that ISN'T happening - a normal thing missing is a real heads-up. A
      # weekday standup is not, however early it sits in the day.
      #
      # This is the agenda half of the same problem the chore buckets have: the
      # routine items outnumber the notable ones, so whatever holds both gets
      # read out as a schedule, and the one thing that made the day different
      # ends up last or dropped.
      def notable?(item)
        return true if item[:cancelled]

        cadence = item[:cadence]
        cadence.blank? || ROUTINE_CADENCES.exclude?(cadence)
      end

      # Who else is on an invite, by name. An invite's title is often written
      # for the person invited ("Rocco Nicholls - Clio Screening Interview"),
      # and read without this it names them as the one they're meeting. A
      # name that is only an email address says nothing worth saying.
      def invite_with(item)
        people = [item.organizer, *item.attendees].compact.reject { |person| person["self"] }
        names = people.filter_map { |person| person["display_name"].to_s.strip.presence }
        names.reject { |name| name.include?("@") }.uniq.first(3).to_sentence.presence
      end

      # Their own guest list on it, each person with where they stand.
      def guest_line(item)
        guests = item.guest_list
        guests.map { |guest| "#{guest[:name]} (#{guest[:status]})" }.join(", ") if guests.any?
      end

      def schedule_cadence(item)
        sched = item.agenda_schedule
        return nil unless sched

        # An empty recurrence on a row that HAS a schedule still repeats; daily
        # is the reading that keeps it out of `notable?`, and it predates this
        # being shared.
        cadence_label(sched.recurrence, default: "daily")
      end

      # A recurrence hash as the label `notable?` reads, or `default` when the
      # hash names no frequency at all.
      #
      # Split out of `schedule_cadence` because a REMINDER needs the same
      # answer and had no way to give one. The two vocabularies are already the
      # same — FamiliarReminder#rule and AgendaSchedule both speak Recurrence — so
      # the only thing keeping "daily" from meaning daily on both was which
      # file the case statement lived in.
      def cadence_label(recurrence, default: nil)
        data = (recurrence || {}).with_indifferent_access
        return default if data[:freq].blank?

        case data[:freq].to_s
        when "daily"    then "daily"
        when "weekdays" then "every weekday"
        when "weekly"
          days = Array(data[:by_day]).map { |d| d.to_s[0, 3].capitalize }
          days.any? ? "weekly (#{days.join(", ")})" : "weekly"
        when "monthly"  then "monthly"
        when "yearly"   then "yearly"
        when "custom"
          iv   = data[:interval].to_i
          unit = data[:unit].to_s.presence || "day"
          iv > 1 ? "every #{iv} #{unit}s" : "#{unit}ly"
        else "recurring"
        end
      rescue StandardError
        "recurring"
      end

      # Known drive time (minutes) from the travel-chain sync, for a soon
      # "leave by" nudge. nil when there's no computed travel.
      def drive_minutes(item)
        travel = item.metadata.is_a?(Hash) ? item.metadata["travel"] : nil
        mins   = travel.is_a?(Hash) ? travel["travel_minutes"].to_i : 0
        mins.positive? ? mins : nil
      end

      # The clock time to actually walk out the door.
      #
      # The travel chain has already subtracted the drive AND the arrive-early
      # buffer from the start and stored the result, so this is a ready-made
      # wall clock rather than arithmetic anyone has to do downstream. (Item
      # 858: 10:00 AM start, 32-minute drive, 5 minutes early, `leave_at` 9:22.)
      #
      # It exists because `drive_min` on its own was not enough to get the
      # number said: a briefing will raise the travel on two items and give a
      # figure for neither - "it's a longer drive", "much closer" - which is worse than
      # silence, since it names a cost and withholds the one part that could be
      # acted on. A minute count still asks the reader to do the subtraction;
      # this is the answer to the question they'd be doing it for.
      # Through `AgendaItem#leave_at` rather than off the metadata directly: a
      # stamped epoch that cannot belong to the event reads as absent there, and
      # a blank one here falls through to the bare "(46 min drive)" that
      # briefing_facts already renders. See AgendaItem::MAX_TRAVEL_LEAD for the
      # morning this cost.
      # Only while it is still a time to WALK OUT. An event that is underway is
      # correctly not `passed` - `past?` is kind-aware, and a run with hours
      # left on it is not news that already broke - but its departure time is
      # gone, and the two were decided independently.
      #
      # Prod 7402 and 7411, 3 Oct: Fun Run ran 7:00am-2:30pm, and both
      # briefings carried "leave by 6:22am" - Rocco's at 6:57am, Chelsea's at
      # 8:30am, two hours after the fact. Dropping it takes the drive minutes
      # with it (`agenda_line` and `travel_line` both gate on `leave_by`) and
      # stands the `:travel` writing rule down, so the item goes out as what it
      # is: a thing on today, at its time, in its place.
      #
      # Strictly `>`, no margin. 6579's IT leave-by was 8:38am on a seed built
      # at 8:18 - twenty minutes is the case this is FOR, not a rounding error.
      #
      # And only where there is a DRIVE. A zero-minute trip has no departure:
      # its stamped `leave_at` is the start time, so a breakfast at their own
      # house came through as "is at home at 10am, so leave by 10am", which
      # `unsaid_departures` then required the briefing to say. Dropping it takes
      # the drive minutes with it and stands the `:travel` rule down for that
      # item, same as the passed case above - which is right, because what that
      # rule exists to get said is a cost that isn't there.
      def leave_by(item, user, now: Time.current)
        at = item.leave_at
        return nil if at.blank? || at <= now
        return nil if item.travel_seconds.nil?

        zone = user.timezone
        # A long drive leaves the day before — name the day so "leave by 11:40pm"
        # for tomorrow's event doesn't read as tonight.
        if item.start_at && at.in_time_zone(zone).to_date != item.start_at.in_time_zone(zone).to_date
          Familiar::Clock.day_at(at, zone: zone)
        else
          Familiar::Clock.at(at, zone: zone)
        end
      end

      # The other end of the same drive: what time they are back through the
      # door. `leave_by` answers "when do I go", this answers "when am I free
      # again", and lining one thing up behind another needs the second one.
      def home_by(item, user)
        Familiar::Clock.at(item.home_at, zone: user.timezone)
      end

      def drive_home_minutes(item)
        mins = item.travel_home_minutes.to_i
        mins.positive? ? mins : nil
      end

      # Five buckets with sharply distinct meanings. The primary "what's
      # on today" list is INTENTIONAL only - the user's personal daily
      # rotation + hot picks explicitly pinned for today. Broader
      # matches-today recurring chores go into their own bucket so
      # Familiar doesn't announce "20 pending" when only 7 are actually
      # top-priority. Overdue backlog is separate long-term todo.
      #
      #   pending_today       — dailies + hot_picks (not done). Primary count.
      #   scheduled_today     — matches_day? recurring chores NOT already in
      #                          pending_today (secondary; available if asked).
      #   done_today          — anything from pending_today already done.
      #   hot_picks           — flagged for attention today (subset lens).
      #   overdue_backlog     — marked_due, NOT in any of the above.
      # `today` here is a CHORE day (ChoreDay.current), which is not the same
      # date as User#perceived_today for an hour every morning. Every lookup
      # below is keyed that way; see the caller.
      def build_chore_buckets(user, today)
        return default_buckets unless user.respond_to?(:accessible_chores) && user.chore_household_id

        chores = user.accessible_chores.to_a
        by_id  = chores.each_with_object({}) { |c, h| h[c.id] = c }

        # Completion status per chore for today - critical signal so Familiar
        # can say "you've done Water, still pending: Wordle, Teeth" instead
        # of vaguely gesturing at "your dailies". Without this every bucket
        # item looks identical and Familiar can't recommend specifics.
        #
        # Attribution respects `sharing_mode`: a HOUSEHOLD chore (feed the
        # animals, dishes) is "done" for THIS user if ANYONE in the household
        # did it; a PERSONAL chore (brush teeth) is "done" only if THIS user
        # did it. Without the split, one person brushing their teeth shows as
        # everybody's teeth already done.
        household_user_ids = user.chore_household&.member_user_ids || [user.id]
        completions = ChoreCompletion
          .where(user_id: household_user_ids, day_key: today)
          .pluck(:chore_id, :user_id)
        done_by_anyone = completions.to_set { |cid, _uid| cid }
        done_by_me     = completions.filter_map { |cid, uid| cid if uid == user.id }.to_set
        done_today_ids = chores.each_with_object(Set.new) { |c, set|
          shared = c.respond_to?(:share_household?) && c.share_household?
          set << c.id if (shared ? done_by_anyone : done_by_me).include?(c.id)
        }

        # WHO did it, when it wasn't this person. A shared chore counts as done
        # the moment anyone in the house does it, and with no actor on the row
        # the whole bucket reads as a list of THEIR wins, crediting them with a
        # chore that was recorded for somebody else. Only
        # filled in where this person has no completion of their own, which is
        # the only case where taking the credit is wrong.
        credited_to = completions.each_with_object({}) { |(cid, uid), map|
          next if done_by_me.include?(cid) || map.key?(cid)

          map[cid] = uid
        }
        actor_names = household_names(credited_to.values.uniq)

        daily_ids = ChoreDaily.for_user(user).limit(20).pluck(:chore_id)
        # The multiplier rides along, not just the fact of being picked. A 2x is
        # ordinary and a 5x is the one thing on the day worth actually calling
        # out, and with only the ids there was no way to tell them apart.
        hot_mults = ChoreHotPick.for_day(today).where(chore_id: chores.map(&:id))
          .pluck(:chore_id, :multiplier).to_h
        hot_ids   = hot_mults.keys
        matches_today_ids = chores.select { |c|
          c.respond_to?(:matches_day?) && c.scheduled? && (safe_matches_day(c, today, user))
        }.map(&:id)
        # The same question asked strictly - is TODAY the day it comes round -
        # rather than "has it been due since some earlier day".
        #
        # A chore belongs here only if it is actually due on the current day.
        # `matches_day?` answers
        # `date >= due_on` for relative and after_chore schedules, so anything
        # left undone matches every morning from then on, forever - and every
        # bucket built from it inherited that. See Chore#strictly_matches_day?.
        strictly_due_ids = matches_today_ids.select { |id| safe_strictly_due(by_id[id], today, user) }.to_set
        # Due on some earlier day and still standing. It is a real backlog and
        # it joins the one below rather than being dropped - what it is not is
        # today.
        schedule_overdue_ids = matches_today_ids.reject { |id| strictly_due_ids.include?(id) }

        # Average local-hour of the CURRENT USER's completions per
        # chore. Used to annotate pending items with a "typical_time"
        # label so Familiar can weigh "should I nudge this now" instead of
        # blindly listing everything - e.g. Wordle typically done at 9
        # PM, don't push it at 7 AM. Per-user (not household) because
        # habits are personal: two people may do the same chore
        # at very different times. 7-day window keeps it responsive to
        # recent patterns without drifting on old habits.
        typical_hours = compute_typical_hours(user)

        # WHEN a chore was stamped due decides which list it belongs on, and
        # this used to ignore the date entirely: any marked_due chore that
        # wasn't otherwise on today counted as backlog, so one stamped for TODAY
        # was announced as overdue the moment it was created. ChoreSerializer
        # splits Today from Scheduled on exactly this line (see #due_today?),
        # and a future stamp is off both lists on purpose - that's how a one-off
        # gets pre-scheduled without cluttering today.
        window       = ChoreDay.range(today, user)
        marked       = chores.select { |c| c.respond_to?(:marked_due?) && c.marked_due? }
        marked_today = marked.select { |c| window.cover?(c.marked_due_at) }.map(&:id)
        marked_past  = marked.select { |c| c.marked_due_at < window.begin }.map(&:id)

        # "Due today" set: chores where TODAY specifically matters - today is the
        # day the schedule lands on, the user pinned it (hot pick), or they
        # stamped it due today. This is the `due_today:` flag on every row in
        # every bucket, so it has to be true wherever it is read: an overdue
        # chore sitting in `scheduled_today` carried `due_today: true` and any
        # turn reading that row would repeat it. Prod seed 5498 handed over ten
        # jobs, all flagged, not one of them due.
        due_ids = (strictly_due_ids.to_a + hot_ids + marked_today).uniq.to_set

        # PRIMARY today list: what the user actively decided is "for today".
        # Dailies are the user's personal rotation, hot_picks are explicit pins,
        # and a stamp for today is as deliberate as either. Everything else that
        # just happens to match today's schedule goes to the secondary
        # scheduled_today bucket so the "pending" count reflects intent, not
        # schedule-overlap.
        intentional_ids = (daily_ids + hot_ids + marked_today).uniq
        pending_ids     = intentional_ids.reject { |id| done_today_ids.include?(id) }
        # Read order, which is not the order they were collected in. Built
        # dailies-first, the top of this list is exactly what the briefing is
        # told to gloss ("daily habits I know cold") and the things that only
        # matter TODAY sat at the bottom, behind up to twenty entries. Both
        # briefings on Aug 7 read straight down it and named the dailies first.
        # Nothing is dropped or hidden - the whole list is still here, in the
        # order somebody would want to hear it.
        pending_ids     = pending_ids.sort_by { |id| pending_rank(id, daily_ids, marked_today, hot_mults) }
        done_ids        = intentional_ids.select { |id| done_today_ids.include?(id) }
        # Named "scheduled TODAY", so it holds what the schedule puts on today
        # and nothing that has merely been due since an earlier one.
        scheduled_ids = (strictly_due_ids.to_a - intentional_ids).reject { |id| done_today_ids.include?(id) }

        # Both kinds of overdue, which used to be one kind. A chore STAMPED due
        # on an earlier day was recognised as backlog; one whose SCHEDULE came
        # round on an earlier day was not, and sat in `scheduled_today` claiming
        # to be today's - a seven-day chore last done months ago sat in that
        # bucket every morning indefinitely.
        overdue = (marked_past + schedule_overdue_ids).uniq.reject { |id|
          intentional_ids.include?(id) || strictly_due_ids.include?(id) || done_today_ids.include?(id)
        }

        # The short list, and the ONLY chores a Today briefing can see (see
        # Familiar::Oracle::ContextTalent::BRIEFING_WITHHELD). Whatever lands here gets
        # read out loud, so the bar is "worth interrupting someone with", not
        # "technically on today".
        #
        # One thing clears it: a chore STAMPED due today and not a daily habit,
        # which is the one nobody remembers on their own. The schedule adds the
        # rest a few lines down.
        #
        # BEING PINNED IS NOT A REASON TO BE HERE, and every attempt to draw
        # the line somewhere inside the pins failed in a different direction.
        # Handing all of them over rebuilds the read-out this method exists to
        # prevent - around seven get pinned at 2x every single morning against
        # a handful of 5x ever, so that set IS the daily rotation wearing
        # another name. Taking only the ones above the routine multiplier then
        # hides a chore that is pinned AND genuinely due, because the pin pulls
        # it out of the schedule's reach and the multiplier test drops it
        # again.
        #
        # So the pin decides nothing here. What it still does is RIDE ALONG:
        # `slim_chore` keeps `hot` on any row that earned its place some other
        # way, and the `hot` writing rule turns that into the double-points
        # aside. The multiplier is a detail about a job, never the reason a job
        # is mentioned.
        #
        # No cap on the result. A count is not what makes a briefing readable -
        # being right about what belongs in it is - and every ceiling tried here
        # either got ignored while the list was in front of the model, or cut
        # the tail off a day that genuinely had a lot going on. If eight
        # different one-off jobs are stamped for today, eight is the honest
        # answer and the day really is like that.
        due_today_ids = pending_ids.select { |id|
          # The ChoreDaily rotation never belongs in a briefing: that list is
          # the person's own answer to "what do I do every day", so it leaves
          # here unconditionally.
          next false if daily_ids.include?(id)

          marked_today.include?(id)
        }

        # And what the SCHEDULE puts on today.
        #
        # Chores scheduled DUE TODAY belong in a briefing, dailies aside. The
        # weekly bin run, the fortnightly nails, the two-monthly filter - none
        # of them are reachable from a briefing otherwise. They land in
        # `scheduled_today`, which a briefing
        # never sees, so a whole shape of "today is not like other days" was
        # missing from every one.
        #
        # What stops this becoming the read-out the rest of this method exists
        # to prevent is the CADENCE. Anything that comes round every day or
        # every other day is a habit, and a habit read back is what makes a
        # briefing worthless; a Wednesday-only chore on a Wednesday is news by
        # definition.
        #
        # `scheduled_ids` is strictly today now (see strictly_due_ids), so what
        # this line still does is drop the everyday rhythm. Hand over ten jobs
        # and a briefing reads out all of them, plus "It's trash day" off
        # "Bring trash cans in" - which is not the trash-day chore at all, it's
        # the follower that comes round the day AFTER the cans go out.
        #
        # An overdue chore is still on the Today tab, still completable, still
        # in `overdue_backlog` and `all_names`. It is just not today.
        #
        # Read off `strictly_due_ids` and NOT `scheduled_ids`: that one has
        # already had `intentional_ids` taken out of it, so a chore that was
        # pinned as well as due went missing entirely - the pin removed it from
        # here, and the pin was the only thing that could have put it back.
        #
        # A weekly chore pinned at 2x on the morning it is due drops out of
        # JOBS TODAY entirely, leaving a genuinely-due job unmentioned while
        # the rest of the day's list reads normally.
        due_today_ids += strictly_due_ids.reject { |id|
          daily_ids.include?(id) || done_today_ids.include?(id) || routine_cadence?(by_id[id])
        }
        due_today_ids = due_today_ids.uniq

        # A household chore assigned to somebody else is theirs to do: it's on
        # the grid for everyone and on nobody else's Today
        # (ChoreSerializer#today_visible?), so it's in nobody else's day here
        # either. It stays in `all_names`, which is what crediting them with
        # it matches against.
        others = chores.select { |c| c.assigned? && c.assigned_to_user_id != user.id }.to_set(&:id)
        due_today_ids -= others.to_a
        pending_ids   -= others.to_a
        hot_ids       -= others.to_a
        scheduled_ids -= others.to_a
        overdue       -= others.to_a

        {
          due_today:       tag_groups(due_today_ids.filter_map { |id|
            slim_chore(by_id[id], typical_hours[id], due_ids, hot: hot_mults[id])
          }.first(20)),
          pending_today:   pending_ids.filter_map { |id|
            slim_chore(by_id[id], typical_hours[id], due_ids, hot: hot_mults[id])
          }.first(20),
          done_today:      done_ids.filter_map { |id|
            slim_chore(by_id[id], typical_hours[id], due_ids, by: actor_names[credited_to[id]], hot: hot_mults[id])
          }.first(20),
          hot_picks:       hot_ids.filter_map { |id|
            slim_chore(by_id[id], typical_hours[id], due_ids, hot: hot_mults[id])
          }.first(15),
          scheduled_today: scheduled_ids.filter_map { |id| slim_chore(by_id[id], typical_hours[id], due_ids) }.first(20),
          overdue_backlog: overdue.filter_map       { |id| slim_chore(by_id[id], nil, due_ids) }.first(20),
          # The FULL roster of every active (non-archived) chore, names only.
          # This is what `complete_chore` matches against so a chore that
          # isn't due today, isn't overdue, and isn't a hot pick can STILL be
          # recognized as a real chore instead of getting logged as an event.
          all_names:       chores.map(&:name).uniq.sort.first(120),
        }
      rescue StandardError => e
        Familiar::Errors.report(section: "context.chore_buckets", exception: e, user: user)
        default_buckets
      end

      # Emotional state block: what they said about themselves the last time
      # they were asked, if they were.
      #
      # `pet_expression` was here too, and in the at-a-glance line, because the
      # model set its own face and needed to know which one was on to decide
      # whether to change it. It doesn't - Familiar::Sentiment reads the
      # conversation and chooses - so telling it would be handing it a fact with
      # nothing to do but describe out loud, and one derived from its own last
      # reply at that.
      def emotional_state(conversation, now)
        user = conversation.user
        latest_check_in = user.action_events
          .where(name: "check_in")
          .order(timestamp: :desc)
          .limit(1)
          .first
        check_in_summary = if latest_check_in
          # Ship a natural-language vibe description INSTEAD of the raw
          # label word ("good", "low", etc). If the label appears here
          # Familiar pattern-matches and echoes it ("you checked in good") -
          # feels like variable interpolation. The vibe gives the same
          # signal without the specific word to grab.
          mood = latest_check_in.data.is_a?(Hash) ? latest_check_in.data["mood"] : nil
          {
            vibe:      Familiar::Context.mood_vibe_for(mood),
            hours_ago: ((now - latest_check_in.timestamp) / 1.hour).round(1),
          }
        end

        { last_check_in: check_in_summary }
      end

      def default_buckets
        {
          due_today:       [],
          pending_today:   [],
          done_today:      [],
          hot_picks:       [],
          scheduled_today: [],
          overdue_backlog: [],
          all_names:       [],
        }
      end

      # What a person would want told first. Stamped due today and not a daily
      # habit is the one nobody remembers on their own; a hot pick is worth
      # knowing and sorts by how hot; a daily is the thing they know cold, so it
      # goes last. Ties keep their collected order, which groups by bucket.
      def pending_rank(id, daily_ids, marked_today, hot_mults)
        daily = daily_ids.include?(id)
        return [0, 0] if marked_today.include?(id) && !daily
        return [1, -hot_mults[id].to_f] if hot_mults.key?(id)
        return [2, 0] unless daily

        [3, 0]
      end

      # Does this happen EVERY day? That is the whole test, and it is a low bar
      # on purpose.
      #
      # It doesn't have to guess at habits, because the app already has an
      # explicit answer for those: `ChoreDaily` is the person's own rotation,
      # and `due_today_ids` drops those separately a few lines up. All that's
      # left for a cadence to decide is whether something recurs so often that
      # naming it is padding with a clock time on it.
      #
      # It briefly excluded every-other-day too, which is wrong: a weekly trash
      # or laundry or mail reminder has to show up despite happening every week,
      # and a chore on a two-day interval is the same case - a rhythm with a gap
      # in it is a day being different
      # from the one before it, which is the definition of news here.
      #
      # `relative` and `custom` are the two freqs that carry an interval instead
      # of a name; `after_chore` is deliberately not routine at any interval,
      # since its anchor decides when it lands.
      def routine_cadence?(chore)
        return false if chore.nil?

        data = chore.recurrence_data
        return true if %w[daily weekdays].include?(data[:freq].to_s)
        return false unless %w[relative custom].include?(data[:freq].to_s)
        return false unless data[:unit].to_s == "day"

        data[:interval].to_i <= 1
      end

      # Several chores that are plainly one job.
      #
      # Wednesday is five rows - gather the trash, gather the recycling, take
      # the bags out, take the cans out, bring them back in - and read one by
      # one it buries a day that really only has one thing on it, when the
      # whole group is sayable as "It's trash day".
      #
      # The shared word IS the job, so it becomes the label. The briefing prompt
      # has asked for this batching in prose for a while and had nothing to
      # batch ON; a word computed here is a fact the model can act on rather
      # than a pattern it has to notice.
      #
      # VERBS are not labels, hence the stop list: "take out the trash" and
      # "take the dog out" share nothing but the taking.
      def tag_groups(rows)
        by_word = Hash.new { |h, k| h[k] = [] }
        rows.each { |row|
          row[:name].to_s.downcase.scan(/[a-z]{3,}/).map(&:singularize).uniq.each { |word|
            by_word[word] << row unless GROUP_STOPWORDS.include?(word)
          }
        }

        # Biggest group first, and a row joins only one of them. A chore that
        # ends up in two gets read out twice, which is the thing this is here
        # to stop happening.
        taken = Set.new
        by_word.sort_by { |word, found| [-found.length, word] }.each { |word, found|
          free = found.reject { |row| taken.include?(row[:id]) }
          next if free.length < GROUP_MIN

          free.each { |row|
            row[:group] = word
            taken << row[:id]
          }
        }
        rows
      end

      def slim_chore(chore, typical_hour=nil, due_ids=nil, by: nil, hot: nil)
        return nil if chore.nil?

        out = {
          id:   chore.id,
          name: chore.name,
        }
        # Present ONLY on a done chore somebody else in the house did.
        out[:by] = by if by.present?
        # "5x" rather than 5.0 - the label is how it's written on the chores
        # page, so quoting it back reads as a fact rather than a calculation.
        out[:hot] = "#{hot.to_f.round(1).to_s.delete_suffix(".0")}x" if hot.present?
        out[:freq] = chore.freq.to_s if chore.respond_to?(:freq) && chore.freq.present?
        # Only when it's NOT the default. Stamping "normal" on every row
        # spends tokens saying nothing and trains Familiar to read the field
        # as noise; the levels that carry information are the other four.
        # The effective level, so a bump or escalation reads the way the card
        # shows it.
        if chore.respond_to?(:effective_priority_for)
          level = chore.effective_priority_for
          out[:priority] = level unless level == "normal"
        end
        if chore.respond_to?(:assigned?) && chore.assigned?
          out[:assigned_to] = chore.assigned_to_user&.first_name
        end
        if typical_hour
          out[:typical_hour] = typical_hour.round(1)
          out[:typical_time] = typical_time_label(typical_hour)
        end
        out[:due_today] = due_ids.include?(chore.id) if due_ids
        out
      end

      def household_names(ids)
        return {} if ids.blank?

        User.where(id: ids).index_by(&:id).transform_values(&:first_name)
      end

      # Rolling-window average local hour of completion per chore, for
      # THIS user only. Habits are personal - two people may do
      # the same shared chore at very different times, so averaging
      # across the household would produce a meaningless midpoint.
      # 7-day window keeps it responsive to the person's current rhythm.
      def compute_typical_hours(user)
        tz = ActiveSupport::TimeZone[user.timezone] || Time.zone
        by_chore = Hash.new { |h, k| h[k] = [] }
        ChoreCompletion
          .where(user_id: user.id)
          .where("completed_at > ?", 7.days.ago)
          .pluck(:chore_id, :completed_at)
          .each { |chore_id, ts|
            # completed_at is timestamp-without-timezone but stores UTC.
            # Attach UTC then convert to the user's local tz to get the
            # local hour they typically finish at.
            local = ts.utc.in_time_zone(tz)
            by_chore[chore_id] << (local.hour + (local.min / 60.0))
          }
        by_chore.transform_values { |hours| hours.sum / hours.length }
      end

      # Human-readable label bucketing the numeric hour. Familiar uses the
      # label naturally in prose ("Wordle is usually a late-evening
      # thing") and the raw hour to reason about "before / after typical".
      def typical_time_label(hour)
        case hour.to_i
        when 5..7   then "early morning"
        when 8..10  then "morning"
        when 11..13 then "midday"
        when 14..16 then "afternoon"
        when 17..19 then "evening"
        when 20..22 then "late evening"
        else             "overnight"
        end
      end

      # `matches_day?` on some chore types raises on malformed recurrence
      # data; a Familiar context build must never blow up over a single bad chore.
      def safe_matches_day(chore, day, user)
        chore.matches_day?(day, user)
      rescue StandardError
        false
      end

      def safe_strictly_due(chore, day, user)
        return false unless chore.respond_to?(:strictly_matches_day?)

        chore.strictly_matches_day?(day, user)
      rescue StandardError
        false
      end

      # Only TODAY's events. Previously used a rolling 24h window, which
      # in the morning meant "mostly yesterday" - Familiar would then recap
      # yesterday when asked about today. Anchoring to perceived_today's
      # beginning-of-day matches how the Chores app groups completions
      # and keeps Familiar focused on the current day.
      def recent_events(user, now)
        return [] unless user.respond_to?(:action_events)

        # Familiar::Day rather than Date#beginning_of_day: the latter resolves in
        # Time.zone (UTC app-wide), so on a UTC-6 account "today" opened at 6pm
        # the previous evening and swept yesterday's tail into the briefing —
        # the exact thing the seed prompt then has to talk it out of.
        start_of_today, = Familiar::Day.range(user, now: now)
        user.action_events
          .where(timestamp: start_of_today..)
          .order(timestamp: :desc)
          .limit(RECENT_EVENTS_LIMIT)
          .map { |e|
            age_min = ((now - e.timestamp) / 60).to_i
            {
              id:    e.id,
              name:  e.name,
              at:    Familiar::Clock.at(e.timestamp, zone: user.timezone),
              # Relative age label. Familiar weights recency by this: "just
              # now" and "N min ago" are live signals, older ones fade.
              # No hard cutoff - Familiar decides based on the label.
              age:   age_label(age_min),
              notes: e.notes.to_s.first(60),
              data:  Familiar::EventSearch.data_phrase(e).presence,
            }.compact
          }
      rescue StandardError => e
        Familiar::Errors.report(section: "context.recent_events", exception: e, user: user)
        []
      end

      # The person's lists, each with the SECTIONS defined on it (produce,
      # dairy, a store name, an aisle). Lets Familiar file a new item under the
      # right existing section instead of guessing a freeform category. Only
      # the section NAMES ship - that's all the add/edit talents need to match.
      # Lists with no sections still appear (bare name) so Familiar knows the
      # roster of lists that exist.
      #
      # A link ships because the alternative is a guess. `app_pages` carries
      # `/lists`, the INDEX, and that was the only list link Familiar had - so
      # "send me a link to my Doctor list" got answered with
      # `[Doctor!](https://ardesian.com/lists)`, which is a correct link to the
      # wrong page and reads as a working one until it's tapped.
      #
      # BY ID, not by slug. `ListsController#set_list` takes either, and the
      # manifest already builds `/lists/<id>` - but a slug is derived from the
      # NAME, and a name gets renamed. A link Familiar handed over last week is
      # still sitting in the thread, and the id is what keeps it working.
      #
      # ONE `url` TEMPLATE for the section, not an absolute url per row. This
      # shipped as a url on all 147 rows, of which the model uses exactly one:
      # 9,961 bytes to say `https://ardesian.com/lists/` a hundred and
      # forty-seven times, against 1,767 bytes of actual list names. The
      # template plus an id per row is 5,591 - the same information, 44%
      # smaller, on every turn that reads this section.
      #
      # The template sits INSIDE the section rather than in `app_pages`,
      # because the two are fetched independently and a model holding the ids
      # with the host somewhere it didn't ask for is a model that writes
      # `/lists/151` - which is relative, resolves against the `familiar.`
      # subdomain, and 404s without saying so.
      def lists(user)
        return { url: nil, items: [] } unless user.respond_to?(:ordered_lists)

        {
          url:      format(LIST_URL_TEMPLATE, host: Familiar::AppPages.host),
          items:    list_items(user),
          builders: builders(user),
        }
      end

      def list_items(user)
        hearths = hearth_priorities(user)
        user.ordered_lists.includes(:sections).map { |list|
          entry = { id: list.id, name: list.name }
          section_names = list.sections.map(&:name).compact_blank
          entry[:sections] = section_names if section_names.any?
          entry[:on_hearth] = hearths[list.id] if hearths[list.id]
          entry
        }
      rescue StandardError => e
        Familiar::Errors.report(section: "context.lists", exception: e, user: user)
        []
      end

      # Per list shown on a hearth, its pet and which sections (or /patterns/ on
      # the item name) make an item very high or high there: Familiar::HearthList
      # has the pet say the newest high item and shout the newest very high one.
      # A priority on such a list is a section to move the item into, never the
      # item's important flag, which no hearth reads.
      def hearth_priorities(user)
        Conversation.accessible_hearths_for(user).to_a.each_with_object({}) { |hearth, by_list|
          config = Familiar::HearthList.settings(hearth)
          next if config[:list_id].nil?

          (by_list[config[:list_id]] ||= []) << {
            pet:       hearth.familiar_name,
            very_high: config[:very_high],
            high:      config[:high],
          }.compact_blank
        }
      rescue StandardError => e
        Familiar::Errors.report(section: "context.lists", exception: e, user: user)
        {}
      end

      # Each Stock and Meals page by name, so a pantry or a food page is recognized when it's
      # named. Their items are read with `show_builder`.
      def builders(user)
        Familiar::Builders.summary(user)
      rescue StandardError => e
        Familiar::Errors.report(section: "context.builders", exception: e, user: user)
        []
      end

      def age_label(minutes)
        return "just now" if minutes < 2
        return "#{minutes} min ago" if minutes < 60

        hours = minutes / 60
        return "#{hours}h ago" if hours < 6

        "much earlier today"
      end

      # Pending FamiliarReminders scheduled in the next 48 hours, scoped to THIS
      # conversation. Lets Familiar notice existing reminders when the user asks
      # something related, and see recently-scheduled ones to avoid
      # double-booking.
      def upcoming_reminders(conversation, now)
        return [] unless defined?(FamiliarReminder)

        tz    = conversation.user.timezone
        today = now.in_time_zone(tz).to_date
        plans = Familiar::Plan.shared_ids(conversation.user)
        live  = FamiliarReminder.upcoming(now, 48).where(conversation_id: conversation.id).limit(15).map { |r|
          {
            id:           r.id,
            fire_at:      Familiar::Clock.day_at(r.fire_at, zone: tz),
            kind:         r.kind,
            body:         r.body.to_s.first(120),
            # Set when this row is one part of a request that made several -
            # `edit_plan` changes them together.
            plan:         (r.plan_id if plans.include?(r.plan_id)),
            only_if:      (ScheduleCondition.describe(r.condition) if r.condition.present?),
            # A recurring reminder rolls `fire_at` forward the moment it fires,
            # so the next occurrence is all that's visible and the one that just
            # went off looks like it never did - announced as "tomorrow at 8:00
            # AM" half an hour after it rang that morning.
            last_fired:   (r.last_fired_at && Familiar::TimeParser.friendly(r.last_fired_at, user: conversation.user)),
            # nil for a one-off, "daily" / "every weekday" / "monthly" / ...
            # for a repeat — the same labels an agenda item carries, from the
            # same mapping. A BRIEFING drops the everyday ones on this tag
            # (Familiar::Oracle::ContextTalent.without_routine_reminders); everywhere
            # else it just says how often, which is worth knowing when asked.
            cadence:      cadence_label(r.normalized_recurrence),
            # The row that FIRES the briefing, which is an ordinary recurring
            # reminder on purpose (Familiar::TodaySchedule) so it can be moved and
            # cancelled like any other. Unmarked it reads as something on their
            # plate, and it has gone out as one: a briefing closing with
            # "there's one reminder in play already: Today briefing", and
            # "what's happening tomorrow?" answered "that Today briefing
            # reminder is still sitting there from this morning" — hours after
            # it had already run that day.
            #
            # Familiar::Oracle::ContextTalent drops it outright on a briefing turn. This
            # is for every other turn, where it has to stay reachable: "move my
            # morning briefing to nine" is a real request and it needs the id.
            own_briefing: (true if Familiar::TodaySchedule.briefing?(r)),
            # Whether it falls on the day being briefed. The window is 48 hours
            # and the stamp is a weekday name, so a briefing turn had tomorrow's
            # reminders in front of it wearing "Fri 10:00 AM" and read one out
            # as "10 AM" — a cadence promised for a morning it was never due
            # on, with nothing arriving. A BRIEFING drops the
            # other days on this tag (ContextTalent.without_other_days); every
            # other turn keeps them, because "what's coming up" means the window.
            not_today:    (true unless r.fire_at.in_time_zone(tz).to_date == today),
          }.compact
        }
        live + standing(conversation) + already_rang(conversation, now) +
          switched_off(FamiliarReminder, conversation)
      rescue StandardError => e
        Familiar::Errors.report(section: "context.upcoming_reminders", exception: e, user: conversation.user)
        []
      end

      # One-offs that already RANG, for two days after they did.
      #
      # A recurring reminder rolls forward and stays in `pending`, so it's still
      # in the list above and `last_fired` says when it went off. A one-off sets
      # `fired_at`, drops out of `pending`, and vanishes completely - the row
      # that was the entire subject of a conversation an hour ago is simply not
      # there any more.
      #
      # What that costs: a reminder that rang at 7:00 PM gets announced the next
      # morning as "set for this evening", read off the thread and re-dated a
      # day forward. Nothing in
      # context contradicted that, because there was nothing in context at all:
      # an absence can't argue, and it leaves the transcript as the only source
      # for a reminder - and a transcript has no idea what day it is.
      def already_rang(conversation, now)
        FamiliarReminder.where(conversation_id: conversation.id, cancelled_at: nil)
          .where(fired_at: (now - 48.hours)..now).order(fired_at: :desc).limit(5).map { |r|
            {
              id:     r.id,
              body:   r.body.to_s.first(120),
              status: :already_rang,
              rang:   Familiar::TimeParser.friendly(r.fired_at, user: conversation.user),
            }
          }
      rescue StandardError
        []
      end

      # Rows the person turned OFF from the reminders panel. They still exist,
      # they're still listed there, they just aren't running.
      #
      # Familiar could only ever see live ones, which made a whole class of
      # question unanswerable: "I'm still seeing it in the Reminders list" is
      # TRUE and "I cancelled it" is also true, and with no way to
      # hold both, the reply argued about whether it was a reminder or a lookout.
      # Marked `status: off` so the difference is a fact rather than an absence.
      # A standing rule with nothing on it yet - "half an hour before any
      # interview", set on a week with no interview booked. It has no `fire_at`
      # at all, so the 48-hour window above cannot see it, and not seeing one is
      # exactly how a second copy of the same rule gets set on top of it.
      #
      # No time on the row, because there isn't one. `rule` is what it's waiting
      # for, and that is the only true thing to say about when it goes off.
      def standing(conversation)
        FamiliarReminder.pending.where(conversation_id: conversation.id, fire_at: nil)
          .limit(10).map { |r|
            {
              id:     r.id,
              body:   r.body.to_s.first(120),
              rule:   ::Anchor.describe(r.anchor),
              status: :standing,
            }.compact
          }
      rescue StandardError
        []
      end

      def switched_off(klass, conversation)
        klass.where(conversation_id: conversation.id, fired_at: nil)
          .where.not(cancelled_at: nil)
          .order(cancelled_at: :desc).limit(5).map { |r|
            { id: r.id, body: r.body.to_s.first(120), status: :off }
          }
      rescue StandardError
        []
      end

      # Countdowns on the clock right now. Familiar could START a timer and then
      # had no idea it existed: prod "Cancel my timers" got "I can't stop a
      # running countdown from here", one minute after Familiar set one itself.
      # Blind is the reason it said no, so this is half of the fix and
      # `cancel_timer` is the other half.
      #
      # A fired-but-unacknowledged timer is deliberately included - it's still
      # on screen, still alarming, and "turn that off" means it.
      def running_timers(user)
        return [] unless defined?(Timer)

        Familiar::Timers.live_for(user).limit(10).map { |t|
          {
            id:        t.id,
            label:     t.name.to_s.presence,
            remaining: timer_remaining(t),
            # What runs when it ends, so "what's after the pasta timer?" has an
            # answer and the same step isn't chained on twice.
            then:      Familiar::ProposalBuilder.queued_after(t),
          }.compact
        }
      rescue StandardError => e
        Familiar::Errors.report(section: "context.running_timers", exception: e, user: user)
        []
      end

      def timer_remaining(timer)
        return "already up, still ringing" if timer.fired?

        start = Familiar::Timers.scheduled(timer)
        if start
          at = Familiar::Clock.at(Time.zone.parse(start["at"].to_s), zone: timer.user.timezone)
          return "not started - a #{Familiar::Timers.humanize_seconds(start["seconds"])} timer starting at #{at}"
        end

        left = timer.remaining_ms.to_i / 1000
        state = timer.paused? ? " (paused)" : ""
        "#{Familiar::Timers.humanize_seconds(left)} left#{state}"
      rescue StandardError
        nil
      end

      # Condition-based reminders (Lookout) still waiting for their
      # signal - "remind me next time I'm at Costco", "when I brush my
      # teeth". Lets Familiar see what it's already watching for so it doesn't
      # set a duplicate, and can reference/cancel them by id.
      def active_lookouts(conversation, _now=Time.current)
        return [] unless defined?(Lookout)

        plans = Familiar::Plan.shared_ids(conversation.user)
        live = Lookout.active.where(conversation_id: conversation.id).order(:created_at).limit(15).map { |w|
          {
            id:         w.id,
            when:       (w.metadata.is_a?(Hash) ? w.metadata["human_when"].to_s.presence : nil) || w.invoked_scope,
            body:       w.body.to_s.first(120),
            plan:       (w.plan_id if plans.include?(w.plan_id)),
            only_if:    (ScheduleCondition.describe(w.condition) if w.condition.present?),
            # Present only on a hand-written lookout. Carried so a "why did that
            # fire" (or a near-duplicate) can be reasoned about from the actual
            # condition rather than the prose around it. It is also the ONLY
            # thing separating two lookouts whose prose is identical - two
            # doorbell lookouts both read "🔔 Someone's at the doorbell."
            attunement: w.attunement,
            # What it DOES when it trips, on the two kinds that don't say
            # anything. Without it a lookout that starts a timer is indistinguish-
            # able here from one that sends a message, which is the exact
            # distinction somebody asking for a timer cared about.
            does:       lookout_does(w),
          }.compact
        }
        live + switched_off(Lookout, conversation)
      rescue StandardError => e
        Familiar::Errors.report(section: "context.active_lookouts", exception: e, user: conversation.user)
        []
      end

      def lookout_does(lookout)
        return "casts #{lookout.run_spell_name.presence || lookout.run_scope}" if lookout.action?
        return "starts a #{Familiar::Timers.humanize_seconds(lookout.timer_seconds)} timer" if lookout.timer?
        return "sounds an alarm" if lookout.alarm?

        nil
      end

      # Index of spells that can be invoked by scope name via the
      # `invoke_spell` talent. Sourced from ACCESSIBLE spells (owned +
      # shared), so a spell one person owns and shares shows up in the other
      # person's Familiar too - and executes as its owner, with the owner's
      # credentials. Gated on the owner's explicit `familiar_enabled` opt-in;
      # without it the index would be ~380 entries of mostly plumbing and
      # Familiar would have no way to tell a scene from a webhook receiver.
      #
      # Covers filtered attunements too, not just bare scopes: `invoke_spell`
      # calls `Arcana.invoke(user, scope, data)`, so `event:add name::Transaction`
      # is reachable by supplying `add name::Transaction` as data. We ship the
      # FULL attunement (not just the scope) because that pattern is what tells
      # Familiar which data the spell is filtering on.
      #
      # And the full attunement ONLY. A `scope` field rode alongside it, which was
      # `attunement.split(":").first` - always a prefix of the string printed
      # immediately after it, and on 24 of the 60 rows that ship, the entire
      # string a second time (an attunement with no colon is its own scope:
      # `goodMorning`, `watch-action`, `SyncOfflineTriggers`). 1,307 bytes of
      # the section's 10,127 to repeat what was already there. Nothing read it -
      # `TalentContext#resolve_invocation` computes its own, off the row.
      def attuned_spells(user)
        return [] unless defined?(Spell)

        user.accessible_spells.familiar_visible.where.not(attunement: [nil, ""])
          .limit(60)
          .pluck(:id, :name, :attunement, :description)
          .reject { |_, _, attunement, _| attunement.to_s.match?(/(^|\s)sigil\(/i) }
          .map { |id, name, attunement, desc|
            {
              id:          id,
              name:        name,
              attunement:  attunement.to_s.strip,
              description: desc.to_s.strip.presence,
            }.compact
          }
      rescue StandardError => e
        Familiar::Errors.report(section: "context.attuned_spells", exception: e, user: user)
        []
      end

      # Index of Arcana sigil spells callable via the `cast_sigil`
      # talent. Same accessible + opted-in sourcing as attuned_spells above.
      # We ship the raw signature so Familiar can read the arg names/types
      # without us parsing the Arcana signature grammar server-side, plus the
      # description so it knows WHEN the sigil is the right call.
      def sigils(user)
        return [] unless defined?(Spell)

        user.accessible_spells.familiar_visible.sigils
          .limit(80)
          .pluck(:id, :name, :attunement, :description)
          .map { |id, name, attunement, desc|
            { id: id, name: name, signature: attunement.to_s.strip, description: desc.to_s.strip.presence }.compact
          }
      rescue StandardError => e
        Familiar::Errors.report(section: "context.sigils", exception: e, user: user)
        []
      end

      # The person's saved rituals, run by `run_ritual`. `steps` is a plain
      # summary rather than the raw payloads: it's there so Familiar can tell them
      # what a ritual does and recognise when a request IS one, and the actual
      # arguments only matter at run time, where they're read from the record.
      def rituals(user)
        return [] unless user.respond_to?(:rituals)

        user.rituals.enabled.ordered.limit(30).map { |r|
          { id: r.id, name: r.name, description: r.description.presence, steps: r.summary }.compact
        }
      rescue StandardError => e
        Familiar::Errors.report(section: "context.rituals", exception: e, user: user)
        []
      end

      # Brain-dump ideas the person stashed, eligible to resurface now (active,
      # or a defer whose relevant_at has passed). Grouped so Today / What now
      # can pull one from the relevant bucket. Each: { id, category, idea,
      # waiting } where `idea` is the summary if Familiar sorted it, else the raw
      # body, and `waiting` is how long it's been sitting.
      #
      # Oldest first: this list is what keeps a loose end from going quietly
      # missing, so the one at most risk of that goes at the top.
      def stashed_ideas(user)
        return [] unless user.respond_to?(:lore)

        now  = Time.current
        # Newest twelve, read oldest-first - same reason as
        # Familiar::Personality#open_loops_block, which had the same bug. An
        # ascending cap drops the tail, and the tail is what was just said.
        rows = user.lore.kind_stash.surfaceable.includes(:notes)
        rows = rows.order(created_at: :desc).limit(12).to_a.reverse
        rows.map { |i|
          count = i.notes.size
          {
            id:           i.id,
            category:     i.category,
            idea:         i.summary.presence || i.content.to_s.first(140),
            waiting:      i.waiting_label,
            # Only present on a thread. Their absence is the signal that the
            # `idea` line above is the whole of it and nothing needs opening.
            notes:        (count.positive? ? count : nil),
            last_touched: (i.thread_label(now) if count.positive?),
          }.compact
        }
      rescue StandardError => e
        Familiar::Errors.report(section: "context.stashed_ideas", exception: e, user: user)
        []
      end

      # What the house is doing, off the Home Assistant state cache. The answer
      # to "is the doggy door shut?" without a live call — and without the
      # "I can't check that from here" that used to come out when no Arcana
      # sigil happened to cover it.
      def device_states(user)
        Familiar::DeviceStates.for_user(user)
      rescue StandardError => e
        Familiar::Errors.report(section: "context.device_states", exception: e, user: user)
        []
      end

      # Observed payload shapes, so a custom lookout names a field that exists.
      # Recorded by Familiar::InvocationShapes off the live bus rather than described
      # anywhere by hand, which is the point — a hand-written list of fields
      # goes stale the first time a serializer changes and nobody notices,
      # because a lookout that matches nothing looks like a lookout that hasn't
      # fired yet.
      def invocation_shapes(user)
        Familiar::InvocationShapes.for_user(user)
      rescue StandardError => e
        Familiar::Errors.report(section: "context.invocation_shapes", exception: e, user: user)
        []
      end

      # Which records already move each other. Worth having before wiring a new
      # pairing (there may already be one, pointing the other way) and before
      # explaining why something ticked itself off — "I didn't do that, the
      # link did" is only sayable by something that can see the links.
      def record_links(user)
        RecordLink.live.where(user_id: user.id).order(:source_name).limit(60).map { |l|
          { id: l.id, does: l.sentence, broken: l.broken_ends.presence }.compact
        }
      rescue StandardError => e
        Familiar::Errors.report(section: "context.record_links", exception: e, user: user)
        []
      end

      # What actually ran in this thread, most recent first.
      #
      # Familiar::Oracle::History deliberately leaves the `familiar_activity` receipt
      # chips OUT of the transcript, and it's right to: replayed as assistant
      # turns they teach Familiar to narrate receipts instead of talking. The cost
      # was that Familiar had no record of its own actions at all, so when it was
      # told it hadn't done something it could only argue from its own prose.
      # "Oh you didn't do anything" gets "Ahh, nope, I did." when nothing has
      # run. "That's not correct, that's the laundry button being pressed" gets
      # "I've got a watch on the dryer stop call already, not the button press."
      # when the lookout really is on the button.
      # Both were confident, both were wrong, and both were checkable.
      #
      # Context is where that belongs rather than history: here it is a FACT to
      # read, not a turn to imitate, so the receipt-narration problem stays
      # solved. Short window on purpose - this answers "did you just do that?",
      # not "what have you ever done".
      def recent_actions(conversation, now)
        rows = conversation.messages
          .where("messages.created_at > ?", now - 3.hours)
          .where("messages.metadata ->> 'kind' = ?", "familiar_activity")
          .order(created_at: :desc)
          .limit(8)

        rows.map { |msg|
          meta = msg.metadata.to_h
          {
            at:     Familiar::Clock.at(msg.created_at, zone: conversation.user.timezone),
            did:    msg.body.to_s.gsub(/\*\*/, ""),
            talent: meta["talent_name"],
            ok:     meta["ok"] != false,
          }.compact
        }
      rescue StandardError => e
        Familiar::Errors.report(section: "context.recent_actions", exception: e, user: conversation.user)
        []
      end

      # `summary` is the row's LABEL, which for most talents is the bare name of
      # the thing - a chore, a list item. Everything that makes one row differ
      # from another identical one is in the `sublabel`: who it was credited to,
      # what time it will be recorded at, the note attached. Without it, prod
      # 5881 ("those were all marked as done yesterday, right?") had four rows
      # in context reading `Take trash cans out` and no way to tell that two of
      # them said "at yesterday 2 pm" and two did not, so it answered that it
      # couldn't see. It could; the field had been dropped on the way in.
      #
      # `status` rides along for the same reason: a dispelled row still sits on
      # the card, and a list of them with no state reads as work that stands.
      def active_proposals(conversation)
        rows = ConversationAction.active.where(
          conversation_id: conversation.id,
          talent_name:     "familiar_proposals",
        ).limit(5)

        rows.flat_map { |a|
          Array(a.buttons).map { |b|
            {
              id:      b["id"],
              talent:  b["talent_name"],
              summary: b["label"],
              detail:  b["sublabel"].to_s.presence,
              status:  b["status"].to_s.presence,
            }.compact
          }
        }
      rescue StandardError => e
        Familiar::Errors.report(section: "context.active_proposals", exception: e, user: conversation.user)
        []
      end

      # Open questions a partner's companion has relayed to THIS user, still
      # waiting on their answer. Surfaced so that when the user answers in
      # conversation ("tell them tacos", or just "tacos"), Familiar knows to pass
      # it back via relay_answer. Pick-one/pick-any questions also show tappable
      # buttons; relay_answer still works if the user answers in words instead.
      def pending_relays(user, conversation=nil)
        FamiliarRelay.open_questions_for(user, conversation: conversation).map { |r|
          { id: r.id, from: r.from_user.first_name, question: r.body, kind: r.kind }
        }
      rescue StandardError => e
        Familiar::Errors.report(section: "context.pending_relays", exception: e, user: user)
        []
      end

      # The app's own unanswered Summons (surveys/questions). Deliberately NOT
      # surfaced in the always-loaded at-a-glance block — Familiar pulls these only
      # when the person asks about their summons, so they don't cost tokens
      # every turn.
      #
      # An INDEX, not the forms themselves: id, title, and the question names as
      # they sit on the row. That's enough to tell which summons someone means,
      # and no more, on purpose — several summons build their real fields when
      # opened (see Familiar::SummonsForm), so anything richer here would be a
      # skeleton Familiar could mistake for the finished form. `read_summons` opens
      # one for real.
      # A summons whose `options` isn't an array of question hashes — 320 rows in
      # dev carry a bare hash or nil — used to take this whole section with it:
      # `Array(a_hash)` yields PAIRS, and a pair has no `deep_symbolize_keys`.
      # Familiar::SummonsForm has always guarded for it and this didn't, so one bad
      # row among somebody's ten most recent silently emptied their summons
      # section in production and raised the turn outright in development, where
      # Familiar::Errors.report re-raises on purpose.
      def question_texts(summons)
        rows = summons.options.is_a?(Array) ? summons.options.grep(Hash) : []
        rows = rows.map(&:deep_symbolize_keys).reject { |o| o[:type].to_s == "hidden" }
        rows.filter_map { |o| o[:question].presence }
      end

      def pending_summonses(user)
        return [] unless user.respond_to?(:summonses)

        user.summonses.unanswered.order(created_at: :desc).limit(10).map { |p|
          { id: p.id, title: p.question, questions: question_texts(p) }
        }
      rescue StandardError => e
        Familiar::Errors.report(section: "context.pending_summonses", exception: e, user: user)
        []
      end
    end
  end
end

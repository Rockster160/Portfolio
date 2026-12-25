module Familiar
  module Oracle
    # The one talent Familiar calls to READ live state (chores, agenda, events,
    # reminders, ideas, spells).
    #
    # This replaces the old design where Rails shipped a context JSON inline to
    # the Mac, the Mac wrote it to local disk, and Familiar used Claude Code's
    # `Read` tool on it. Calling straight into Familiar::Context.build keeps the
    # same "only fetch when the message actually needs it" property while
    # removing the file, the disk write, and the Mac from the path entirely.
    #
    # Unlike the proposal talents this is a ROUND-TRIP talent: its output goes back
    # to the model so it can answer using what it read. See Familiar::Oracle::Turn.
    class ContextTalent
      NAME = :get_context

      # Mirrors the keys Familiar::Context.build returns. Listed explicitly rather
      # than derived so adding a context key is a deliberate decision about
      # whether Familiar should be able to ask for it.
      SECTIONS = %i[
        today_agenda
        upcoming_agenda
        today_notable
        upcoming_notable
        chores_due_today
        chores_pending_today
        chores_done_today
        chores_hot_picks
        chores_scheduled_today
        chores_overdue_backlog
        chores_all
        pebble_balance
        recent_events
        lists
        active_proposals
        recent_actions
        upcoming_reminders
        running_timers
        active_lookouts
        pending_relays
        pending_summonses
        stashed_ideas
        attuned_spells
        sigils
        device_states
        invocation_shapes
        record_links
        app_pages
        rituals
        job_search
      ].freeze

      # What a Today briefing does NOT get to see.
      #
      # A briefing exists to say what is different about this day. Everything
      # withheld here describes the ordinary week instead: the full chore
      # roster, the habits, and the calendar's standing repeats. It is taken
      # away rather than sorted, softened or capped, because every attempt to
      # describe the difference in words failed while both were in front of the
      # model - it read out whatever list it had, and the one unusual thing came
      # last or not at all.
      #
      # The briefing sees `chores_due_today`, `today_notable` and
      # `upcoming_notable`. Those are already only the exceptional rows, so
      # there is no filtering left for the model to get wrong and no count to
      # enforce.
      BRIEFING_WITHHELD = %i[
        today_agenda
        upcoming_agenda
        chores_pending_today
        chores_done_today
        chores_hot_picks
        chores_scheduled_today
        chores_overdue_backlog
        chores_all
      ].freeze

      # Sections a briefing gets whether or not it thought to ask.
      #
      # `upcoming_reminders` is on-demand like everything else, and the briefing
      # prompt only ever told the model how to FILTER it — which ones are stale,
      # which are switched off — never to go and fetch it. So a briefing that
      # didn't ask wrote the day without the half of it that lives in reminders.
      # "A very open day ahead, with nothing pressing" at 8:30, against two
      # reminders due at 9:00 and one at 10:00, all of which rang on time.
      #
      # Handed over rather than instructed, for the same reason the greeting is:
      # a rule the model has to remember to follow is one it can skip on the
      # morning it matters.
      BRIEFING_ALWAYS = %i[upcoming_reminders].freeze

      # The WEEK is the person's own. See #without_uninvolved_partner_items.
      #
      # Partner events are visible but never treated as the reader's own, and
      # only today's are worth raising at all. So today keeps everybody's and
      # the week keeps only theirs.
      PARTNER_FILTERED = %i[upcoming_notable].freeze

      # Today's partner items stay, and lose the marker naming what they run
      # into. Two different people doing two different things at the same hour
      # is not a clash, and a tag naming what it collides with is an invitation
      # to write one, and a partner's item gets read out as the reader's own.
      PARTNER_UNTAGGED = %i[today_notable].freeze

      # Sections this turn may not have, for any reason: a feature the person
      # doesn't use, or a briefing that has no business with the full roster.
      def self.withheld(user, briefing: false)
        hidden = Familiar::Features.hidden_sections(user)
        briefing ? (hidden | BRIEFING_WITHHELD) : hidden
      end

      DESCRIPTION = <<~TXT.freeze
        Look up the person's live state. Call this when their message touches
        chores, the agenda/calendar, logged events, reminders, what you're
        watching for, summons, stashed ideas, or their spells - and
        when a bare greeting means "orient me to my day". Also call it before
        telling them you can't check something: what you can reach is listed
        here, not in your own memory.

        Ask for only the sections you need. Skip this call entirely on pure
        chit-chat that touches none of it; the at-a-glance summary in your
        prompt already covers your current face and today's counts.

        Notable sections:
        - chores_all: the COMPLETE roster of active chore names. This is the
          match roster - when the person says they DID something, match against
          this before ever considering log_event. A chore counts even if it
          isn't due today.
        - chores_pending_today: their intentional today list only, not
          everything that exists.
        - pebble_balance: how many pebbles they have to spend right now.
          Fetch it before answering "how many do I have" and before any
          withdrawal phrased as a share rather than a number ("cash out half",
          "take it all") - you can't work either out from memory.
        - lists: the person's lists, each with its SECTIONS, and how you read
          what is ON one: name it in `list` to get its unchecked items, each
          with its section (null when it has none). Whenever they mention a
          list of theirs ("my skill list", "the movies we want to see") or ask
          for something that would be kept on one, look here before answering -
          never say a list doesn't exist or that you can't see it without
          having looked. Also check it before add_list_item, so an item is filed
          under an existing section (produce, dairy, a store) instead of a guess.
        - sigils / attuned_spells: what you're allowed to fire, with
          signatures and a description of what each one does. Fuzzy-match on
          purpose, not name. These cover status QUESTIONS too, not just
          commands - a sensor, door, gate, light, or the car's state is
          answerable here, so check before saying you can't see something.
        - app_pages: every page of the app with its real link - the answer to
          "how do I see my agenda" or "where are my lists".
        - rituals: sequences they named once so a single phrase runs the whole
          thing. Check here whenever a request sounds like a thing they'd have
          set up ("prep my printer", "wind down"), and run the match with
          run_ritual rather than doing the steps yourself.
        - job_search: their live job applications AND the mail that has arrived
          about them, with `logged` on each message saying whether it is
          already on the board. Fetch it before add_job_note, and whenever they
          ask where something stands - "did I hear back from anyone", "what's
          happening with <company>". A beat they mention that isn't on the board
          is worth offering to log.
        - recent_actions: what you actually RAN in this thread, newest first.
          Request it the moment they say you didn't do something, or ask
          whether you did - your own words are not evidence, and this is. If
          the thing isn't listed, it didn't happen: say so and do it.
      TXT

      # Did a get_context call actually fetch the named section? An empty or
      # null list means "everything", which includes it.
      #
      # Familiar::Oracle::Turn asks this to tell a turn that LOOKED from one that
      # answered off its own memory. Reading the arguments is the only way to
      # know: the output goes back to the model as a JSON string and nothing
      # downstream records which sections were in it.
      def self.serves?(args, section)
        named = args.is_a?(Hash) ? Array(args["sections"] || args[:sections]) : []
        named.empty? || named.map { |s| s.to_s.to_sym }.include?(section)
      end

      # `user:` narrows the enum to sections this person actually has, so a
      # feature that's switched off isn't even nameable — the model can't ask
      # for chores and then have to explain the empty answer.
      def self.schema(user: nil, briefing: false)
        offered = SECTIONS - withheld(user, briefing: briefing)
        {
          type:        :function,
          name:        NAME,
          description: DESCRIPTION.strip.gsub(/\s*\n\s*\n\s*/, " ").gsub(/\s+/, " "),
          strict:      true,
          parameters:  {
            type:                 :object,
            properties:           {
              sections: {
                type:        [:array, :null],
                items:       { type: :string, enum: offered },
                description: "Which sections to fetch. Null or empty returns everything, " \
                             "which is only worth it for a full day orientation.",
              },
              list:     {
                type:        [:string, :null],
                description: "A list's name, to get its items with `lists`",
              },
            },
            required:             [:sections, :list],
            additionalProperties: false,
          },
        }
      end

      # `seeded` is a turn nobody typed: a reminder or a spell set it off with
      # one job to do. It gets the briefing's cut of the reminders, since a
      # standing nudge in front of it reads as something to answer too.
      #
      # `leave_out` names sections this one turn doesn't get at all
      # (Familiar::ReminderFirer::ONLY_IF_ASKED).
      def initialize(user, conversation, briefing: false, seeded: false, leave_out: [])
        @user         = user
        @conversation = conversation
        @briefing     = briefing
        @seeded       = seeded
        @leave_out    = leave_out
        @served       = {}
      end

      # What the model was actually SHOWN, after every filter above. Kept so a
      # pre-send repair can check the reply against it without running the whole
      # context a second time - see Familiar::Oracle::Turn#with_leave_times. Merged
      # across calls because a turn may ask for two different slices.
      attr_reader :served

      # Returns the JSON string handed back as the function_call_output.
      def call(args)
        payload = filtered(named_sections(args).presence && requested_sections(args))
        payload = with_list_items(payload, list_name(args))
        @served = @served.merge(payload)
        JSON.generate(payload)
      rescue StandardError => e
        Familiar::Errors.report(
          section:   "oracle.context_talent",
          exception: e,
          user:      @user,
          extra:     { conversation_id: @conversation.id },
        )
        JSON.generate({ error: "context lookup failed" })
      end

      # The payload after every filter, as a Hash. `sections` nil means
      # everything this turn is allowed.
      #
      # Public because the BRIEFING SEED is built from it too: what the seed
      # says the day contains and what the model can look up have to be the same
      # answer, and re-deriving one of them from raw Context would mean the
      # filters here (passed items, ritual reminders, another day's reminders,
      # a partner's uninvolved items, an empty chore list) silently applying to
      # only one of the two. See Familiar::TodayBriefing.day_facts.
      def filtered(sections=nil)
        # "Asked for nothing" and "asked only for things this turn can't have"
        # are different, and collapsing them answered a refused request with the
        # entire context: a briefing that asked for chores_all got every section
        # there is, which is the opposite of withholding one.
        payload = sections.nil? ? context : context.slice(*sections)
        # Applied to the everything path too, which is the one a briefing takes.
        payload = payload.except(*self.class.withheld(@user, briefing: @briefing), *@leave_out)
        payload = without_other_days(without_routine_reminders(payload))
        payload = without_settled_items(without_uninvolved_partner_items(without_own_reminder(payload)))
        without_empty_chores(payload)
      end

      private

      # A briefing must not list the reminder that CAUSED it.
      #
      # Familiar::TodaySchedule's row is an ordinary recurring reminder on purpose,
      # so it sits in `upcoming_reminders` where Familiar can answer "when's the
      # next one due" — and it rolls forward to tomorrow the instant it fires,
      # which drops it right back inside the 48-hour window while the briefing
      # it just triggered is being written, so a briefing closes with "there's
      # one reminder in play already: Today briefing." Every companion carries
      # the row.
      #
      # A whole-section withhold would be wrong — half of somebody's day lives
      # in reminders — so this takes the one row, and only on a briefing turn.
      # Everywhere else it stays, marked `own_briefing`, because "move my morning
      # briefing to nine" needs the id, and removing the row on an ordinary turn
      # would only trade one wrong answer for another.
      def without_own_reminder(payload)
        return payload unless @briefing
        return payload unless payload[:upcoming_reminders].is_a?(Array)

        payload.merge(upcoming_reminders: payload[:upcoming_reminders].reject { |r| r[:own_briefing] })
      rescue StandardError => e
        Familiar::Errors.report(section: "oracle.context_talent.own_reminder", exception: e, user: @user)
        payload
      end

      # The standing daily nudges, on a briefing or seeded turn only.
      #
      # Every-day reminders fill a briefing with text that carries nothing: a
      # reminder that goes off every single day is the shape of an
      # ordinary week, not news about this particular one — the same thing
      # `notable?` has always said about an agenda item, and the briefing
      # prompt has said out loud since it was written: "Everything that repeats
      # on an ordinary daily or weekday rhythm has already been taken out,
      # because I know my own standing schedule and hearing it read back is
      # what makes a briefing worthless." That was only ever true of the
      # calendar half. `upcoming_reminders` is the other half of the same day
      # and the filter had never been applied to it, so two Do Dishes and a
      # nightly bin nudge came back every morning.
      #
      # Same answer as the partner filter and the passed items below: what the
      # model can't see, it can't read out. The prompt asking for it in prose
      # has lost repeatedly on all three of those.
      #
      # Only `daily` and `every weekday` go (Familiar::Context::ROUTINE_CADENCES).
      # A weekly or monthly one is exactly the thing somebody doesn't have top
      # of mind, which is what makes it worth a line.
      def without_routine_reminders(payload)
        return payload unless @briefing || @seeded
        return payload unless payload[:upcoming_reminders].is_a?(Array)

        kept = payload[:upcoming_reminders].reject { |r|
          Familiar::Context::ROUTINE_CADENCES.include?(r[:cadence])
        }
        payload.merge(upcoming_reminders: kept)
      rescue StandardError => e
        Familiar::Errors.report(section: "oracle.context_talent.routine_reminders", exception: e, user: @user)
        payload
      end

      # Reminders belonging to another day, on a briefing or seeded turn only.
      #
      # `upcoming_reminders` runs a 48-hour window and stamps each row "%a %-I:%M
      # %p" - so tomorrow's arrives as "Fri 10:00 AM" and there is nothing in it
      # that says tomorrow except a weekday name three words from a clock time.
      # So a briefing opens with "your propagation check is back around again,
      # and it's due at 10 AM" for a multi-day cadence that is not due that day
      # at all - no message goes out, and the row itself was right all along.
      #
      # `without_routine_reminders` above drops daily and weekday cadences, which
      # is why the three 9 AM nudges were correctly absent that morning; a
      # four-day rhythm isn't routine and sailed through carrying tomorrow.
      #
      # Same answer as every other cut here: what the model can't see, it can't
      # read out. Briefing only - "what have I got coming up" is a question about
      # the window, and everywhere else keeps all 48 hours.
      def without_other_days(payload)
        return payload unless @briefing || @seeded
        return payload unless payload[:upcoming_reminders].is_a?(Array)

        payload.merge(upcoming_reminders: payload[:upcoming_reminders].reject { |r| r[:not_today] })
      rescue StandardError => e
        Familiar::Errors.report(section: "oracle.context_talent.other_days", exception: e, user: @user)
        payload
      end

      # A partner's calendar is not the briefing, and on a briefing turn the
      # ones with no bearing on the day stop being shown at all.
      #
      # `today_briefing.rb` spends three paragraphs on this - NEVER the
      # briefing, default to leaving them out, a briefing that names one while
      # leaving out one of MINE is wrong - and briefings still open "the
      # calendar's busy around you", name five of the partner's items, and leave
      # the reader's own out. Same
      # answer as the chore roster and as `leave_by`: what the model can't see,
      # it can't read out.
      #
      # An overlap with something of theirs is what "an effect on my day" means
      # in data, so it is still what decides WHICH of a partner's items survive.
      # But the marker comes OFF the ones that do - two different people doing
      # two different things at the same hour is not a clash, and a tag naming
      # what it runs into is an invitation to write one, and a partner's item
      # gets read out as the reader's own. A partner's item is background, and
      # background has nothing to compare itself to.
      #
      # Briefing only. Ask "does her yoga run into my retro?" on an ordinary
      # turn and `collides_with` is right there naming the item, because that
      # time the comparison is the question - and asking what a partner has on
      # still returns all of it, because that time you asked.
      def without_uninvolved_partner_items(payload)
        return payload unless @briefing

        out = payload.dup
        PARTNER_FILTERED.each { |key|
          next unless out[key].is_a?(Array)

          out[key] = out[key].reject { |i| i[:mine] == false }
        }
        PARTNER_UNTAGGED.each { |key|
          next unless out[key].is_a?(Array)

          out[key] = out[key].map { |i| i[:mine] == false ? i.except(:collides_with) : i }
        }
        out
      rescue StandardError => e
        Familiar::Errors.report(section: "oracle.context_talent.partner_items", exception: e, user: @user)
        payload
      end

      # An EMPTY `chores_due_today`, on a briefing turn only.
      #
      # That list is the exceptions - the ones stamped for today and the ones
      # flagged well above their usual value - and the daily rotation is
      # deliberately not in it. Empty means "nothing unusual", never "nothing to
      # do", and the seed says so twice, in bold: "It is NOT everything they
      # have to do today, and you must never say it is... If the list is empty,
      # default to leaving the subject out entirely: no count, no note that
      # nothing is sitting there, no reassurance that it's quiet."
      #
      # Otherwise a briefing says "Nothing's due today, so your morning looks
      # pretty open for now" on a day the household logs three chore
      # completions. Familiar::Oracle::Turn#without_empty_chore_note is the repair for that
      # sentence and could not see this one: it requires the sentence to NAME
      # chores, and this one named nothing. Widening that regex is chasing
      # phrasings; a list the model never receives is one it cannot describe,
      # which is the answer every other filter in this file reached.
      def without_empty_chores(payload)
        return payload unless @briefing
        return payload unless payload[:chores_due_today].is_a?(Array)
        return payload if payload[:chores_due_today].any?

        payload.except(:chores_due_today)
      rescue StandardError => e
        Familiar::Errors.report(section: "oracle.context_talent.empty_chores", exception: e, user: @user)
        payload
      end

      # Things that have already finished, on a briefing turn only.
      #
      # A briefing looks FORWARD. Both of these are named in `today_briefing.rb`
      # as the thing not to do - passed items "not as a summary, not as a count,
      # not as a passing note that the morning one already went", and a
      # switched-off reminder sitting in context "so you can ANSWER about them
      # when asked, and for no other reason" - and prose has now lost three
      # times across three companions in two days: briefings opening with "Yoga
      # already passed", and volunteering that a reminder cancelled six days
      # earlier "is not coming at you today". Same answer as the partner
      # filter above and as `leave_by`: what the model can't see, it can't read
      # out. Nobody is asking a question on a briefing turn, so nothing is lost.
      #
      # One thing deliberately STAYS: a `cancelled` agenda item, which the
      # prompt wants raised - a standing thing not happening today is real news.
      #
      # `already_rang` was the other one, kept because its absence costs: a
      # reminder that rang at 7pm gets announced the next morning as "set for
      # this evening", read off the thread and re-dated a day forward, with
      # nothing in context to argue. That row still does that job on every other turn, which is where
      # the question actually gets asked.
      #
      # On a briefing turn it does the opposite: a briefing OPENS on "Whisper
      # nap sound just went off" for a one-off that fired twenty hours earlier,
      # and then names nothing still ahead, on a morning whose one real item
      # another companion found in the identical context. On a quiet day the
      # model reaches for whatever is in front of it, and a rung reminder is the
      # only row in that list shaped like an event. Holding 3255 shut here is
      # the seed's own rule against inventing - "EVERY item you name has to be
      # one that is actually in the lists above... If it isn't in front of you,
      # it isn't happening" - which is the class of rule this model keeps.
      def without_settled_items(payload)
        return payload unless @briefing

        out = payload.dup
        out[:today_notable] = out[:today_notable].reject { |i| i[:passed] } if out[:today_notable].is_a?(Array)
        if out[:upcoming_reminders].is_a?(Array)
          out[:upcoming_reminders] = out[:upcoming_reminders].reject { |r|
            %i[off already_rang].include?(r[:status].to_s.to_sym)
          }
        end
        out
      rescue StandardError => e
        Familiar::Errors.report(section: "oracle.context_talent.settled_items", exception: e, user: @user)
        payload
      end

      # Memoized per turn: Familiar::Context.build runs a lot of queries, and a
      # model that calls get_context twice in one turn must not pay for it
      # twice (or see two different snapshots mid-turn).
      def context
        @context ||= Familiar::Context.build(@user, @conversation)
      end

      ARCANA_SECTIONS = %i[attuned_spells sigils].freeze

      # Whatever the model actually named, before any filtering.
      def named_sections(args)
        raw = args.is_a?(Hash) ? (args["sections"] || args[:sections]) : nil
        Array(raw).map { |s| s.to_s.to_sym }
      end

      def list_name(args)
        args.is_a?(Hash) ? (args["list"] || args[:list]).to_s.strip : ""
      end

      # Items ride on the one list named, never on all of them: every list's
      # items on every turn would dwarf the rest of the section.
      def with_list_items(payload, name)
        return payload if name.empty? || !payload.key?(:lists) || !@user.respond_to?(:list_by_name)

        list = @user.list_by_name(name)
        return payload if list.nil?

        items = list.list_items.includes(:section).map { |item|
          { name: item.name, section: item.section&.name }
        }
        rows = payload[:lists][:items].map { |entry|
          entry[:id] == list.id ? entry.merge(items: items) : entry
        }
        payload.merge(lists: payload[:lists].merge(items: rows))
      end

      def requested_sections(args)
        sections = named_sections(args)
        sections |= [:lists] if list_name(args).present?
        sections |= BRIEFING_ALWAYS if @briefing
        sections &= (SECTIONS - self.class.withheld(@user, briefing: @briefing))
        # Whether a spell is attuned or a sigil is OUR filing system,
        # not something the person's request tells you. Asked to "turn the fan to
        # low", the model looked in attuned_spells, found only "Fan High", and said
        # it couldn't - while "Great Fan" (off/low/mid/high) sat in sigils
        # the whole time. Asking for either now returns both, because the model
        # has no way to know which shelf a capability was put on.
        sections |= ARCANA_SECTIONS if sections.intersect?(ARCANA_SECTIONS)
        sections
      end
    end
  end
end

module Familiar
  # The familiar's countdown timers. Thin wrapper over the app's existing Timer stack
  # (server-authoritative firing via Sidekiq, push on expiry, MonitorChannel
  # broadcasts) so Familiar timers are precise across close/reopen/force-quit for
  # free. The ONLY Familiar-specific piece is isolation: every Familiar timer lives on
  # a hidden per-user "Familiar" TimerPage, so the hero shows only these and they
  # never clutter the person's regular timer board.
  module Timers
    module_function

    # Underscores never survive a page name turned into a slug, so this can't
    # collide with a page the person makes - "familiar" stays theirs to use.
    PAGE_SLUG = "__familiar".freeze
    # Finished timers are archived once they're this old. Nothing shows them,
    # and a rotation or cycle reading back the one that just ended is done
    # with it well inside this.
    FINISHED_KEPT_FOR = 1.day
    PAGE_NAME = "Familiar".freeze
    MAX_SECONDS = 24 * 60 * 60

    # A WAIT is the familiar holding the middle of a sequence the person asked for -
    # "play the nap sound in 5 minutes" - rather than a countdown they set and
    # are watching. The chip still shows, because it is the only sign the delay
    # is real, but nothing rings and there is nothing to dismiss.
    #
    # Otherwise the wait behind a sound goes off like a kitchen timer, blares,
    # and sits there until it is tapped away - when nothing was being asked at
    # all and the sound was already playing.
    #
    # Written when the queue is actually attached (Familiar::ProposalBuilder
    # .hold_for_timer!) rather than off the model's `then_continue`, so the flag
    # can never be on a timer with nothing behind it.
    WAIT = "wait".freeze

    # A timer that starts LATER - "at 12:30, start a 2 hour timer". What runs
    # until then is a wait chip counting down to the start, so the window shows
    # it's coming and it can be swiped away, and it never rings. This key holds
    # the timer it becomes: `seconds`, `label`, and `at`, the moment it starts.
    STARTS = "starts".freeze

    # Where a timer shows besides the chat, which shows all of them: the hearth it
    # was named for or started from (a hearth button runs in that hearth's thread),
    # and any hearth watching one of its groups. A hearth shows its owner's timers
    # and, once shared, the household's too. An "All" hearth with its timers on
    # shows every one of them, placed or not.
    HEARTH = "hearth_id".freeze
    GROUPS = "hearth_groups".freeze

    # Kept on a timer started from a wall screen (see start_from_screen!): the
    # press's own id, so a press sent twice makes one timer; the device that
    # started it, which acts for it when it ends; and a temperature to show.
    CLIENT_ID = "client_id".freeze
    ACTING = "acting_device".freeze
    TEMPERATURE = "temperature".freeze
    # Who started a timer for someone else, so they can still pause or cancel it.
    STARTED_BY = "started_by".freeze

    # ---- the fast path -------------------------------------------------------
    #
    # "5m" and "5m pasta" are unambiguous enough to serve from Rails without
    # waking the model. Going through a turn costs several seconds, which is
    # invisible on a 20-minute timer and most of the countdown on a 10-second
    # one, and it's several seconds during which the model may decide not to call
    # the talent at all. The agent keeps its own set_timer for everything shaped
    # less plainly than this.

    UNIT_SECONDS = {
      3600 => %w[h hr hrs hour hours],
      60   => %w[m min mins minute minutes],
      1    => %w[s sec secs second seconds],
    }.flat_map { |secs, names| names.map { |name| [name, secs] } }.to_h.freeze

    # Longest unit first so "minutes" wins over "min", and a not-a-letter
    # lookahead rather than \b: there is no word boundary between the "h" and the
    # "3" of "1h30m", so \b refused to match a compound duration at all.
    CHUNK_RX = /\A(\d{1,4})\s*(#{Regexp.union(UNIT_SECONDS.keys.sort_by { |u| -u.length })})(?![a-z])/i
    # "timer for 5m", "set a timer 90s" — saying the word makes it explicit, so
    # the label is trusted without further sniffing.
    LEAD_RX  = /\A(?:(?:set|start)\s+)?(?:an?\s+)?timer\s+(?:for\s+)?/i
    TRAIL_RX = /\s+timer\z/i

    # Words that mean the person is REPORTING a duration rather than asking for
    # one. "20 minutes of stretching" and "5 min walk done" both lead with a
    # duration and are chore completions; turning either into a countdown would
    # swallow a log the person cares about. Only consulted when they didn't say
    # "timer" outright.
    REPORT_RX = /\b(?:of|done|did|finished|ago|already|left|remaining|so far|total)\b/i

    # Words that mean they're ASKING the companion for something, which is a
    # sentence rather than a label. "2 hours early please Suki" parsed as a
    # two-hour countdown named "early please Suki" - it cleared every check
    # because the leftover happened to be exactly three words. Nobody names a
    # timer this way; a real one is "5m pasta". Same gate as REPORT_RX: only
    # consulted when they didn't say "timer" outright.
    ASK_RX = /\b(?:please|remind|remember|nudge|wake|tell|let me know)\b/i

    # A clock time after the duration says WHEN it starts - "2h at 12:30" - and
    # read as a label it would start a two-hour timer called "at 12:30" now.
    # Checked whether or not they said "timer".
    WHEN_RX = /\b(?:at|from|starting|tomorrow|tonight)\b|\d:\d\d|\b\d{1,2}\s*(?:am|pm)\b/i

    # The familiar having just asked something. Not only "?" - Suki's persona makes her
    # terminate almost everything in "!", so a question from her frequently
    # carries no question mark at all. A sentence OPENING with an interrogative
    # is the half that survives that.
    QUESTION_RX = /\?|(?:\A|[.!?]\s+)(?:how|what|when|which|who|where|why|do you|are you|would you|want|should i|shall i)\b/i

    # Inbound kinds that are the familiar talking, as opposed to a receipt chip or a
    # card. Mirrors Familiar::Oracle::History::PROSE_KINDS.
    PROSE_KINDS = %w[familiar familiar_reply].freeze

    # Above this, a leading duration is far likelier to be narration ("8 hours
    # sleep") than a countdown request, so it goes to the model instead.
    FAST_PATH_MAX_SECONDS = 3 * 60 * 60
    FAST_PATH_MAX_LENGTH  = 60
    FAST_PATH_MAX_LABEL_WORDS = 3

    # Returns { seconds:, label: } when the message is plainly a timer request,
    # otherwise nil so the caller falls through to a normal Familiar turn.
    #
    # `conversation` is what the message is landing in, and it's optional only
    # because the parse is also exercised on bare strings. Pass it: without it
    # this reads a message with no idea what it's replying to, which is how
    # "2 hours early please Suki" - an answer to "how early do you want the
    # nudge?" - became a countdown and left the question unanswered.
    def parse_request(body, conversation: nil)
      text = body.to_s.strip
      return nil if text.empty? || text.length > FAST_PATH_MAX_LENGTH || text.include?("?")

      explicit = false
      if text.sub!(LEAD_RX, "")
        explicit = true
      end
      explicit = true if text.sub!(TRAIL_RX, "")

      seconds = 0
      while (match = text.match(CHUNK_RX))
        seconds += match[1].to_i * UNIT_SECONDS.fetch(match[2].downcase)
        text = match.post_match.strip
      end
      return nil if seconds < 1 || seconds > FAST_PATH_MAX_SECONDS

      # A "timer" sitting between the duration and the label is the word for the
      # THING, not a name for it: "10m timer for pasta" is a pasta timer, and
      # calling it "timer for pasta" would be daft. The "for" and the article
      # that usually trail it go the same way, so "5m timer for the pasta" comes
      # out as plain "pasta" rather than blowing the label-length check.
      explicit = true if text.sub!(/\Atimer\b/i, "")
      label = text.strip.sub(/\Afor\b/i, "").strip.sub(/\A(?:the|an?)\b/i, "").strip

      return nil if label.split.length > FAST_PATH_MAX_LABEL_WORDS
      return nil if label.match?(WHEN_RX)
      # A bare "5m walk done" reads as a report; "5m timer walk" does not.
      return nil if !explicit && label.present? && label.match?(REPORT_RX)
      return nil if !explicit && label.present? && label.match?(ASK_RX)
      # An answer to a question the familiar just asked is a reply, not a request, and
      # the fast path answers nothing - it posts a chip and returns, so the
      # question is left hanging and they have to say it twice. Saying "timer"
      # outright still wins, since that's unambiguous whatever came before it.
      return nil if !explicit && replying_to_a_question?(conversation)

      # Politeness, not a name. Only reachable on an explicit request ("timer
      # for 5m please"), since ASK_RX has already turned everything else away.
      label = label.sub(/\Aplease\b/i, "").sub(/\bplease\z/i, "").strip

      { seconds: seconds, label: label.presence }
    end

    # Did the familiar's last turn end on a question? Reads the newest message in the
    # thread, which at intake is still the familiar's reply - the person's message is
    # posted only once the fast path has declined it.
    def replying_to_a_question?(conversation)
      return false if conversation.nil?

      last = conversation.messages.order(:created_at).last
      return false if last.nil? || last.direction != "inbound"

      meta = last.metadata.is_a?(Hash) ? last.metadata : {}
      return false unless PROSE_KINDS.include?(meta["kind"].to_s)
      # A card is not a question anybody types an answer to - it is answered by
      # tapping it, and it holds its own decision. `"Who did: Puppy Down?"` is a
      # record-link `ask_who` card: right `kind`, and a question mark in the
      # label. It had been submitted 51 minutes earlier and was still the newest
      # message in the thread, so a plain `12m` went the long way round - four
      # model calls, 9.6 cents and 12.7 seconds against 88ms, for the same timer
      # the same words had set on the fast path an hour before.
      return false if meta["source"] == "form"

      last.body.to_s.match?(QUESTION_RX)
    rescue StandardError
      false
    end

    # Create the timer AND post the same activity chip the talent path posts, so a
    # fast-path timer is indistinguishable from one the model set. Returns the
    # chip, or nil if the timer couldn't be started.
    def quick_set!(user, conversation, seconds:, label: nil)
      timer = create!(user: user, seconds: seconds, label: label, conversation: conversation)
      name  = conversation.familiar_name
      text  = "#{name} set a #{humanize_seconds(seconds)} timer#{" for #{label}" if label.present?} ⏲"

      chip = conversation.messages.create!(
        user:         user,
        direction:    :inbound,
        state:        :delivered,
        body:         text,
        metadata:     {
          "kind"        => "familiar_activity",
          "talent_name" => "set_timer",
          "ok"          => true,
          "source"      => "fast_path",
          "payload"     => { "seconds" => seconds, "label" => label.to_s },
          "timer_id"    => timer.id,
        },
        delivered_at: Time.current,
      )
      broadcast_chip(user, chip)
      chip
    rescue StandardError => e
      Familiar::Errors.report(section: "timers.quick_set", exception: e, user: user)
      nil
    end

    def page_for(user)
      user.timer_pages.find_or_create_by!(slug: PAGE_SLUG) do |page|
        page.name = PAGE_NAME
        page.meta = { "familiar" => true }
      end
    end

    # Create + start a countdown. Broadcasts :created so the hero picks it up
    # live (the model only broadcasts on fire/confirm/chain on its own).
    # `anchor:` is WHERE THE CLOCK STARTS, and the default is now.
    #
    # `:message` measures from the message that asked, so a turn taking four
    # seconds doesn't quietly shave four seconds off a "3 minute" timer. That is
    # only true when the timer is being created BECAUSE of that message. Anything
    # started later by the app — a break when a work block ends, the next block
    # when they tap, a lookout firing — has no such relationship, and reaching for
    # the last thing they typed puts the start time wherever that happened to be.
    #
    # Prod timer 93: a 15-minute break created at 18:53:47 with `started_at`
    # 18:38:46, the moment they'd typed "Let's do 15/15" a quarter of an hour
    # earlier. It was over before it existed. That one bug showed up as three —
    # no break counting down, a chip stuck flashing in the corner, and the
    # familiar saying it had started something that wasn't there.
    #
    # Note the fix is WHICH moment, not a floor on how far back it can reach.
    # A `:message` timer landing already spent is deliberate and documented: a
    # "5 minute timer" ends five minutes after it was asked for, and trimming
    # that would make every timer end at a slightly different offset than the
    # one requested.
    # `place` is where it shows (see `placement`); left out, a timer started
    # from a hearth lands on that hearth.
    def create!(user:, seconds:, label: nil, conversation: nil, metadata: {}, anchor: :now, place: nil)
      secs  = seconds.to_i.clamp(1, MAX_SECONDS)
      clean = label.to_s.strip.first(60)
      page  = page_for(user)
      meta  = metadata.to_h.merge((place.presence || placement(conversation)).to_h.slice(HEARTH, GROUPS))
      timer = nil

      # Create + start ATOMICALLY. Timer#start! schedules the Sidekiq fire inside
      # its own transaction, so if the job backend is unreachable the start rolls
      # back — and this outer transaction rolls back the row with it. Without this
      # a failed start leaves a dead countdown (no end_at, no scheduled fire) that
      # renders a chip which never ticks OR fires; better to fail loudly so the
      # talent reports "couldn't set that" than to show a zombie.
      ActiveRecord::Base.transaction do
        timer = user.timers.create!(
          kind:        :countdown,
          duration_ms: secs * 1000,
          name:        clean,
          timer_page:  page,
          metadata:    meta,
        )
        timer.start!(at: anchor_time(conversation, anchor))
        raise ActiveRecord::Rollback unless timer.running?
      end

      raise "timer failed to start (fire scheduling unavailable?)" unless timer&.persisted? && timer.running?

      timer.broadcast(reason: :created)
      archive_finished!(page)
      timer
    end

    # A timer started by a tap on a wall screen - a Kitchen tile, a Hearth -
    # which may have been queued there while it had no connection.
    #   for_user   a household member it's for; nil is the presser
    #   started_at when the tap happened, so a late one ends when it would have
    #   client_id  the tap's own id: sent again, it answers the timer it made
    #   hearth_id  the Hearth it was started on, which shows it
    #   device     the screen that started it, which acts for it when it ends
    # Returns nil when `for_user` isn't in the presser's household.
    def start_from_screen!(
      presser,
      seconds:,
      label: nil,
      for_user: nil,
      started_at: nil,
      client_id: nil,
      hearth_id: nil,
      device: nil,
      temperature: nil)
      owner = for_user || presser
      return nil unless owner == presser || presser.chore_household_user_ids.include?(owner.id)

      if client_id.present?
        made = owner.timers.find_by("timers.metadata->>? = ?", CLIENT_ID, client_id.to_s)
        return made if made
      end

      hearth = Conversation.accessible_hearths_for(presser).find_by(id: hearth_id) if hearth_id.present?
      meta = {
        CLIENT_ID   => client_id.presence,
        ACTING      => device.presence,
        TEMPERATURE => temperature.to_s.strip.first(16).presence,
        STARTED_BY  => (presser.id unless owner == presser),
      }.compact
      create!(
        user:     owner,
        seconds:  seconds,
        label:    label,
        metadata: meta,
        anchor:   started_at && started_at <= Time.current ? started_at : :now,
        place:    (placement(nil, hearth_id: hearth.id) if hearth),
      )
    end

    # Put a timer on the clock to START at `starts_at`. Returns the wait chip
    # holding it; `start_scheduled!` swaps it for the real timer when it fires.
    def schedule!(user:, starts_at:, seconds:, label: nil, conversation: nil, place: nil)
      clean = label.to_s.strip.first(60).presence
      start = { "seconds" => seconds.to_i, "label" => clean, "at" => starts_at.iso8601 }.compact
      create!(
        user:         user,
        seconds:      (starts_at - Time.current).ceil,
        label:        "#{clean || "#{humanize_seconds(seconds)} timer"} starts",
        conversation: conversation,
        metadata:     { WAIT => true, STARTS => start },
        place:        place,
      )
    end

    def scheduled(timer)
      start = timer&.metadata.to_h[STARTS]
      start.is_a?(Hash) ? start : nil
    end

    # The wait is up: it goes, and the timer it was holding starts counting
    # from the moment it was set for rather than from when the fire landed,
    # which is a few seconds later.
    #
    # Anything chained onto it was waiting for the timer to END, not to start,
    # so it moves across to the real one rather than being dropped with the
    # chip.
    def start_scheduled!(timer)
      start = scheduled(timer)
      stop!(timer, released: true)
      at = Time.zone.parse(start["at"].to_s)
      fresh = create!(
        user:    timer.user,
        seconds: start["seconds"],
        label:   start["label"],
        anchor:  at && at <= Time.current ? at : :now,
        place:   timer.metadata.to_h.slice(HEARTH, GROUPS),
      )
      Familiar::ProposalBuilder.move_gates!(timer, fresh)
      fresh
    end

    # Familiar timers that ended and were acknowledged keep their row, since
    # confirm! doesn't archive. Swept here, on the way to making the next one.
    def archive_finished!(page)
      finished = page.timers.live.where(started_at: nil, paused_at: nil)
      finished.where(updated_at: ...FINISHED_KEPT_FOR.ago).update_all(archived_at: Time.current) # rubocop:disable Rails/SkipsModelValidations
    end

    # Familiar timers the hero should actually SHOW on hydrate: only ones that are
    # counting, paused, or ringing (fired-but-unacknowledged). Deliberately
    # excludes confirmed / reset / never-started rows — `live` (archived_at nil)
    # alone would resurrect every finished timer on each refresh, since
    # confirm!/reset! don't archive. A started countdown keeps started_at set
    # through firing; confirm! clears it, so "started_at OR paused_at present"
    # is exactly the still-relevant set.
    def live_for(user)
      page = user.timer_pages.find_by(slug: PAGE_SLUG)
      return Timer.none if page.nil?

      user.timers.live
        .where(timer_page_id: page.id, kind: :countdown)
        .where("started_at IS NOT NULL OR paused_at IS NOT NULL")
        .ordered
    end

    # The live timers one hearth shows: those attached to it or to one of the
    # groups it watches, from its owner and, when it's shared, the household.
    # An "All" hearth shows all of theirs.
    def live_for_hearth(hearth)
      owners = hearth.shared? ? hearth.user.chore_household_user_ids : [hearth.user_id]
      pages  = TimerPage.where(user_id: owners, slug: PAGE_SLUG).select(:id)
      tags   = hearth.chore_tags.map(&:downcase)
      scope  = Timer.live.where(user_id: owners, timer_page_id: pages, kind: :countdown)
      scope  = scope.where("started_at IS NOT NULL OR paused_at IS NOT NULL")
      return scope.ordered if hearth.shows_every_timer?

      scope.where(
        "timers.metadata->>:hearth = :id OR EXISTS (" \
        "SELECT 1 FROM jsonb_array_elements_text(COALESCE(timers.metadata->:groups, '[]'::jsonb)) g " \
        "WHERE LOWER(g) IN (:tags))",
        hearth: HEARTH, groups: GROUPS, id: hearth.id.to_s, tags: tags.presence || [""],
      ).ordered
    end

    # Where a new timer shows: the hearth it was named for, else the hearth it was
    # started from, plus any groups. Empty when it's for the chat alone.
    def placement(conversation, hearth_id: nil, groups: nil)
      hearth = hearth_id.present? ? hearth_id.to_i : (conversation.id if conversation&.hearth?)
      tags = GroupTaggable.normalize(groups)
      { HEARTH => hearth, GROUPS => tags.presence }.compact
    end

    def hearth_id(timer)
      timer&.metadata.to_h[HEARTH].presence&.to_i
    end

    def groups(timer)
      Array(timer&.metadata.to_h[GROUPS])
    end

    # Who hears about a change to it: its owner, and the household too once a
    # shared hearth shows it on their screens.
    def audience(timer)
      return [timer.user] unless familiar_timer?(timer.user, timer)
      return [timer.user] if timer.user.chore_household_id.nil?
      return [timer.user] unless on_household_screens?(timer)

      User.where(chore_household_id: timer.user.chore_household_id).to_a
    end

    # A household timer a viewer may pause, cancel or acknowledge: their own, or
    # one a household hearth shows, which a household member is looking at.
    def reachable(user, id)
      timer = Timer.unscope(where: :archived_at).find_by(id: id, user_id: user.chore_household_user_ids)
      return nil if timer.nil? || !familiar_timer?(timer.user, timer)
      return timer if timer.user_id == user.id
      return timer if timer.metadata.to_h[STARTED_BY].to_i == user.id

      timer if on_household_screens?(timer)
    end

    # Whether a hearth beyond its owner's own can show it: it is placed on a
    # hearth or a group, or a shared "All" hearth in the household shows every
    # timer.
    def on_household_screens?(timer)
      return true if hearth_id(timer) || groups(timer).any?

      hearths = Conversation.active.familiar.hearth.shared.where(user_id: timer.user.chore_household_user_ids)
      hearths.any?(&:shows_every_timer?)
    end

    # The hearth a spoken name points at, among the hearths this person can open:
    # the hearth's own name first, then its pet's name, then part of a hearth's
    # name. Raises a readable reason when it matches none, or when the pet named
    # sits on more than one hearth, so the talent says which hearths there are
    # instead of quietly attaching to nothing or to the wrong one.
    def find_hearth!(user, name)
      wanted = name.to_s.strip.downcase.sub(/\s+hearth\z/, "")
      hearths = Conversation.accessible_hearths_for(user).to_a
      found = (
        hearths.find { |b| b.display_name.to_s.downcase == wanted } ||
          hearths.find { |b| b.display_name.to_s.downcase.sub(/\s+hearth\z/, "") == wanted }
      )
      return found if found && wanted.present?

      labels = hearths.map { |b| ::Familiar::HearthYell.label(b) }
      if wanted.present?
        pets = ::Familiar::HearthYell.pets_named(hearths, wanted)
        return pets.first if pets.one?

        if pets.many?
          raise "more than one hearth has #{pets.first.familiar_name} — " \
                "which one: #{pets.map(&:display_name).join(", ")}"
        end

        found = hearths.find { |b| b.display_name.to_s.downcase.include?(wanted) }
        return found if found
      end

      known = labels.join(", ").presence || "none"
      raise "no hearth called \"#{name}\" — the hearths are: #{known}"
    end

    # Stop a countdown for good: kill the scheduled fire and the mid-countdown
    # callbacks, archive the row, and broadcast so the chip drops off every open
    # surface. Same three steps as a swipe-away in Familiar::TimersController, kept
    # here so the `cancel_timer` talent and the gesture can't drift apart.
    #
    # A ROTATION also has a question that may already be on screen (it rings and
    # waits for an answer, so a cancel most often arrives with the card up).
    # Taking the countdown away and leaving the card is a loop somebody thinks
    # they switched off, still offering to go round again. Every path that ends
    # a countdown for good goes through here, so it is the only place that
    # closes both - the swipe, `cancel_timer`, and the talent alike.
    #
    # Anything still riding it never will, and that gets said too. `released`
    # is the one path that stops a timer AFTER it has gone off - a wait clearing
    # its own chip - where the queue is about to run rather than be dropped.
    # `keep_question` leaves a rotation's card open: the chip was dismissed,
    # which says nothing about whether the laundry was rotated.
    def stop!(timer, released: false, keep_question: false)
      timer.cancel_fire!
      timer.cancel_countdown_callbacks!
      timer.update!(archived_at: Time.current)
      timer.broadcast(reason: :archived)
      Familiar::RotationTimer.abandoned!(timer) unless keep_question
      Familiar::ProposalBuilder.abandon_after_stop!(timer) unless released
      timer
    end

    # Is this timer one of Familiar's? Used to gate broadcast handling on the
    # client and to scope controller actions to the familiar's own timers.
    def familiar_timer?(user, timer)
      page = user.timer_pages.find_by(slug: PAGE_SLUG)
      page.present? && timer.timer_page_id == page.id
    end

    # Is this a wait rather than a countdown they set? Read straight off the
    # row, the same way Familiar::Alarms reads its own flag, so the serializer can
    # answer it with nothing to look up.
    def wait?(timer)
      return false if timer.nil?

      timer.metadata.to_h[WAIT].present?
    end

    # Broadcast, because the client rings off `end_at` rather than the server's
    # fire (which lands seconds later) - so an open window has to know the chip
    # is a wait BEFORE the countdown reaches zero, not when it goes off.
    def mark_wait!(timer)
      return nil if timer.nil? || wait?(timer)

      timer.update!(metadata: timer.metadata.to_h.merge(WAIT => true))
      timer.broadcast(reason: :updated)
      timer
    end

    # Called by TimerFireWorker right after a countdown fires. For the familiar's own
    # timers, the familiar speaks up in the conversation (and the same delivery pushes,
    # covering the away case). No-op + self-contained error handling for anything
    # that isn't a Familiar timer, so the generic worker can call it unconditionally.
    def on_fired(timer)
      return unless timer&.countdown? && familiar_timer?(timer.user, timer)
      # Nothing to announce: the timer it was holding starts now, and its own
      # chip appearing is the whole news.
      return start_scheduled!(timer) if scheduled(timer)

      # An alarm aimed at a hearth goes off as the pet yelling there. The
      # countdown was only how the moment arrived, so it goes now rather than
      # sitting at 0:00, and anything riding it carries on.
      if Familiar::Alarms.hearth?(timer)
        gated = Familiar::ProposalBuilder.waiting_on?(timer)
        Familiar::Alarms.fired_on_hearth!(timer)
        stop!(timer, released: true)
        Familiar::ProposalBuilder.resume_after!(timer) if gated
        return
      end

      conversation = Familiar::CompanionRelay.conversation_for(timer.user)
      return if conversation.nil?

      # An ALARM is a moment arriving, not time running out — the countdown is
      # only how the noise gets made (see Familiar::Alarms). It says the thing it
      # was set for; announcing the mechanism is what "your Washer's done
      # timer's done" was.
      alarm = Familiar::Alarms.alarm?(timer)
      # Steps riding this timer's end, whether it's a wait the familiar started for
      # them or a countdown of theirs something was chained onto later.
      gated = Familiar::ProposalBuilder.waiting_on?(timer)

      # A bare "alarm" already said so, and pushed, at the moment it was asked
      # for (Familiar::Alarms.quick_ring!). The countdown under it exists only to
      # put a timer into the fired state so the client rings; it has nothing of
      # its own to announce, and announcing it anyway is a second line reading
      # "⏰ Alarm" under one reading "Byte sounded the alarm ⏰".
      if alarm && Familiar::Alarms.quick?(timer)
        Familiar::ProposalBuilder.resume_after!(timer) if gated
        return
      end

      # A block in a work/break cycle ends with a button rather than a full
      # stop, because the next block starts when they come back rather than on
      # a schedule of its own. See Familiar::TimerCycle.
      if !alarm && Familiar::TimerCycle.cycle?(timer)
        Familiar::TimerCycle.on_fired(timer, conversation)
        return
      end

      # A rotation ends with a QUESTION rather than a full stop - "did you turn
      # it over, is it finished, or drop it" - because the answer decides
      # whether there is another round. See Familiar::RotationTimer.
      if !alarm && Familiar::RotationTimer.rotation?(timer)
        Familiar::RotationTimer.on_fired(timer, conversation)
        return
      end

      # A WAIT is the familiar holding the middle of a sequence the person asked for
      # ("start the printer, wait a minute, then preheat it"), not a countdown
      # they're watching. When what it releases runs by itself, its chips are the
      # whole record and the wait says nothing. When it releases a checklist or
      # a form, nothing happens until they tap, so that one says so and pushes.
      #
      # A countdown of theirs with steps chained on is NOT a wait: it rings and
      # announces like it always would, and the steps run behind it.
      label   = timer.name.to_s.strip
      waiting = !alarm && gated && wait?(timer)
      if !waiting || Familiar::ProposalBuilder.waiting_on_them?(timer)
        Familiar::CompanionDelivery.deliver_plain(
          user:         timer.user,
          conversation: conversation,
          text:         alarm ? Familiar::Alarms.fired_text(timer) : fired_text(label, waiting: waiting),
          metadata:     { "kind" => "familiar", "source" => alarm ? "alarm" : "timer", "timer_id" => timer.id },
          push_title:   alarm ? Familiar::Alarms.fired_title(timer) : fired_title(label, waiting: waiting),
        )
      end
      return unless gated

      # There is nothing left to acknowledge, so the chip goes on its own rather
      # than parking at 0:00 waiting for a tap. Archiving first means a resume
      # that blows up can't strand it in the corner either.
      stop!(timer, released: true) if waiting
      Familiar::ProposalBuilder.resume_after!(timer)
    rescue StandardError => e
      Familiar::Errors.report(section: "timers.on_fired", exception: e, user: timer&.user)
    end

    def fired_text(label, waiting:)
      named = (" on #{label}" if label.present?)
      return "⏲ That's the wait#{named} - your next step is ready." if waiting
      return "⏲ Time's up - your #{label} timer's done!" if label.present?

      "⏲ Time's up - your timer's done!"
    end

    def fired_title(label, waiting:)
      return "Your next step is ready" if waiting

      label.present? ? "#{label} timer" : "Timer's up"
    end

    # The moment the countdown should count FROM: the most recent message the
    # person sent in this thread (the timer request itself), or the seed a Button
    # press writes when that is newer - a press sends no message, so without it
    # the countdown would start at whatever was last typed. Clamped to a recent
    # window and never the future, so a queued/replayed turn can't anchor the
    # timer hours in the past. Falls back to now when there's nothing to anchor.
    #
    # Deliberately NOT capped as a fraction of the duration. A "5 minute timer"
    # should end five minutes after you asked, full stop — trimming the back-date
    # to protect short countdowns just makes every timer end at a slightly
    # different offset than the one requested. A short timer arriving with a
    # second left is correct; the fix for it feeling instant is not spending
    # seconds in a model round trip (see FamiliarController's timer fast path).
    def anchor_time(conversation, anchor)
      return anchor if anchor.is_a?(Time)
      return Time.current unless anchor == :message
      return Time.current if conversation.nil?

      messages = conversation.messages
      sent = [
        messages.where(direction: :outbound).maximum(:created_at),
        messages.where("metadata->>'source' = 'quick_action'").maximum(:created_at),
      ].compact.max
      return Time.current if sent.nil? || sent > Time.current || sent < 1.hour.ago

      sent
    end

    def broadcast_chip(user, message)
      MonitorChannel.broadcast_to(user, {
        id:      :familiar,
        channel: :familiar,
        data:    { kind: :message, message: message.as_wire },
      })
    end

    # "5 min", "90 sec", "1 min 30 sec", "2 hr 15 min" - for receipts.
    def humanize_seconds(seconds)
      secs = seconds.to_i
      mins, rem = secs.divmod(60)
      hours, mins = mins.divmod(60)
      return "#{secs} sec" if hours.zero? && mins.zero?

      [
        ("#{hours} hr" if hours.positive?),
        ("#{mins} min" if mins.positive?),
        ("#{rem} sec" if rem.positive?),
      ].compact.join(" ")
    end
  end
end

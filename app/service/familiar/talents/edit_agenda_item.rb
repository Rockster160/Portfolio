Familiar::Talents.register(
  name:        :edit_agenda_item,
  summary:     "Change an event already on the calendar, by its name: \"move the plunge to the " \
               "14th\", \"put it on the shared calendar\", \"we want to leave at 4\", " \
               "\"arrive 10 minutes early\". search_agenda only reads - this makes the change.",
  description: <<~TXT,
    Edit an existing agenda item - change its title, time, duration, place, or
    which CALENDAR it sits on, or cancel it. Only include the fields that are
    changing. Use `cancelled=true` to cancel an event without deleting it.

    **Moving an item to another calendar is an edit, not an add.** "Move
    Costco Run to Ours", "put that on the shared calendar", "that belongs on
    Tasks" - all of them are this talent with `calendar` set. Reaching for
    add_agenda_item instead leaves the original sitting where it was and gives
    them the same thing twice.

    **Turning a to-do into something that occupies time is also an edit.**
    "Make that a 3 hour event", "that should be an event, not a task", "just
    make it a task" - `kind`, on the row that's already there. Deleting it and
    adding it back is not the answer, and neither is telling them it can't be
    done.

    **`series=true` means EVERY ONE OF THEM, and only they can ask for that.**
    Changing one date of a repeat changes that date - it becomes an exception to
    the rule and the rest carry on unchanged, exactly as it would if they
    dragged it in the app. That is almost always what "move Tuesday's dinner to
    7" means. `series=true` is for "move the dinners", "make it 7 from now on",
    "it's always been wrong" - and moving a repeat to another calendar usually
    IS the series, because otherwise next week it is back where it started, so
    say which you're doing and check if you can't tell.

    Every occurrence is editable, whatever date it falls on. There is no such
    thing as one you can only reach through the series.

    **"LEAVE at 4" IS NOT "start at 4" - use `leave_at`, never `at`.** For
    anywhere with a drive, the time they say out loud is usually the one they
    walk out of the door, and `at` is always the START. Pass `leave_at` and the
    start is worked back from the item's own drive time and how early they like
    to arrive - which is a number this app HAS and you do not. Do not compute it
    yourself, do not quote a drive time from memory, and never set the start to
    the leave time.

    "We want to leave at 4", "set it so I'm out the door by 8:30", "I need to
    leave by quarter past" - all `leave_at`. "Move it to 4", "start at 4",
    "put it at 4 o'clock" - all `at`. Never both in one call.

    If there is no drive time on the item yet, this comes back and says so -
    then ask whether they meant the start, rather than guessing.

    **"I want to arrive 10 minutes early" is `arrive_early`, NOT `leave_at`.**
    They are different things: `leave_at` is a clock time to walk out of the
    door and is worked back through the drive, while `arrive_early` is a plain
    number of minutes stored on the row - the app's own "min early" setting -
    and it needs no drive time, no address, and no arithmetic. Nothing about
    being early depends on knowing the drive, so a missing drive time is never
    a reason to leave it unset.

    **How they get there is `travel_by`.** The car is the default and the
    only choice that starts the car ahead of time and again before the drive
    home. A bike is a motorcycle, timed on the road with the same heads-ups
    before leaving and no car started; a walk is timed on foot with the same
    heads-ups; `none` takes the travel off it entirely, and `call` does too
    while marking it as a call they take from wherever they are ("that
    interview's over Zoom"), which counts it as a meeting. Changing it re-times
    and replaces everything that goes with the trip.

    **"Once she's back from X" is a LEAVE time you can work out.** Items carry
    `home_by` - the clock time that thing puts them back through their own front
    door, the drive home already added to its end. It is there on a partner's
    item too, because when she is home is a fact about THEIR day. So "I want to
    leave once she's back from <thing>" is `leave_at` set to that item's
    `home_by`, not a question to ask them. Look it up with `search_agenda` if it
    isn't in front of you; asking a person for a time the app already knows is
    the failure here.

    **"Pencil it in", "that's not for sure yet" is `tentative=true`**, which
    outlines it on the calendar as unsettled; "it's definite now", "lock that
    in" is `tentative=false`. It's for one event or one date of a repeat.

    Items on a calendar that syncs with Google change and cancel the same way,
    and the change reaches Google too. Google only holds events, so one there
    can't be turned into a task, and it stays on its own calendar.
  TXT
  feature:     :agenda,
  args:        {
    item:         { type: :string,       required: true,  description: "Fuzzy title of the item to edit" },
    hint_date:    { type: :string,       required: false, description: "YYYY-MM-DD, the date the item is on NOW, only to tell two of the same name apart. NEVER the date you are moving it to - that goes in `at`. Leave it out if you aren't sure where the item currently sits" },
    title:        { type: :string,       required: false, description: "New title" },
    at:           { type: :iso_time,     required: false, description: "New local wall-clock START, 24-hour. Moving something on today's calendar puts it AHEAD of the current time. If they said LEAVE, use `leave_at` instead" },
    leave_at:     { type: :iso_time,     required: false, description: "The time they want to LEAVE, 24-hour local. The start is worked back from the item's own drive time and arrive-early minutes. Never pass this together with `at`" },
    duration:     { type: :duration_min, required: false, description: "New duration in minutes" },
    location:     { type: :string,       required: false, description: "New place/venue" },
    arrive_early: {
      type:        :duration_min,
      required:    false,
      # Only ever a buffer somebody NAMED. Passed alongside `leave_at` it is
      # read instead of the row's own (see confirm), which is right for "leave
      # at 4 and let's be 10 minutes early" and wrong for every number invented
      # to make a clock land: asked only to leave at 4:15, this came back
      # carrying the exact buffer that keeps a start already on the row where
      # it was. `leave_at` moves the START - that is the whole
      # job - so there is never a buffer to solve for.
      description: "Minutes to be there BEFORE it starts - the app's \"min early\" setting. A plain number " \
                   "on the row; it needs no drive time. Only when they NAMED one out loud; omit it and the " \
                   "row keeps the buffer it has. Never a number worked out to make a `leave_at` come out " \
                   "right - passing `leave_at` alone already does that. Not the same as `leave_at`",
    },
    travel_by:    {
      type:        :enum,
      required:    false,
      values:      TravelBy::CHOICES,
      description: "How they get there now, only when they said it changed",
    },
    calendar:     { type: :string, required: false, description: "Move it to this calendar, by the name they used" },
    kind:         {
      type:        :enum,
      required:    false,
      values:      %i[task event],
      description: "Change WHAT IT IS. `event` occupies a span (pass `duration` too, or it takes 30 minutes); " \
                   "`task` is a to-do at a single time and drops the span entirely",
    },
    cancelled:    { type: :string,       required: false, description: "'true' to cancel" },
    tentative:    { type: :string,       required: false, description: "'true' when it might not happen or isn't settled yet, 'false' when it's now definite" },
    series:       { type: :string,       required: false, description: "'true' to change the whole repeating series rather than this one occurrence. Moving a repeating item to another calendar is almost always the series" },
  },
  confirm:     ->(payload, ctx) {
    item = ctx.resolve_agenda_item(payload[:item], hint_date: payload[:hint_date])
    raise "no agenda item matching #{payload[:item].inspect}" if item.nil?

    # A chore's entry is drawn from the chore, so a change to it is a change to
    # the chore, as it is when they make it on the calendar. A day, a name and
    # taking it off have a place there; nothing else does, and the redraw would
    # put it back while the receipt said it took.
    if item.chore_id.present?
      extra = Familiar::ChoreEntryEdit::FIXED.select { |key| payload[key].present? }
      kind = payload[:kind].present? && payload[:kind].to_s != item.kind
      if extra.any? || kind
        raise "#{item.name} is the calendar entry of the chore #{item.chore.name}, an all-day " \
              "entry that follows it: it can move to another day, be renamed, or come off " \
              "the calendar, and nothing else"
      end

      moved = ctx.resolve_calendar_time(payload[:at]) if payload[:at].present?
      day = moved&.in_time_zone(ctx.user.timezone)&.to_date
      next {
        summary:  "Edit #{item.name}?",
        resolved: {
          agenda_item_id: item.id,
          chore_id:       item.chore_id,
          chore_day:      day&.iso8601,
          was_kind:       item.kind,
          kind:           item.kind,
        },
      }
    end

    google = item.agenda.managed_externally?
    if google && payload[:kind].present? && payload[:kind].to_s != "event"
      raise "#{item.name} is on #{item.agenda.name}, which syncs with Google, and Google only " \
            "holds events - it can't become a task there"
    end

    # An invocation row fires an automation off the calendar. Converting one to a
    # task would leave the automation attached to something that no longer runs
    # it, so it's refused rather than silently reshaped.
    if payload[:kind].present? && item.invocation?
      raise "#{item.name} is an agenda invocation, not a task or an event - it can't be converted"
    end

    if google && payload[:tentative].present?
      raise "#{item.name} is on #{item.agenda.name}, which syncs with Google, so whether it's " \
            "tentative is set there"
    end

    # `series` means what a PERSON means by it: all of them, rather than the one
    # date they named. It is never forced.
    #
    # It used to be forced whenever the occurrence had no row yet, which is
    # everything past the 30-hour materialize window — so "move next month's
    # dinner to 7" could only be done by moving every dinner, and the reply
    # asked for "the single event version" of something the person could see on
    # their own calendar. That is an implementation detail of how repeats are
    # stored, and it has no business reaching them. A phantom is materialized
    # at execute the same way dragging it in the UI does.
    series = payload[:series].to_s == "true"
    # And on a ONE-OFF it is redundant rather than wrong: there is no rule, so
    # the single row already IS everything. Raising here dead-ended "I moved it
    # to 3. Can you switch that to the Ours calendar?" with nothing moved and
    # nothing the person could do about it.
    series = false if item.agenda_schedule_id.blank?
    raise "a whole series can't be tentative, only one date of it" if series && payload[:tentative].present?

    # `was_kind` is what the row IS, carried so the checklist can say "Edit
    # Task" rather than "Edit Event" on a to-do. `kind` is what it's BECOMING,
    # which is the same thing unless they asked to convert it.
    resolved = { agenda_item_id: item.id, was_kind: item.kind, kind: payload[:kind].presence || item.kind }
    resolved[:agenda_schedule_id] = item.agenda_schedule_id if series
    # Calling off a series ends it at the occurrence they named: that one and
    # every one after it go, and the ones already past stay as history.
    resolved[:cancel_from] = item.start_at if series && payload[:cancelled].to_s == "true"
    # An occurrence with no row yet, named by the pair that identifies it. The
    # row is made at EXECUTE, not here — `confirm` draws a card the person may
    # never tap, and materializing behind an unanswered question would leave a
    # detached exception on the calendar for an edit that never happened.
    resolved[:occurrence_id] = item.display_id if item.id.nil? && !series
    # Resolved HERE rather than at execute so the row shows the time that
    # actually lands. This is the call that put a shower at 4:45 AM under a
    # reply announcing 4:45 PM — see TalentContext#resolve_calendar_time.
    resolved[:at] = ctx.resolve_calendar_time(payload[:at]) if payload[:at].present?

    # A leave time is not a start time, and the difference is the drive. The
    # app knows `travel_seconds` and `arrive_early_minutes`; the model does not,
    # a guess lands minutes out. So it is worked
    # back HERE and the start is what gets written.
    #
    # Refused rather than guessed when there is no drive time on the row - a
    # virtual meeting, somewhere with no location, or an item the chain has not
    # reached yet. Silently treating a leave time as a start is exactly the
    # mistake this argument exists to stop.
    if payload[:leave_at].present?
      raise "give me either a start (`at`) or a leave time (`leave_at`), not both" if payload[:at].present?

      leave  = ctx.resolve_calendar_time(payload[:leave_at])
      # `AgendaItem#travel_seconds`, not the raw key: an item written only by
      # the legacy refresh task has minutes and no seconds, and reading the key
      # directly turned a 47-minute drive into "I don't have a drive time".
      drive  = item.travel_seconds.to_i
      # The value being SET this turn, if they set one. "Leave at 4 and let's be
      # 10 minutes early" arrives as one call, and reading the row would work
      # back through the old buffer and write a start the reply then misquotes.
      # `.presence` is safe on a nought here: 0 is `present?`, so "no need to be
      # early" survives it and only a missing argument falls through to the row.
      early  = (payload[:arrive_early].presence || item.arrive_early_minutes).to_i * 60
      # Changing how they get there in the same call makes the stored figure the
      # wrong trip, so the new one is measured instead.
      new_travel = payload[:travel_by].to_s
      if new_travel.present? && new_travel != item.travel_mode.to_s
        if new_travel.in?(%w[none call])
          raise "that takes the travel off #{item.name}, so there's no leave time to work back " \
                "from - ask whether they meant the start"
        end

        mode  = AddressBook.distance_mode(new_travel)
        drive = ctx.drive_seconds_to(item.location, at: leave, mode: mode).to_i
      end

      if drive.zero?
        raise "I don't have a drive time for #{item.name}, so I can't work back from a leave time - " \
              "ask whether they meant the start instead. If what they actually asked for was to be " \
              "there a few minutes EARLY, that's `arrive_early` and it needs no drive time"
      end

      resolved[:at]         = leave + drive + early
      resolved[:leave_from] = leave
      resolved[:drive_secs] = drive
    end
    if payload[:calendar].present?
      # resolve_writable_agenda only ever returns LOCAL calendars the person can
      # write to, so the destination needs no Google guard of its own. `strict`
      # because the loose form falls back to their default, and silently moving
      # something to a calendar nobody named is worse than refusing.
      target = ctx.resolve_writable_agenda(payload[:calendar], strict: true)
      raise "no calendar named #{payload[:calendar].inspect} that you can write to" if target.nil?

      # Everything that would still be an edit if the move came to nothing.
      rest = %i[title at leave_at duration location arrive_early travel_by kind cancelled tentative]

      # Taking an event off Google means deleting it there, and dispelling the
      # move would then put back a row whose Google event no longer exists,
      # which the next sync removes for good.
      if google && target.id != item.agenda_id
        raise "#{item.name} is on #{item.agenda.name}, which syncs with Google - I can change " \
              "or cancel it there, but I can't move it to another calendar"
      end

      if target.id != item.agenda_id
        resolved[:agenda_id]   = target.id
        resolved[:agenda_name] = target.name
        resolved[:agenda_from] = item.agenda.name
      elsif rest.none? { |key| payload[key].present? }
        # Already there. Writing the same id back is still an executed edit and
        # the receipt draws `Ours -> Ours`, so the next turn reports a move that
        # never happened - which is how one Shower was moved to the calendar it
        # was already on three times in four minutes.
        #
        # Refused only when the move WAS the request. "Put it at 3 and on Ours"
        # while it is already on Ours is a time change with a redundant clause,
        # and raising on that dead-ends the turn the way `series` used to.
        raise "#{item.name} is already on #{target.name}"
      end
    end

    { summary: "Edit #{item.name}?", resolved: resolved }
  },
  label:       ->(payload, ctx) {
    item = AgendaItem.find_by(id: payload[:agenda_item_id])
    base = item&.name || payload[:item].to_s
    diffs = []
    diffs << "title → #{payload[:title]}" if payload[:title].present?
    # BOTH times when they asked to leave at one. Naming only the start reads
    # as though their leave time was ignored, and naming only the leave time is
    # what puts "leave at 4:28" on a 4:28 start.
    if payload[:leave_from].respond_to?(:strftime) && payload[:at].respond_to?(:strftime)
      zone = ctx.user.timezone
      diffs << "leave #{Familiar::Clock.at(payload[:leave_from], zone: zone)} → " \
               "starts #{Familiar::Clock.day_at(payload[:at], zone: zone)}"
    elsif payload[:chore_day].present?
      day = Date.parse(payload[:chore_day].to_s).in_time_zone(ctx.user.timezone)
      diffs << "due → #{ctx.friendly_future(day, all_day: true)}"
    elsif payload[:at].respond_to?(:strftime)
      diffs << "time → #{Familiar::Clock.day_at(payload[:at], zone: ctx.user.timezone)}"
    end
    diffs << "duration → #{payload[:duration]}m" if payload[:duration].present?
    diffs << "@ #{payload[:location]}" if payload[:location].present?
    diffs << "arrive #{payload[:arrive_early].to_i}m early" if payload[:arrive_early].present?
    if payload[:travel_by].present?
      diffs << "travel → #{Familiar::AgendaTravelBy.phrase(payload[:travel_by]) || "by car"}"
    end
    diffs << "📅 #{payload[:agenda_from]} → #{payload[:agenda_name]}" if payload[:agenda_name].present?
    diffs << "#{payload[:was_kind]} → #{payload[:kind]}" if payload[:kind].to_s != payload[:was_kind].to_s
    diffs << (payload[:tentative] == "true" ? "tentative" : "finalized") if payload[:tentative].present?
    if payload[:cancelled] == "true" && payload[:chore_id].present?
      diffs << "off the calendar"
    elsif payload[:cancelled] == "true"
      diffs << (payload[:cancel_from].present? ? "cancel this and every one after" : "cancel")
    end
    { title: base, sub: diffs.join("\n").presence }
  },
  # Level 2, like the add: the change lands as a pre-checked row that unticks
  # back off. `before` below snapshots every field being written, so the dispel
  # restores exactly what was there.
  level:       2,
  execute:     ->(payload, ctx) {
    next Familiar::AgendaSeriesEdit.call(payload, ctx) if payload[:agenda_schedule_id].present?
    next Familiar::ChoreEntryEdit.call(payload) if payload[:chore_id].present?

    # Either an ordinary row, or one date of a repeat that hasn't been written
    # down yet. `locate_for_user` answers both and returns the REAL row if
    # something materialized this occurrence between the card going up and the
    # tap — so a double tap edits it rather than making a second exception.
    item = (
      if payload[:occurrence_id].present?
        AgendaItem.locate_for_user(payload[:occurrence_id], ctx.user, editable: true)
      else
        AgendaItem.find(payload[:agenda_item_id])
      end
    )
    raise "that occurrence isn't there any more" if item.nil?

    attrs = {}
    attrs[:name]      = payload[:title]     if payload[:title].present?
    attrs[:location]  = payload[:location]  if payload[:location].present?
    # `present?` rather than `presence`, so an explicit 0 ("no need to be
    # early") is a change and not a missing argument.
    attrs[:arrive_early_minutes] = payload[:arrive_early].to_i if payload[:arrive_early].present?
    attrs[:travel_by] = payload[:travel_by].to_s if payload[:travel_by].present?
    # Reassigning agenda_id IS the move. Dispel comes free: `before` below snapshots
    # every attr being written, so Reverter#revert_update puts it back.
    attrs[:agenda_id] = payload[:agenda_id] if payload[:agenda_id].present?
    # `at` is an ISO string at execute time (JSON round-trip) — parse it.
    new_start = payload[:at].present? ? ctx.resolve_time(payload[:at]) : nil
    attrs[:start_at] = new_start if new_start
    # What it's becoming, which is what it already is unless they asked for a
    # conversion. Every span decision below is about the TARGET kind: a to-do
    # being made into an event needs the span it has never had.
    becoming = (payload[:kind].presence || item.kind).to_s
    attrs[:kind] = becoming if becoming != item.kind

    # Only an event has a span. A task's end_at is nil and must stay nil, or the
    # row starts rendering as a time range it doesn't actually occupy.
    if becoming == "event"
      base_start = attrs[:start_at] || item.start_at
      minutes = payload[:duration].presence&.to_i
      # Moving an event's start without a new duration keeps the old length —
      # otherwise end_at stays put and a move later in the day fails the
      # end-after-start validation.
      minutes ||= ((item.end_at - item.start_at) / 60).round if new_start && item.end_at.present?
      # A task has no length to carry over, so a conversion that named none
      # takes the same 30 minutes add_agenda_item gives a new event.
      minutes ||= 30 if item.end_at.blank?
      attrs[:end_at] = base_start + minutes.minutes if minutes
    elsif item.end_at.present?
      # Becoming a to-do: the span goes, rather than lingering as a range the
      # row no longer renders.
      attrs[:end_at] = nil
    end
    attrs[:status] = payload[:tentative] == "true" ? :tentative : :confirmed if payload[:tentative].present?
    attrs[:status] = :cancelled if payload[:cancelled] == "true"
    # One date of a repeat becomes an exception to its rule — stamped, written
    # down, and the original date excluded so the rule stops drawing an
    # occurrence the row has moved off. Exactly what dragging it in the app
    # does; see AgendaOccurrence.
    was_phantom = item.phantom?
    unless attrs.empty?
      attrs  = attrs.merge(AgendaOccurrence.detach_stamps(item))
      mirror = ::GoogleCalendar::ItemMirror
      # A Google-synced row is written to Google FIRST, through the same path
      # the calendar's own edit and delete take, so a rejection raises before
      # anything local changes. A local calendar takes no lock and no mirror.
      locked = mirror.with_write_lock(item.agenda) {
        if item.agenda.managed_externally?
          if attrs[:status] == :cancelled
            mirror.remove!(item)
          else
            attrs = mirror.occurrence_attrs!(item, attrs)
          end
        end
        AgendaOccurrence.apply!(item, attrs)
      }
      raise "#{item.agenda.name} is busy syncing with Google - try again in a moment" unless locked
    end
    {
      agenda_item_id: item.id,
      updated_fields: attrs.keys,
      # For the receipt only. Nobody is told an occurrence was "created" —
      # from where they sit it was already on the calendar.
      materialized:   (true if was_phantom),
      # Carried so the receipt can say the time they actually named. Without
      # it the confirmation talks only about a start they never mentioned.
      leave_from:     payload[:leave_from],
    }
  },
  receipt:     ->(result, ctx) {
    next Familiar::AgendaSeriesEdit.receipt(result, ctx) if result[:agenda_schedule_id].present?
    next Familiar::ChoreEntryEdit.receipt(result, ctx) if result[:chore_id].present?

    item   = AgendaItem.find_by(id: result[:agenda_item_id])
    name   = item&.name || "that item"
    fields = Array(result[:updated_fields]).map(&:to_s)
    return "Cancelled #{name} ✓" if fields.include?("status") && (item.nil? || item.cancelled?)
    # On its own: beside another change, that change is the one worth naming.
    if fields.include?("status") && (fields - %w[detached_at original_start_at status]).empty?
      return "#{name} is #{item.tentative? ? "tentative" : "finalized"} ✓"
    end
    return "Moved #{name} to #{item&.agenda&.name} ✓" if fields.include?("agenda_id")
    # The conversion IS the change worth reporting, and for an event the length
    # is the half of it they'll want to see.
    if fields.include?("kind") && item
      span = ("#{((item.end_at - item.start_at) / 60).round}m" if item.event? && item.end_at)
      return ["#{name} is #{item.event? ? "an" : "a"} #{item.kind} now", span].compact.join(" - ") + " ✓"
    end
    # When being early IS the change, say the number. "Updated Eye Follow Up ✓"
    # over a 10-minute setting they had to ask for twice says nothing about
    # whether it took.
    if fields.include?("arrive_early_minutes") && fields.exclude?("start_at") && item
      early = item.arrive_early_minutes.to_i
      return "#{name} - #{early.positive? ? "arrive #{early}m early" : "no early buffer"} ✓"
    end
    # How they get there, when that is the change, so a switch to walking reads
    # back as walking rather than as an anonymous update.
    if fields.include?("travel_by") && fields.exclude?("start_at") && item
      return "#{name} - #{Familiar::AgendaTravelBy.phrase(item.travel_by) || "by car"} ✓"
    end
    # When the change IS the time, say the time. A bare "Updated Shower ✓" sat
    # under a reply claiming 4:45 PM while the row went to 4:45 AM, and nothing
    # on screen disagreed with the sentence.
    return "Updated #{name} ✓" unless fields.include?("start_at") && item&.start_at

    zone  = ctx.user.timezone
    start = Familiar::Clock.day_at(item.start_at, zone: zone)
    # They asked to LEAVE at a time, so lead with that - it is the half they
    # said and the half they act on. The start is the consequence.
    leave = (ctx.resolve_time(result[:leave_from]) if result[:leave_from].present?)
    return "#{name} - leave #{Familiar::Clock.at(leave, zone: zone)}, starts #{start} ✓" if leave

    "#{name} → #{start} ✓"
  },
)

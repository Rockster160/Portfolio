module Familiar
  # Fires a FamiliarReminder: creates the visible message in its
  # conversation, marks the reminder fired, broadcasts + notifies.
  # For `prompt` kind, also dispatches a fresh Familiar turn so the model
  # composes a contextual reply at fire-time (uses the same hidden-seed
  # pattern as the quick-action buttons).
  module ReminderFirer
    module_function

    # Scheduled calls that fire without a word in the thread (see #run_action).
    QUIET_TALENTS = ["add_list_item"].freeze

    # Names what counts as setting something up: on its own, "set nothing up"
    # reads as "don't set this reminder up again", and leaves any other
    # reminder the turn thinks of fair game.
    STANDING_NOTE = "(One of their standing reminders: it already comes %<cadence>s on its " \
                    "own. Do only what it says, this once: their agenda, other reminders and " \
                    "held ideas stay out of the reply unless it asks for them. Set nothing up: " \
                    "no reminders, timers or lookouts. If something looks worth setting, offer it.)".freeze

    # What a standing reminder's turn isn't shown unless its own words ask for
    # it, by the word that asks: in front of a turn with one small job, each of
    # these gets read out as well.
    ONLY_IF_ASKED = {
      stashed_ideas:      /\b(?:ideas?|stash\w*|holding|held|pile|on (?:my|their) mind)\b/i,
      upcoming_reminders: /\bremind/i,
    }.freeze

    def fire!(reminder)
      return if reminder.fired_at.present? || reminder.cancelled_at.present?

      Familiar::TodaySchedule.follow_primary!(reminder)
      conversation = reminder.conversation
      user         = reminder.user

      # Worked out HERE, not when the reminder was set. `kind` is chosen once,
      # by the model, and is invisible from then on - so a reminder that was
      # meant to do something arrives as a line of text, and there's nowhere to
      # notice. Resolving at fire time also degrades honestly: rename the
      # ritual and it goes back to being a nudge rather than running the
      # nearest match.
      command = reminder.command
      calls   = reminder.action_calls

      return skip!(reminder) unless condition_met?(reminder)

      # BEFORE the dispatch, not after it. `fire_at` is what the sweep reads to
      # decide a reminder is due, so for as long as a dispatch is still running
      # the row still says "due" and the next sweep a minute later fires it
      # again. The guard at the top of this method doesn't help: a recurring
      # reminder never sets `fired_at`, so there is nothing for a second pass to
      # trip over.
      #
      # It is a real minute of exposure and not a theoretical one - an action
      # that reaches a device waits on the device, and a 60s HTTP timeout is
      # longer than the gap between sweeps. A morning ritual then runs its
      # whole scene twice.
      #
      # Rolling first costs the opposite case: a dispatch that raises has
      # already moved the row, so the nudge is lost rather than retried. That is
      # the cheaper of the two, because the `rescue` below reports it and a
      # recurring reminder is due again tomorrow - where running the scene twice
      # is visible, unasked, and lands on the house.
      roll_forward!(reminder)

      if calls.any?
        run_action(reminder, calls)
      elsif command
        run_command(reminder, command)
      elsif reminder.notify_user_id
        deliver_cross_user_reminder(reminder)
      elsif reminder.kind == "prompt"
        deliver_prompted_reminder(user, conversation, reminder)
      else
        deliver_plain_reminder(user, conversation, reminder)
      end
    rescue StandardError => e
      # Firing a reminder failing is a data-integrity event: the user
      # asked to be reminded of something at a specific time and the
      # nudge did not fire. Route through Familiar::Errors so it shows up
      # in Slack immediately - a missed reminder in silent-log-only
      # would go unnoticed for hours.
      Familiar::Errors.report(
        section:   "reminder_firer.fire",
        exception: e,
        user:      reminder.user,
        extra:     { reminder_id: reminder.id, kind: reminder.kind },
      )
    end

    # Is this still worth saying?
    #
    # An unanswerable condition FIRES. Both outcomes are wrong and they aren't
    # equally wrong: a nudge that arrives when it needn't is noise the person
    # can ignore, and one that silently vanishes is the thing they asked to be
    # told about, gone, with nothing anywhere to say it was ever due. So a
    # broken condition degrades to no condition, loudly.
    def condition_met?(reminder)
      ScheduleCondition.met?(reminder.condition, user: reminder.user)
    rescue StandardError => e
      Familiar::Errors.report(
        section:   "reminder_firer.condition",
        exception: e,
        user:      reminder.user,
        extra:     { reminder_id: reminder.id, condition: reminder.condition },
      )
      true
    end

    # The condition said no. Nothing is posted and nothing is pushed — that IS
    # the feature — but the row still moves, so a skipped reminder leaves
    # `fired_at` behind like a delivered one and stops being pending. Which
    # means it stays visible in context as `status: already_rang` and the familiar can
    # answer "did that go off?" honestly instead of the row simply vanishing.
    #
    # A recurring one rolls forward exactly as a fired one does: skipping
    # tonight is not skipping every night.
    def skip!(reminder)
      Rails.logger.info(
        "[Familiar::ReminderFirer] skipped ##{reminder.id} — #{ScheduleCondition.describe(reminder.condition)}",
      )
      ScheduleCondition.announce_skip!(
        user:         reminder.user,
        conversation: reminder.conversation,
        condition:    reminder.condition,
        subject:      reminder.body.to_s.truncate(60),
      )
      reminder.update!(metadata: reminder.metadata.to_h.merge("last_skipped_at" => Time.current))
      roll_forward!(reminder)
    end

    # Where a fired reminder and a skipped one end up the same: recurring rolls
    # `fire_at` to the next occurrence and stays pending; a one-shot, or a
    # pattern that has run out, goes terminal on `fired_at`.
    def roll_forward!(reminder)
      return reminder.update!(fired_at: Time.current) unless reminder.recurring?

      next_fire = next_fire_for(reminder)
      if next_fire
        reminder.update!(last_fired_at: Time.current, fire_at: next_fire)
      elsif reminder.anchored?
        # A standing rule whose thing simply isn't on the calendar again yet.
        # Parks rather than going terminal: "when the shower comes due" is still
        # the rule after it has gone off once, and nothing else would ever put
        # it back - the next occurrence appearing is what arms it again.
        reminder.update!(last_fired_at: Time.current, fire_at: nil)
      else
        # Bad recurrence spec - treat as one-shot rather than loop forever.
        reminder.update!(fired_at: Time.current, last_fired_at: Time.current)
      end
    end

    # Where the briefing rolls to, and it is NOT simply "the next slot after
    # now".
    #
    # The Today briefing's `at` is a latest-by rather than a fixed hour:
    # Familiar::TodaySchedule pulls it EARLIER for a day that starts early. That
    # makes two things true at once, and both of them bite here.
    #
    #   1. Rolling from `now` lands on TODAY's own nominal slot, because the
    #      briefing fired before it. 8:30 pulled back to 8:00 for a 8:30 Focus
    #      block fires at 8:00, and "the next daily 8:30 after 8:00" is 8:30
    #      the same morning - a second briefing an hour later. So a briefing
    #      rolls from the END of the perceived day, which is tomorrow's slot.
    #   2. The pull-back can land in the PAST, and a `fire_at` in the past is
    #      due on every scheduler tick, which can produce a fixed point: an
    #      8:30 item minus a 30-minute lead is 8:00 exactly, so every roll
    #      recomputes the same past time and the briefing fires once a minute
    #      until the reminder is cancelled by hand.
    #
    # So: roll from the end of the day, and never accept an adjustment that
    # isn't actually ahead of us.
    def next_fire_for(reminder)
      return reminder.next_fire_at(from: Time.current) unless Familiar::TodaySchedule.briefing?(reminder)

      _, day_end = Familiar::Day.range(reminder.user)
      nominal    = reminder.next_fire_at(from: [day_end, Time.current].max)
      return nil if nominal.nil?

      earlier = Familiar::TodaySchedule.fire_time(reminder.user, nominal)
      earlier && earlier > Time.current ? earlier : nominal
    end

    class << self
      private

      # A simple text message from Familiar. Delivered as inbound so the
      # standard notify path fires (push notification, presence-aware).
      #
      # No leading glyph: one that opens every reminder stops saying "reminder"
      # by the second one, and someone with a day full of them reads the same
      # character a dozen times before the words.
      def deliver_plain_reminder(user, conversation, reminder)
        # The body is a Liquid template like any other editable one. A reminder
        # has no invocation payload behind it, so what it reaches is the base
        # context - the clock, the day, their name, the pet's - which is enough
        # for "{{ greeting }}, {{ user }} - bins go out tonight".
        said = Familiar::Template.render(reminder.body, {}, user: user, conversation: conversation)
        Familiar::CompanionDelivery.deliver_plain(
          user:         user,
          conversation: conversation,
          text:         "Reminder: #{said}",
          metadata:     { kind: "familiar", source: "reminder", reminder_id: reminder.id },
          push_title:   said,
        )
      end

      # A reminder aimed at somebody ELSE is a message from the person who set
      # it, just one that leaves later - so it goes out the way an immediate
      # message_partner does, bridged. That's what puts the recipient's copy
      # under the sender's companion and, the half that was missing entirely,
      # the matching copy in the sender's own thread. The row stays with the
      # requester either way; only the delivery moves.
      def deliver_cross_user_reminder(reminder)
        recipient = reminder.notify_user
        return if recipient.nil?

        owner = reminder.user
        said  = Familiar::Template.render(
          reminder.body, {}, user: owner, conversation: reminder.conversation
        )
        Familiar::CompanionRelay.pass_along!(
          from:              owner,
          to:                recipient,
          text:              said,
          from_conversation: reminder.conversation,
        )
      end

      # The reminder was an instruction, so carry it out rather than reading it
      # back. No model on this path - the target was resolved by name a moment
      # ago, and a saved sequence firing on a clock shouldn't cost a turn or
      # come out differently each time.
      def run_command(reminder, command)
        if command[:kind] == :ritual
          Familiar::Rituals.run!(command[:ritual], conversation: reminder.conversation)
        else
          ::Arcana.invoke(reminder.user, command[:scope].to_sym, {}, auth: :familiar, auth_id: reminder.user_id)
          command_chip(reminder, command[:name])
        end
      end

      # A stored talent call, replayed. Same `run_markers!` a ritual goes through,
      # for the same reason: the marker path already handles resolution, level,
      # receipts and the empty-result line, so a scheduled call behaves exactly
      # like the same call typed out by hand.
      #
      # The reminder's own body is the line over it. Whoever set it wrote that
      # sentence to be read at this moment, and it says what the call is for far
      # better than a generated heading would.
      #
      # Unless the talent posts a whole message of ITS own (`speaks: true`), in
      # which case there is no line at all. The morning briefing is the one:
      # "Today briefing" sitting above a message that opens with its own
      # greeting lands directly on the line that briefing's prompt works hardest
      # to get right.
      #
      # And nothing at all when every call only puts items on a list. The items
      # landing is the whole point and the list shows them, so it runs the way a
      # programmed button does: no line, no push, and only a step that failed
      # shows up in the thread.
      def run_action(reminder, calls)
        conversation = reminder.conversation
        return if conversation.nil?
        return run_quietly(reminder, conversation, calls) if quiet_calls?(calls)

        # `speaks` is read off the FIRST call. A talent that posts its own whole
        # message is a one-call reminder in practice - the briefing is the only
        # one - and a line above it is the thing that would be wrong.
        speaks = Familiar::Talents.speaks?(Familiar::Talents[calls.first[:talent_name]])
        Familiar::TodayBriefing.from_morning(Familiar::TodaySchedule.briefing?(reminder)) {
          Familiar::ProposalBuilder.run_markers!(
            user:         reminder.user,
            conversation: conversation,
            markers:      calls,
            body:         (reminder.body.to_s.presence || "Running that now." unless speaks),
          )
        }
      end

      def quiet_calls?(calls)
        calls.all? { |call| QUIET_TALENTS.include?(call[:talent_name].to_s) }
      end

      def run_quietly(reminder, conversation, calls)
        Familiar::ProposalBuilder.run_markers!(
          user:         reminder.user,
          conversation: conversation,
          markers:      calls,
          body:         nil,
          quiet:        true,
        )
      end

      # A Spell leaves nothing behind on its own, so say what ran. A ritual
      # posts its own message through run_markers!, which is why only this
      # branch needs one.
      def command_chip(reminder, name)
        conversation = reminder.conversation
        return if conversation.nil?

        message = conversation.messages.create!(
          user:         reminder.user,
          direction:    :inbound,
          state:        :delivered,
          body:         "Fired **#{name}** ⚡",
          metadata:     {
            "kind"        => "familiar_activity",
            "talent_name" => "invoke_spell",
            "ok"          => true,
            "source"      => "reminder",
            "reminder_id" => reminder.id,
          },
          delivered_at: Time.current,
        )
        MonitorChannel.broadcast_to(
          reminder.user,
          { id: :familiar, channel: :familiar, data: { kind: :message, message: message.as_wire } },
        )
      end

      # Start a Familiar turn as if the user tapped a quick action - the
      # reminder body becomes the synthetic prompt. Same hidden-message
      # pattern as Familiar::QuickActionsController.
      def deliver_prompted_reminder(user, conversation, reminder)
        Familiar::CompanionDelivery.deliver_prompt(
          user:         user,
          conversation: conversation,
          seed:         prompted_seed(reminder),
          metadata:     {
            kind:        "familiar_invocation",
            hidden:      true,
            source:      "reminder",
            reminder_id: reminder.id,
            standing:    (true if reminder.recurring?),
            leave_out:   leave_out(reminder).presence,
          }.compact,
        )
      end

      def leave_out(reminder)
        return [] unless reminder.recurring?

        ONLY_IF_ASKED.filter_map { |section, asked| section unless reminder.body.to_s.match?(asked) }
      end

      # A standing reminder's text is the instruction it was set up with, and
      # it often reads like a request to set one up ("tell them each day's
      # weather"). Saying it already repeats leaves the turn only the doing.
      def prompted_seed(reminder)
        return reminder.body unless reminder.recurring?

        cadence = Familiar::ReminderPresenter.recurrence_text(reminder)
        "#{reminder.body}\n\n#{format(STANDING_NOTE, cadence: cadence)}"
      end
    end
  end
end

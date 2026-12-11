module Familiar
  # Shared delivery for the two things that make Familiar speak on its own:
  # time-based reminders (FamiliarReminder, via Familiar::ReminderFirer) and
  # condition-based lookouts (Lookout, via Familiar::LookoutMatcher). Both
  # drop a message into the user's Familiar conversation, broadcast it, and
  # push. Owning it here keeps the delivery mechanics (and the Mac
  # round-trip thread) in ONE place so the two callers can't drift.
  #
  #   plain   - a fixed inbound nudge ("Reminder: ...") + push.
  #   prompt  - re-dispatches a fresh in-character Familiar turn seeded by
  #             the body (same hidden-seed pattern as the quick-action
  #             chips), so the reply reads like the pet talking, not a
  #             canned string.
  module CompanionDelivery
    # The seed is the only thing on the input for a turn nobody asked for, and
    # two firings of the same lookout or recurring reminder word it identically.
    # A seed byte-for-byte identical to one from an hour earlier lets the model
    # find its own announcement of the FIRST event sitting in history, read the
    # second as a duplicate, and send "Already handled that one just now." to the
    # lock screen - leaving the event it fired for unmentioned.
    #
    # The clock stamp is what makes each firing distinct on its face, and the
    # rest of the frame says whose turn this is: nothing was said to Familiar, and
    # the reply IS the notification.
    SEED_FRAME = "[nothing was said to you - this fired on its own at %s, and your reply is the notification]".freeze

    class << self
      # Whether `text` is a seed Familiar was handed rather than something a
      # person said, by the frame every seed opens with.
      def seed?(text)
        text.to_s.start_with?(SEED_FRAME[/\A[^-]+/])
      end

      # `files` are ActiveStorage blobs (see ImageIntake) for the callers
      # that have a picture to show rather than only words — the doorbell
      # snapshot above all. Attached BEFORE the broadcast, because `as_wire` is
      # what the socket carries and a message that goes out without its
      # attachment renders as an empty bubble that nothing broadcasts again.
      #
      # `push: false` for a line that is a MECHANISM rather than something to
      # act on - a wait picking itself back up, where the step behind it posts
      # and pushes on its own account. Everything else buzzes: silence is how
      # somebody misses the thing they asked to be told about.
      def deliver_plain(user:, conversation:, text:, metadata:, push_title: nil, files: [], push: true)
        message = conversation.messages.create!(
          user:         user,
          direction:    :inbound,
          state:        :delivered,
          body:         text,
          metadata:     metadata,
          delivered_at: Time.current,
        )
        message.files.attach(files) if files.present?
        broadcast(user, message)
        notify(user, message, push_title: push_title || text) if push
        message
      end

      def deliver_prompt(user:, conversation:, seed:, metadata:)
        outbound = conversation.messages.create!(
          user:      user,
          direction: :outbound,
          state:     :pending,
          body:      "#{frame(user)} #{seed}",
          metadata:  metadata,
        )

        # Deliver off the web threads via Sidekiq. `outbound` is a familiar
        # conversation message, so FamiliarDeliverWorker routes it through
        # TurnDispatcher.deliver! and on to Familiar::Oracle::Turn, without holding a
        # web-pool AR connection for the whole model call. Firing paths
        # (LookoutMatcher / ReminderFirer) ride web requests and scheduled jobs;
        # neither should block on a streaming turn.
        FamiliarDeliverWorker.deliver_after_commit(outbound.id)
        outbound
      end

      # Self-initiated pushes ignore presence - a reminder/lookout fires when
      # it fires, regardless of whether the PWA thinks the user is looking.
      #
      # Public because of the one caller that has to buzz about a message it
      # did NOT just create: Familiar::Omens re-pushes a standing condition that
      # has gone a long time without being dealt with, and the bubble it is
      # pushing about was posted hours ago. Everything in here - the kiosk
      # guard above all - is what that caller would otherwise copy.
      def notify(user, message, push_title:)
        # The wall tablet is a screen in a room, not a device that follows
        # anyone. It has the socket; a push here would only buzz a phone
        # elsewhere in the house. Same rule as MessageNotifier.
        return if message.conversation&.silent?

        # OS shows the app name (Arcana Familiar) and its icon, so the title is whatever
        # the caller hands over, unchanged. This used to staple a ⏰ onto every
        # one of them regardless of content - a glyph that leads EVERY
        # notification stops meaning anything by the second one. A caller whose
        # glyph says something (a deploy's outcome) still leads with it.
        # A fired timer rings with its own sound on the phone, as it does on the page.
        timer_id = message.metadata.to_h["timer_id"]
        WebPushNotifications.send_to_familiar({
          title: push_title.to_s.truncate(160),
          tag:   "familiar-#{message.id}",
          sound: (Timer.find_by(id: timer_id)&.alert_sound if timer_id),
          users: [user],
        }.compact)
      end

      private

      def frame(user)
        format(SEED_FRAME, Familiar::TimeParser.friendly(Time.current, user: user))
      end

      def broadcast(user, message)
        MonitorChannel.broadcast_to(user, {
          id:      :familiar,
          channel: :familiar,
          data:    { kind: :message, message: message.as_wire },
        })
      end
    end
  end
end

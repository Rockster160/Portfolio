module Buddy
  # An alarm RINGS: it goes off out loud, pushes to their phone, and keeps
  # crying until somebody taps it. A reminder is a message you have to be
  # looking at; an alarm is the one you can't miss.
  #
  # Three ways to say when: a duration ("in 20 minutes"), a clock time ("6:30"),
  # or a CONDITION ("the next time the washer finishes"). All three end up in
  # the same place, because the ringing is not built here - Buddy's alarm loop
  # (byte/buddy/alarm.js) runs for as long as ANY Buddy timer is in the
  # fired-but-unconfirmed state. So an alarm IS a Buddy countdown; what makes it
  # an alarm rather than a timer is the flag on it, which is what
  # Buddy::Timers.on_fired reads to decide whether the thing that just went off
  # announces the condition it was set for or announces that time is up.
  #
  # Riding the timer stack rather than growing a second one means the push, the
  # away case, the acknowledge tap, pause/resume, cancel, the offline queue and
  # the server-authoritative firing all already work.
  module Alarms
    module_function

    # A condition alarm has no duration - it should ring the moment the trigger
    # trips. One second rather than zero because Buddy::Timers anchors a
    # countdown to when the person ASKED, so a zero would be a timer that was
    # already over before it existed.
    LEAD_SECONDS = 1

    FLAG = "alarm".freeze

    # A ring asked for RIGHT NOW, which has already announced itself in the
    # thread before the countdown underneath it reaches zero. Buddy::Timers
    # reads this to know there is nothing left to say when it fires.
    QUICK = "quick".freeze

    # Is this fired timer an alarm? Read straight off the row, so a clock alarm
    # and a condition alarm answer the same way with nothing to look up.
    def alarm?(timer)
      return false if timer.nil?

      timer.metadata.to_h[FLAG].present?
    end

    def quick?(timer)
      return false if timer.nil?

      timer.metadata.to_h[QUICK].present?
    end

    # ---- aimed at a board ----------------------------------------------------
    #
    # An alarm can go off on a board instead of the phone: the board's pet
    # yells it (Buddy::BoardYell) until somebody taps it. The settings ride
    # under this key, on the timer for a clock or countdown alarm and on the
    # watch for a condition one:
    #   `board_id` - the board it yells on
    #   `sound`    - one of SOUNDS
    #   `push`     - whether the line it leaves in the thread also pushes
    #
    # A clock or countdown alarm is still a countdown, so the board shows its
    # ring while it runs, but as a WAIT (Buddy::Timers::WAIT): neither the
    # phone nor the board rings it as a timer. The yell is the whole noise.
    BOARD = "board_alarm".freeze

    # `repeat` plays the cry again and again until the pet is tapped, `once`
    # plays it as the yell starts, `silent` only shouts.
    SOUNDS = %w[repeat once silent].freeze

    # The alarm cry (byte/buddy/alarm.js), as notes a board plays, with a rest
    # after so a repeating yell breathes between cries.
    CRY = [
      [150, 640, 0.22, "triangle"],
      [150, 500, 0.2, "triangle"],
      [220, 380, 0.2, "triangle"],
      [900, 0, 0, nil],
    ].freeze

    def board_settings(board, sound: nil, push: false)
      sound = sound.to_s.strip.downcase
      {
        "board_id" => board.id,
        "sound"    => SOUNDS.include?(sound) ? sound : SOUNDS.first,
        "push"     => ActiveModel::Type::Boolean.new.cast(push) == true,
      }
    end

    # The board settings on a timer or a watch, or nil for an alarm that rings
    # the phone.
    def board(record)
      settings = record&.metadata.to_h[BOARD]
      settings.is_a?(Hash) && settings["board_id"].present? ? settings : nil
    end

    def board?(record)
      board(record).present?
    end

    # The board alarm's moment has come: the pet yells `label` under `key`,
    # and the thread gets one line saying so, pushed only when asked.
    def yell!(user:, settings:, label:, key:, conversation: nil)
      target = ByteConversation.find_by(id: settings["board_id"])
      raise "the board this alarm was for is gone" if target.nil?

      sound = settings["sound"].to_s
      said  = label.to_s.strip.presence || "Alarm!"
      ::Buddy::BoardYell.yell_on!(
        target,
        key:    key,
        body:   said,
        sound:  (CRY unless sound == "silent"),
        repeat: sound == "repeat",
      )

      conversation ||= Buddy::CompanionRelay.conversation_for(user)
      return target if conversation.nil?

      Buddy::CompanionDelivery.deliver_plain(
        user:         user,
        conversation: conversation,
        text:         "📣 #{target.buddy_name} is yelling on #{target.display_name}: #{said}",
        metadata:     { "kind" => "buddy", "source" => "alarm", "board_id" => target.id },
        push_title:   said,
        push:         settings["push"] == true,
      )
      target
    end

    # A clock or countdown board alarm reaching zero.
    def fired_on_board!(timer)
      yell!(user: timer.user, settings: board(timer), label: timer.name, key: "alarm:#{timer.id}")
    end

    # ---- setting one ---------------------------------------------------------

    # Ring at a wall-clock moment. The countdown is measured from the same
    # anchor Buddy::Timers uses (the message that asked), NOT from now — a
    # turn that takes four seconds would otherwise ring four seconds early,
    # which is the one error an alarm at a stated time must not have.
    # `board` (from `board_settings`) aims it at a board instead of the phone.
    def at!(user:, fire_at:, label:, conversation: nil, board: nil)
      seconds = seconds_until(fire_at, conversation)
      create!(user: user, seconds: seconds, label: label, conversation: conversation, board: board)
    end

    # Ring after a stretch of time.
    def in!(user:, seconds:, label:, conversation: nil, board: nil)
      create!(user: user, seconds: seconds, label: label, conversation: conversation, board: board)
    end

    # Ring now, because a watch just tripped. Anchored to now, not to the
    # conversation: nothing was typed to cause this, and reaching for the last
    # message would start the lead-in wherever that happened to be. A watch
    # aimed at a board yells there instead, with no countdown at all; a
    # repeating one yells under the same key each time, starting it over.
    def ring!(watch)
      if (settings = board(watch))
        return yell!(
          user:         watch.user,
          settings:     settings,
          label:        watch.body,
          key:          "alarm:watch:#{watch.id}",
          conversation: watch.byte_conversation,
        )
      end

      now!(
        user:         watch.user,
        conversation: watch.byte_conversation,
        label:        watch.body.to_s.strip.presence,
        anchor:       :now,
      )
    end

    # Ring now, full stop. LEAD_SECONDS rather than zero for the reason above:
    # Buddy::Timers anchors a countdown to when the person ASKED, so a zero is a
    # timer that was already over before it existed.
    def now!(user:, conversation:, label: nil, metadata: {}, anchor: :message)
      create!(
        user: user, seconds: LEAD_SECONDS, label: label,
        conversation: conversation, metadata: metadata, anchor: anchor,
      )
    end

    # ---- the bare word -------------------------------------------------------

    # "alarm", and nothing else.
    #
    # Deliberately the whole message. Anything with more in it has a WHEN or a
    # WHAT in it — "alarm in 20 minutes", "alarm at 7", "set an alarm for the
    # washer" — and each of those is a different alarm that must not go off in
    # the room the moment it's typed. There is no ambiguity left to resolve in
    # the single word, which is exactly why it needn't cost a model turn.
    BARE_RX = /\A\s*alarm[\s.!]*\z/i

    def bare_request?(body)
      body.to_s.match?(BARE_RX)
    end

    # Straight from Rails, no model turn, same reasoning as the timer fast path
    # next door: a round trip costs several seconds, and they are several
    # seconds during which the model might not call the tool at all. On a
    # countdown that's most of a short timer; on this it's the whole point.
    # The chip is the WHOLE record of a bare ring, which is why it goes out
    # through CompanionDelivery rather than being written here: that is what
    # carries the push, and the push is how this reaches somebody who isn't
    # looking at the app. `quick_ring!` used to post the chip itself and leave
    # the notifying to the message Buddy::Timers.on_fired writes a second later
    # — so a single "alarm" produced two lines saying the same nothing, and
    # dropping the second one would have taken the only push with it.
    def quick_ring!(user, conversation)
      timer = now!(user: user, conversation: conversation, label: "Alarm", metadata: { QUICK => true })

      Buddy::CompanionDelivery.deliver_plain(
        user:         user,
        conversation: conversation,
        text:         "#{conversation.buddy_name} sounded the alarm ⏰",
        metadata:     {
          "kind"      => "buddy_activity",
          "tool_name" => "alarm",
          "ok"        => true,
          "source"    => "fast_path",
          "timer_id"  => timer.id,
        },
        push_title:   "⏰ Alarm",
      )
    rescue StandardError => e
      Buddy::Errors.report(section: "alarms.quick_ring", exception: e, user: user)
      nil
    end

    def create!(user:, seconds:, label:, conversation: nil, metadata: {}, anchor: :message, board: nil)
      # `seconds_until` already counted down from the message that asked, so the
      # countdown has to start there too or the two disagree by however long the
      # turn took and the alarm rings late.
      flags = (
        if board
          { BOARD => board, Buddy::Timers::WAIT => true }
        else
          { FLAG => true }
        end
      )
      Buddy::Timers.create!(
        user:         user,
        seconds:      seconds,
        label:        label,
        conversation: conversation,
        metadata:     flags.merge(metadata.to_h.stringify_keys),
        anchor:       anchor,
        place:        ({ Buddy::Timers::BOARD => board["board_id"] } if board),
      )
    end

    # How long from the anchor to the moment they named. Returned unclamped so
    # the caller can tell "already gone" and "further off than a countdown
    # reaches" apart — Buddy::Timers would clamp both into something that rings
    # at the wrong time, silently.
    def seconds_until(fire_at, conversation=nil)
      (fire_at - Buddy::Timers.anchor_time(conversation, :message)).round
    end

    # Whether a moment is one an alarm can actually be set for. Nil when it's
    # fine; otherwise the reason, phrased for the person.
    #
    # The ceiling is the timer stack's own 24 hours. Refusing rather than
    # stretching: past that, what they want is a reminder on a date, and an
    # alarm quietly rescheduled to a day earlier is worse than being told no.
    def out_of_reach(fire_at)
      return "that time has already gone" if fire_at.nil? || fire_at <= Time.current
      return nil if fire_at <= Buddy::Timers::MAX_SECONDS.seconds.from_now

      "an alarm only reaches 24 hours out - that far ahead wants schedule_reminder"
    end

    # ---- going off -----------------------------------------------------------

    # What it says in the thread and on the lock screen. Deliberately the thing
    # rather than the mechanism: "Washer's done" is what they set, and naming
    # the mechanism is what produced "your Washer's done timer's done".
    def fired_text(timer)
      said = timer.name.to_s.strip
      said.present? ? "⏰ #{said}" : "⏰ Alarm!"
    end

    def fired_title(timer)
      timer.name.to_s.strip.presence || "Alarm"
    end
  end
end

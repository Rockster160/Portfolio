module Familiar
  # A call on the Mac, asked about in the Familiar thread: "Sounds like a call
  # just started in Discord", with a button for each way of listening.
  #
  # The Mac notices the call (CallWatcher.swift) and says so here; the question
  # is a message rather than a banner on the Mac, so it waits in the thread
  # until it's answered, whatever else is going on at the start of a call, and
  # can be answered from any device, a notification's buttons included.
  #
  # A press goes back to the Mac that asked, as a silent push and over the
  # socket, and the Mac starts listening in that style. The call ending first
  # settles it, and so does the next call the same Mac asks about.
  #
  # `/listen` is the same by hand, for a call the Mac didn't notice or a change
  # of mind: with a style it starts straight away, and without one it asks.
  #
  # While the call lasts, the familiar's strip of standing omens carries a row saying
  # which app is on the mic, with no bubble and no push of its own. Tapping it
  # asks again, which is the way back after Not now.
  module CallAsk
    module_function

    TALENT_NAME = "familiar_call_ask".freeze

    STYLES = {
      chat:      "Chat",
      notes:     "Notes",
      meeting:   "Meeting",
      interview: "Interview",
    }.freeze
    NOT_NOW = :not_now

    # What the message says once listening has stopped.
    DONE = {
      chat:      "Listened to the call",
      notes:     "Took notes on the call",
      meeting:   "Recorded the meeting",
      interview: "Recorded the interview",
    }.freeze

    # What the message says once it's been answered.
    OUTCOMES = {
      chat:      "Listening: what you say comes here as messages",
      notes:     "Taking notes on the call",
      meeting:   "Recording the meeting",
      interview: "Recording the interview",
      not_now:   "Not listening to this one",
    }.freeze

    MANUAL = "manual".freeze

    # `/listen [style]`, typed in `conversation`. What Familiar says back: the
    # question, or what's starting, or why it can't.
    def slash!(user:, conversation:, arg:)
      device = mac_for(user)
      return [:say, "Listening to calls needs Calls on for a Mac first, in App Settings."] if device.nil?

      style = arg.to_s.strip.downcase.to_sym
      if arg.blank?
        message = ask!(device: device, app: nil, call: "#{MANUAL}-#{SecureRandom.hex(6)}", conversation: conversation)
        return [:message, message]
      end
      return [:say, "usage: `/listen [#{STYLES.keys.join("|")}]`"] unless STYLES.key?(style)

      tell!(device, style: style, call: MANUAL)
      [:say, "#{OUTCOMES.fetch(style)}, on #{device.name}."]
    end

    # The Mac most recently seen with Calls on.
    def mac_for(user)
      macs = user.app_devices.active.where(platform: :macos).to_a.select { |device| device.feature?(:calls) }
      macs.max_by { |device| device.last_seen_at || Time.zone.at(0) }
    end

    def buttons
      STYLES.map { |key, label| { "id" => key.to_s, "label" => label } } +
        [{ "id" => NOT_NOW.to_s, "label" => "Not now" }]
    end

    # Asks in the person's Familiar thread about a call `device` noticed in `app`.
    # `call` is the Mac's own id for it, which the answer carries back.
    def ask!(device:, app:, call:, conversation: nil, settled: "Another call started")
      user = device.user
      conversation ||= CompanionRelay.conversation_for(user)
      settle_device!(device, settled)
      text = (
        if call.to_s.start_with?(MANUAL)
          "How should I listen to the call?"
        else
          "Sounds like a call just started in #{app.presence || "another app"}. Want me to listen?"
        end
      )
      message = CompanionDelivery.deliver_plain(
        user:         user,
        conversation: conversation,
        text:         text,
        metadata:     { "kind" => "familiar", "source" => TALENT_NAME },
        push:         false,
      )
      attach!(message, device: device, app: app, call: call)
      MessageNotifier.notify(user, message.reload)
      on_the_mic!(device, app: app, call: call, conversation: conversation) unless call.to_s.start_with?(MANUAL)
      message
    end

    # ---- the row in the omen strip -------------------------------------------

    ACTION = "call_ask".freeze

    def omen_key(device) = "call_mic:#{device.id}"

    # Stands while the call does, saying which app is on the mic.
    def on_the_mic!(device, app:, call:, conversation:)
      user = device.user
      body = "🎙️ #{app.presence || "An app"} is using the mic on #{device.name}"
      meta = { "action" => ACTION, "call" => { "device_id" => device.id, "app" => app.to_s, "call" => call.to_s } }
      now = Time.current
      open = ::Omen.open_for(user, omen_key(device))
      if open
        open.update!(body: body, metadata: open.metadata.to_h.merge(meta), last_raised_at: now)
      else
        Omens.create_open(
          user:           user,
          conversation:   conversation,
          key:            omen_key(device),
          body:           body,
          status:         :open,
          raised_at:      now,
          last_raised_at: now,
          raised_count:   1,
          metadata:       meta,
        )
      end
      Omens.broadcast_outstanding!(user)
    end

    def off_the_mic!(device)
      Omens.resolve!(user: device.user, key: omen_key(device))
    end

    # A tap on the row: the question again, for the same call, in the same
    # thread. The one before it stops waiting, so only one is ever answerable.
    def ask_again!(omen)
      call = omen.metadata.to_h["call"].to_h
      device = AppDevice.active.find_by(id: call["device_id"], user_id: omen.user_id)
      return nil if device.nil?

      ask!(
        device:       device,
        app:          call["app"],
        call:         call["call"],
        conversation: omen.conversation,
        settled:      "Asked again",
      )
    end

    def attach!(message, device:, app:, call:)
      action = ::ConversationAction.create!(
        user:          message.user,
        conversation:  message.conversation,
        message:       message,
        kind:          :custom,
        talent_name:   TALENT_NAME,
        multi_select:  false,
        buttons:       buttons,
        talent_input:  { "device_id" => device.id, "app" => app.to_s, "call" => call.to_s },
        never_expires: true,
      )
      message.update!(metadata: message.metadata.to_h.merge(
        "talent_name"       => TALENT_NAME,
        "action_request_id" => action.request_id,
        "action_kind"       => "custom",
        "action_state"      => "pending",
        "multi_select"      => false,
        "buttons"           => buttons,
      ))
      MessageButtons.broadcast!(message)
      action
    end

    def button_for(action, value)
      Array(action.buttons).find { |button| button["id"].to_s == value.to_s }
    end

    # A press, already recorded on the action. The thread says what was chosen,
    # and the Mac is told to start.
    def tapped!(action, button, _presser)
      choice = button["id"].to_s.to_sym
      started!(action, choice)
      MessageButtons.outcome!(action.message, outcome_for(action, OUTCOMES.fetch(choice, button["label"])))
      device = AppDevice.active.find_by(id: action.talent_input.to_h["device_id"])
      return if device.nil?

      tell!(device, style: choice, call: action.talent_input.to_h["call"])
    end

    # Hands the Mac how to listen, as a silent push and over the Familiar page's
    # socket: whichever arrives first starts it. A `manual` call is listened to
    # whatever the Mac has noticed.
    def tell!(device, style:, call:)
      answer = { "call_answer" => style.to_s, "call" => call.to_s }
      device.nudge!(answer)
      ::MonitorChannel.broadcast_to(device.user, {
        id:      :familiar,
        channel: :familiar,
        data:    { kind: :call_answer, device_id: device.id, **answer.symbolize_keys },
      })
    end

    # Listening started by hand on the Mac: the question about this call says
    # so, answered or not, so the thread shows what's actually happening.
    def answered!(device:, call:, style:)
      outcome = OUTCOMES[style.to_s.to_sym]
      return if outcome.nil? || style.to_s.to_sym == NOT_NOW

      asked(device, call).find_each { |action|
        changed = !action.pending?
        action.apply_decision!(value: style.to_s, source: :user) if action.pending?
        started!(action, style.to_s.to_sym)
        said = outcome_for(action, outcome)
        MessageButtons.outcome!(action.message, changed ? "Changed your mind: #{said.downcase_first}" : said)
      }
    end

    # ---- when it ran ---------------------------------------------------------

    # Listening began now, in `style`, kept on the question so its outcome can
    # say when, and later how long.
    def started!(action, style)
      return unless STYLES.key?(style)

      input = action.talent_input.to_h.except("stopped_at")
      action.update!(talent_input: input.merge("style" => style.to_s, "started_at" => Time.current.iso8601))
    end

    # Listening stopped, by the session's ✕ or the call ending: each question
    # it was started from says when it ran and for how long. Said once.
    def stopped!(device:, call:)
      asked(device, call).find_each { |action|
        input = action.talent_input.to_h
        next if input["started_at"].blank? || input["stopped_at"].present?

        action.update!(talent_input: input.merge("stopped_at" => Time.current.iso8601))
        done = DONE.fetch(input["style"].to_s.to_sym, "Listened to the call")
        MessageButtons.outcome!(action.message, outcome_for(action, done))
      }
    end

    # The outcome with its times: "since 2:14 PM" while it runs, then
    # "2:14–2:47 PM (33 min)".
    def outcome_for(action, said)
      input = action.talent_input.to_h
      user = action.user
      from = input["started_at"].presence && Time.zone.parse(input["started_at"])
      return said if from.nil?

      to = input["stopped_at"].presence && Time.zone.parse(input["stopped_at"])
      return "#{said} · since #{clock(user, from)}" if to.nil?

      "#{said} · #{clock(user, from)}–#{clock(user, to)} (#{length(to - from)})"
    end

    def clock(user, at)
      user.timezone { at.in_time_zone.strftime("%-l:%M %p") }
    end

    # "under a minute", "33 min", "1 hr 5 min".
    def length(seconds)
      minutes = (seconds / 60).round
      return "under a minute" if minutes < 1
      return "#{minutes} min" if minutes < 60

      hours, rest = minutes.divmod(60)
      rest.zero? ? "#{hours} hr" : "#{hours} hr #{rest} min"
    end

    def asked(device, call)
      scope = ::ConversationAction.where(user_id: device.user_id, talent_name: TALENT_NAME)
      scope = scope.where("talent_input->>'device_id' = ?", device.id.to_s)
      scope.where("talent_input->>'call' = ?", call.to_s).includes(:message)
    end

    # The call ended: the row in the strip goes, and a question nobody answered
    # says so.
    def ended!(device:, call:)
      off_the_mic!(device)
      stopped!(device: device, call: call)
      pending(device).find_each { |action|
        next unless action.talent_input.to_h["call"].to_s == call.to_s

        app = action.talent_input.to_h["app"].presence || "that app"
        settle!(action, "The call in #{app} ended")
      }
    end

    def settle_device!(device, text)
      pending(device).find_each { |action| settle!(action, text) }
    end

    def settle!(action, text)
      return unless action.apply_decision!(value: "settled", source: :system)

      MessageButtons.outcome!(action.message, text)
    end

    def pending(device)
      scope = ::ConversationAction.pending.where(user_id: device.user_id, talent_name: TALENT_NAME)
      scope.where("talent_input->>'device_id' = ?", device.id.to_s).includes(:message)
    end
  end
end

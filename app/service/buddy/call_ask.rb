module Buddy
  # A call on the Mac, asked about in the Buddy thread: "Sounds like a call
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
  module CallAsk
    module_function

    TOOL_NAME = "buddy_call_ask".freeze

    STYLES = {
      chat:      "Chat",
      notes:     "Notes",
      meeting:   "Meeting",
      interview: "Interview",
    }.freeze
    NOT_NOW = :not_now

    # What the message says once it's been answered.
    OUTCOMES = {
      chat:      "Listening: what you say comes here as messages",
      notes:     "Taking notes on the call",
      meeting:   "Recording the meeting",
      interview: "Recording the interview",
      not_now:   "Not listening to this one",
    }.freeze

    MANUAL = "manual".freeze

    # `/listen [style]`, typed in `conversation`. What Buddy says back: the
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

    # Asks in the person's Buddy thread about a call `device` noticed in `app`.
    # `call` is the Mac's own id for it, which the answer carries back.
    def ask!(device:, app:, call:, conversation: nil)
      user = device.user
      conversation ||= CompanionRelay.conversation_for(user)
      settle_device!(device, "Another call started")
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
        metadata:     { "kind" => "buddy", "source" => TOOL_NAME },
        push:         false,
      )
      attach!(message, device: device, app: app, call: call)
      ByteNotifier.notify(user, message.reload)
      message
    end

    def attach!(message, device:, app:, call:)
      action = ::ByteAction.create!(
        user:              message.user,
        byte_conversation: message.byte_conversation,
        byte_message:      message,
        kind:              :custom,
        tool_name:         TOOL_NAME,
        multi_select:      false,
        buttons:           buttons,
        tool_input:        { "device_id" => device.id, "app" => app.to_s, "call" => call.to_s },
        never_expires:     true,
      )
      message.update!(metadata: message.metadata.to_h.merge(
        "tool_name"         => TOOL_NAME,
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
      MessageButtons.outcome!(action.byte_message, OUTCOMES.fetch(choice, button["label"]))
      device = AppDevice.active.find_by(id: action.tool_input.to_h["device_id"])
      return if device.nil?

      tell!(device, style: choice, call: action.tool_input.to_h["call"])
    end

    # Hands the Mac how to listen, as a silent push and over the Buddy page's
    # socket: whichever arrives first starts it. A `manual` call is listened to
    # whatever the Mac has noticed.
    def tell!(device, style:, call:)
      answer = { "call_answer" => style.to_s, "call" => call.to_s }
      device.nudge!(answer)
      ::MonitorChannel.broadcast_to(device.user, {
        id:      :byte,
        channel: :byte,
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
        MessageButtons.outcome!(action.byte_message, changed ? "Changed your mind: #{outcome.downcase_first}" : outcome)
      }
    end

    def asked(device, call)
      scope = ::ByteAction.where(user_id: device.user_id, tool_name: TOOL_NAME)
      scope = scope.where("tool_input->>'device_id' = ?", device.id.to_s)
      scope.where("tool_input->>'call' = ?", call.to_s).includes(:byte_message)
    end

    # The call ended, or another began, before anyone answered.
    def ended!(device:, call:)
      pending(device).find_each { |action|
        next unless action.tool_input.to_h["call"].to_s == call.to_s

        settle!(action, "The call in #{action.tool_input.to_h["app"].presence || "that app"} ended")
      }
    end

    def settle_device!(device, text)
      pending(device).find_each { |action| settle!(action, text) }
    end

    def settle!(action, text)
      return unless action.apply_decision!(value: "settled", source: :system)

      MessageButtons.outcome!(action.byte_message, text)
    end

    def pending(device)
      scope = ::ByteAction.pending.where(user_id: device.user_id, tool_name: TOOL_NAME)
      scope.where("tool_input->>'device_id' = ?", device.id.to_s).includes(:byte_message)
    end
  end
end

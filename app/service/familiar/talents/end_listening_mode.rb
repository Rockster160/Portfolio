Familiar::Talents.register(
  name:        :end_listening_mode,
  summary:     "End the standing instruction set for this conversation, so messages are " \
               "answered one at a time again.",
  description: <<~TXT,
    Ends the standing instruction `listening_mode` names, so each message is
    answered on its own again: "okay, stop adding things", "that's the end of
    the list", "back to normal".
  TXT
  args:        {},
  level:       1,
  ritual_step: false,
  confirm:     ->(_payload, ctx) {
    mode = Familiar::ListeningMode.current(ctx.conversation)
    raise "no listening mode is on" if mode.nil?

    { summary: "Stop listening for #{mode["label"]}?", resolved: { label: mode["label"] } }
  },
  label:       ->(payload, _ctx) { { title: "Listening mode off", sub: payload[:label] } },
  execute:     ->(payload, ctx) {
    Familiar::ListeningMode.clear!(ctx.conversation)
    { label: payload[:label] }
  },
  receipt:     ->(result, _ctx) { "Stopped listening for #{result[:label]}" },
)

Familiar::Talents.register(
  name:        :set_listening_mode,
  summary:     "Keep a standing instruction for everything they say next in this conversation, " \
               "like \"put anything I say on my Todo list\", until they end it.",
  description: <<~TXT,
    Keeps a standing instruction for how every message after this one is
    handled, until they end it: "summarize anything I say onto my Todo list",
    "for the rest of this drive, everything is a note for my book", "I'm going
    to be controlling the house, so run what I say against it".

    `instruction` is what to do with each message, in their words, specific
    enough to act on alone: which list, which kind of thing. `label` is two to
    four words for the badge on their screen ("Todo list", "House control").

    Setting a new one replaces the one before. It applies from the next
    message on, so this message is only the setup: say in a line what happens
    to what they say next.
  TXT
  args:        {
    instruction: {
      type:        :string,
      required:    true,
      description: "What to do with each message from now on, specific enough to act on alone",
    },
    label:       {
      type:        :string,
      required:    true,
      description: "Two to four words for the badge, like \"Todo list\"",
    },
  },
  # Instant and visible, and "stop" undoes it.
  level:       1,
  # A mode belongs to the session it was set in.
  ritual_step: false,
  confirm:     ->(payload, _ctx) {
    instruction = payload[:instruction].to_s.squish
    raise "say what to do with each message" if instruction.blank?

    label = payload[:label].to_s.squish.presence || instruction.truncate(30)
    { summary: "Listen for: #{label}?", resolved: { instruction: instruction, label: label } }
  },
  label:       ->(payload, _ctx) { { title: "Listening mode", sub: payload[:label] } },
  execute:     ->(payload, ctx) {
    raise "no conversation to set it on" if ctx.conversation.nil?

    mode = Familiar::ListeningMode.set!(
      ctx.conversation,
      instruction: payload[:instruction],
      label:       payload[:label],
    )
    { label: mode[:label] }
  },
  receipt:     ->(result, _ctx) { "Listening: #{result[:label]}" },
)

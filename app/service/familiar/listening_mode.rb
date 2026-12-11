module Familiar
  # How everything said in a hands-free session is handled, until it ends.
  #
  # Set by the familiar itself (`set_listening_mode`) from the person's own words —
  # "put anything I say on my Todo list", "I'm controlling the house" — and kept
  # on the thread, so it outlives the turn that set it and every later turn reads
  # it back off the at-a-glance.
  #
  # "For the rest of this" means the session they are in, so a mode belongs to
  # one. Every spoken message carries its session's id under `voice`, and a mode
  # only reaches messages from the session that set it. Nothing has to clear it
  # when the session ends, which matters because the usual end is a phone put
  # away or a page reloaded, and neither says so. A mode set from a typed
  # message has no session and reaches every message until it's ended.
  module ListeningMode
    module_function

    KEY = "listening_mode".freeze

    def current(conversation)
      mode = conversation&.metadata.to_h[KEY]
      mode.is_a?(Hash) && mode["instruction"].present? ? mode : nil
    end

    def set!(conversation, instruction:, label:)
      mode = {
        instruction: instruction.to_s.squish,
        label:       label.to_s.squish.presence || instruction.to_s.squish.truncate(30),
        session:     latest_session(conversation),
        set_at:      Time.current.iso8601,
      }
      write!(conversation, conversation.metadata.to_h.merge(KEY => mode))
      mode
    end

    # The mode it ended, or nil when none was on.
    def clear!(conversation)
      mode = current(conversation)
      return nil if mode.nil?

      write!(conversation, conversation.metadata.to_h.except(KEY))
      mode
    end

    # The session id a spoken message carries, nil for a typed one.
    def session_of(message)
      voice = message&.metadata.to_h.stringify_keys["voice"]
      voice.presence&.to_s
    end

    # The mode `message` is said under, if any.
    def for_message(conversation, message)
      mode = current(conversation)
      return nil if mode.nil?
      return mode if mode["session"].blank?

      mode["session"] == session_of(message) ? mode : nil
    end

    # What the turn needs to know about how this message reached it, for the
    # at-a-glance. Empty for a typed message in a thread with no mode.
    def glance(conversation, message)
      spoken = session_of(message).present?
      {
        spoken:         (true if spoken),
        said_your_name: (true if spoken && message.metadata.to_h.stringify_keys["addressed"].present?),
        listening_mode: for_message(conversation, message)&.dig("instruction"),
      }.compact
    end

    # How to read those. Only sent when one of them is there, so the prompt
    # every other turn reads is unchanged. `name` is the thread's pet, because
    # that is the word a recognizer gets wrong most: it has never heard it.
    def block(glance, name: "Familiar")
      return nil if glance.blank?

      <<~TXT
        ## Hands-free

        `spoken` means they said this out loud and aren't looking at or touching the phone: driving, cooking, in the shower. What you have is a speech-to-text transcript, not something they typed, so it is only as good as what the recognizer heard:

        - A word that doesn't fit is usually a sound-alike of the one they said: "serial" for cereal, "by" for buy, "bite" or "bright" for #{name}. Names come through worst, because the recognizer doesn't know them: your own name, people, lists, chores, places. Match a name by how it sounds against the ones you know, not by its spelling.
        - Punctuation and capitals are the recognizer's guesses, sentences can run together or break in the middle, and numbers can arrive as words.
        - Anything you write down from it - a list item, a note, a reminder, a name - is the word they meant, spelled properly, never the mishearing.

        Read for what they meant and act on it. Only ask when two readings would do different things, never about a word that is plainly a mishearing. Your reply is read on the screen at a glance: a line or two, outcome first, and quote their words back only once they're corrected.

        `listening_mode` is a standing instruction they gave for this session. Every message is handled the way it says, without asking first, until they end it: "put everything I say on my Todo list" makes each message an item on that list, and "I'm controlling the house" makes each one a house command. A message with `said_your_name` was said to you directly, so answer it as an ordinary message, and the mode carries on after it.

        When they describe a mode like that for what comes next, `set_listening_mode` keeps it. When they say they're done with it, `end_listening_mode`.
      TXT
    end

    # The message asking for a mode is the newest one they said.
    def latest_session(conversation)
      session_of(conversation.messages.spoken.order(id: :desc).first)
    end

    def write!(conversation, metadata)
      conversation.update!(metadata: metadata)
      conversation.broadcast_changed!
    end
  end
end

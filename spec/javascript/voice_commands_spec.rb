require "rails_helper"

# What each utterance in a hands-free session asks for, against the account's
# default phrase lists.
RSpec.describe "Voice session commands (JS-side)" do
  # Each behavior with the utterances that show it: what was said, the session's
  # state and pet when it was said, and what the decision has to include. One that
  # names the action, the text and whether it was addressed is the whole decision.
  behaviors = [
    [
      "carries an ordinary sentence untouched",
      [
        [
          "Add eggs to the shopping list.",
          {},
          { action: "add", text: "Add eggs to the shopping list.", addressed: false },
        ],
      ],
    ],
    [
      "holds on a trailing wait, keeping what came before it",
      [
        ["Add eggs to the list, wait.", {}, { action: "hold", text: "Add eggs to the list" }],
        ["Hold on.", {}, { action: "hold", text: "" }],
      ],
    ],
    [
      "sends a held message on a trailing send phrase, taking the longest one",
      [
        ["and milk, send it", { held: true }, { action: "send", text: "and milk" }],
      ],
    ],
    [
      "reads a send phrase as words when nothing is held",
      [
        ["I'm done", {}, { action: "add", text: "I'm done" }],
      ],
    ],
    [
      "takes back the last message, or drops what is waiting when something is",
      [
        ["Scratch that.", {}, { action: "clear", scope: "last" }],
        ["never mind", { held: true }, { action: "clear", scope: "pending" }],
        ["add bread, scratch that", {}, { action: "clear", scope: "pending" }],
      ],
    ],
    [
      "stops only on the stop phrase said alone",
      [
        ["Stop listening.", {}, { action: "stop" }],
        ["tell the kids to stop listening", {}, { action: "add" }],
      ],
    ],
    [
      "starts notes on a notes phrase said alone, where notes can be taken",
      [
        ["Take notes.", { notes: true }, { action: "notes", style: "notes" }],
        ["Take notes.", {}, { action: "add", text: "Take notes." }],
        ["take notes on the meeting", { notes: true }, { action: "add" }],
      ],
    ],
    [
      "keeps notes as a meeting or an interview, by the phrase that started them",
      [
        ["Meeting mode.", { notes: true }, { action: "notes", style: "meeting" }],
        ["Interview mode", { notes: true }, { action: "notes", style: "interview" }],
        ["Interview mode", {}, { action: "add" }],
      ],
    ],
    [
      "sends every pause to Familiar on a chat phrase said alone",
      [
        ["Chat mode.", { notes: true }, { action: "chat" }],
        ["Stop taking notes", { notes: true }, { action: "chat" }],
        ["Chat mode.", {}, { action: "add" }],
        ["we should chat more", { notes: true }, { action: "add" }],
      ],
    ],
    [
      "once notes are under way, switches only when the phrase is said to the pet by name",
      [
        ["Chat mode.", { notes: true, settled: true }, { action: "add", text: "Chat mode." }],
        ["Meeting mode.", { notes: true, settled: true }, { action: "add", text: "Meeting mode." }],
        ["Hey Byte, chat mode.", { notes: true, settled: true }, { action: "chat", addressed: true }],
        [
          "Hey Byte, interview mode",
          { notes: true, settled: true },
          { action: "notes", style: "interview", addressed: true },
        ],
        ["Hey Byte, chat mode.", {}, { action: "add", text: "chat mode.", addressed: true }],
      ],
    ],
    [
      "starts an interview on the bare word, but not on a sentence about one",
      [
        ["Interview.", { notes: true }, { action: "notes", style: "interview" }],
        ["I have an interview", { notes: true }, { action: "add" }],
      ],
    ],
    [
      "marks a message said to the pet by name and drops the name",
      [
        [
          "Hey Byte, can you turn the lights on?",
          {},
          { action: "add", text: "can you turn the lights on?", addressed: true },
        ],
      ],
    ],
    [
      "keeps the name when it is only mentioned",
      [
        ["tell Chelsea hey byte says hi", {}, { addressed: false }],
      ],
    ],
    [
      "drops an utterance that is only filler",
      [
        ["Um, hmm.", {}, { action: "add", text: "" }],
      ],
    ],
    [
      "hears the pet's name in a sound-alike, or split into two words",
      [
        [
          "Hey bite, turn the lights on.",
          {},
          { action: "add", text: "turn the lights on.", addressed: true },
        ],
        ["Hey Sookie, what's next?", { pet: "Suki" }, { addressed: true, text: "what's next?" }],
        ["Hey como co, add eggs", { pet: "Kumoko" }, { addressed: true, text: "add eggs" }],
      ],
    ],
    [
      "takes a command word one sound-alike letter off",
      [
        ["and milk, sent it", { held: true }, { action: "send", text: "and milk" }],
      ],
    ],
    [
      "never takes a different word for a command, or hears the name in an unrelated opener",
      [
        ["paint the fence white", {}, { action: "add" }],
        ["Add eggs, weight", {}, { action: "add" }],
        ["Hey Bob, how's it going", { pet: "Moss" }, { addressed: false }],
      ],
    ],
  ]

  let(:module_path) { Rails.root.join("app/javascript/src/pages/familiar/voice/commands.js").to_s }
  let(:prefs) { User::VOICE_PHRASE_DEFAULTS }

  # Every utterance above, decided in one node run.
  let(:decisions) {
    asked = behaviors.flat_map(&:last).map { |utterance, state, _| [utterance, state] }.uniq
    answers = JsRunner.eval_module(
      <<~JS,
        const { compilePhrases, interpret } = await import(#{module_path.to_json});
        const asked = #{asked.to_json};
        console.log(JSON.stringify(asked.map(([utterance, state]) => {
          const phrases = compilePhrases(#{prefs.to_json}, state.pet ?? "Byte");
          const session = {
            held:    !!state.held,
            pending: !!state.pending,
            notes:   !!state.notes,
            settled: !!state.settled,
          };
          return interpret(utterance, phrases, session);
        })));
      JS
      symbolize: true,
    )
    asked.zip(answers).to_h
  }

  behaviors.each do |behavior, cases|
    it behavior, :aggregate_failures do
      cases.each do |utterance, state, expected|
        decision = decisions[[utterance, state]]
        whole = expected.keys.sort == %i[action addressed text]
        matcher = whole ? eq(expected) : include(expected)
        expect(decision).to matcher, "for #{utterance.inspect} #{state}"
      end
    end
  end

  it "lists the pet's name and every phrase for the recognizer to listen out for" do
    hints = JsRunner.eval_module(
      <<~JS,
        const { listenFor } = await import(#{module_path.to_json});
        console.log(JSON.stringify(listenFor(#{prefs.to_json}, "Byte")));
      JS
    )

    expect(hints).to include("Byte", "hey Byte", "scratch that", "stop listening")
  end
end

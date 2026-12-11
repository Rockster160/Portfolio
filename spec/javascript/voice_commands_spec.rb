require "rails_helper"

# What each utterance in a hands-free session asks for, against the account's
# default phrase lists.
RSpec.describe "Voice session commands (JS-side)" do
  let(:module_path) { Rails.root.join("app/javascript/src/pages/familiar/voice/commands.js").to_s }
  let(:prefs) { User::VOICE_PHRASE_DEFAULTS }

  def decide(utterance, held: false, pending: false, notes: false, pet: "Byte")
    JsRunner.eval_module(<<~JS, symbolize: true)
      const { compilePhrases, interpret } = await import(#{module_path.to_json});
      const phrases = compilePhrases(#{prefs.to_json}, #{pet.to_json});
      const state = { held: #{held}, pending: #{pending}, notes: #{notes} };
      console.log(JSON.stringify(interpret(#{utterance.to_json}, phrases, state)));
    JS
  end

  it "carries an ordinary sentence untouched" do
    expect(decide("Add eggs to the shopping list.")).to eq(
      action: "add", text: "Add eggs to the shopping list.", addressed: false,
    )
  end

  it "holds on a trailing wait, keeping what came before it" do
    expect(decide("Add eggs to the list, wait.")).to include(action: "hold", text: "Add eggs to the list")
  end

  it "holds on a wait said alone" do
    expect(decide("Hold on.")).to include(action: "hold", text: "")
  end

  it "sends a held message on a trailing send phrase, taking the longest one" do
    expect(decide("and milk, send it", held: true)).to include(action: "send", text: "and milk")
  end

  it "reads a send phrase as words when nothing is held" do
    expect(decide("I'm done")).to include(action: "add", text: "I'm done")
  end

  it "takes back the last message when nothing is waiting" do
    expect(decide("Scratch that.")).to include(action: "clear", scope: "last")
  end

  it "drops what is waiting when something is" do
    expect(decide("never mind", held: true)).to include(action: "clear", scope: "pending")
    expect(decide("add bread, scratch that")).to include(action: "clear", scope: "pending")
  end

  it "stops only on the stop phrase said alone" do
    expect(decide("Stop listening.")).to include(action: "stop")
    expect(decide("tell the kids to stop listening")).to include(action: "add")
  end

  it "starts notes on a notes phrase said alone, where notes can be taken" do
    expect(decide("Take notes.", notes: true)).to include(action: "notes")
    expect(decide("Take notes.")).to include(action: "add", text: "Take notes.")
    expect(decide("take notes on the meeting", notes: true)).to include(action: "add")
  end

  it "keeps notes as a meeting or an interview, by the phrase that started them" do
    expect(decide("Meeting mode.", notes: true)).to include(action: "notes", style: "meeting")
    expect(decide("Interview mode", notes: true)).to include(action: "notes", style: "interview")
    expect(decide("Take notes.", notes: true)).to include(action: "notes", style: "notes")
    expect(decide("Interview mode")).to include(action: "add")
  end

  it "starts an interview on the bare word, but not on a sentence about one" do
    expect(decide("Interview.", notes: true)).to include(action: "notes", style: "interview")
    expect(decide("I have an interview", notes: true)).to include(action: "add")
  end

  it "marks a message said to the pet by name and drops the name" do
    expect(decide("Hey Byte, can you turn the lights on?")).to eq(
      action: "add", text: "can you turn the lights on?", addressed: true,
    )
  end

  describe "words the recognizer got slightly wrong" do
    it "hears the pet's name in a sound-alike" do
      expect(decide("Hey bite, turn the lights on.")).to eq(
        action: "add", text: "turn the lights on.", addressed: true,
      )
      expect(decide("Hey Sookie, what's next?", pet: "Suki")).to include(addressed: true, text: "what's next?")
    end

    it "hears a name the recognizer split into two words" do
      expect(decide("Hey como co, add eggs", pet: "Kumoko")).to include(addressed: true, text: "add eggs")
    end

    it "takes a command word one sound-alike letter off" do
      expect(decide("and milk, sent it", held: true)).to include(action: "send", text: "and milk")
    end

    it "never takes a different word for a command" do
      expect(decide("paint the fence white")).to include(action: "add")
      expect(decide("Add eggs, weight")).to include(action: "add")
    end

    it "never hears the name in an unrelated opener" do
      expect(decide("Hey Bob, how's it going", pet: "Moss")).to include(addressed: false)
    end
  end

  it "lists the pet's name and every phrase for the recognizer to listen out for" do
    hints = JsRunner.eval_module(<<~JS)
      const { listenFor } = await import(#{module_path.to_json});
      console.log(JSON.stringify(listenFor(#{prefs.to_json}, "Byte")));
    JS

    expect(hints).to include("Byte", "hey Byte", "scratch that", "stop listening")
  end

  it "drops an utterance that is only filler" do
    expect(decide("Um, hmm.")).to include(action: "add", text: "")
  end

  it "keeps the name when it is only mentioned" do
    expect(decide("tell Chelsea hey byte says hi")).to include(addressed: false)
  end
end

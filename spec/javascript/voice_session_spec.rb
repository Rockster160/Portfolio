require "rails_helper"

# The hands-free session in notes, driven by a fake recognizer: what it hears
# becomes lines saved to the notes.
RSpec.describe "Voice session notes (JS-side)" do
  let(:session_module) { Rails.root.join("app/javascript/src/pages/familiar/voice/session.js").to_s }

  # `steps` is the JS run once interview mode is on: `say(text, runs)`,
  # `wait(ms)`, `hide()`, `stopped(error)` for the app's listener giving out,
  # `voice` itself, and `cuts`, how many times the page ended a line.
  #
  # `stored` is the browser's storage as the page finds it on load, and
  # `start: false` leaves starting to the page itself. `pressed` is a button on
  # the Mac's call ask waiting for the page, and `endCall()` the call ending.
  def run(steps, stored: {}, start: true, pressed: nil, metadata: {})
    JsRunner.eval_module(
      <<~JS,
        // The session runs on pauses of hundreds of milliseconds, so its clock is
        // mocked: `wait` moves time forward in small steps and lets each step's
        // promises settle, which is the order a real clock would run them in.
        import { mock } from "node:test";
        mock.timers.enable({ apis: ["setTimeout", "setInterval", "Date"], now: Date.now() });

        const el = () => {
          const node = {
            hidden: false, textContent: "", children: [], value: "",
            classList: { toggle() {} },
            replaceChildren(...kids) { node.children = kids; },
            append(...kids) { node.children.push(...kids); },
            setAttribute() {}, addEventListener() {}, dispatchEvent() {},
            querySelector: () => el(),
          };
          return node;
        };
        const listeners = {};
        const documentListeners = {};
        let cuts = 0;
        const calls = [];
        globalThis.window = {
          FamiliarNative: true,
          addEventListener(name, fn) { (listeners[name] ||= []).push(fn); },
          removeEventListener() {},
          webkit: { messageHandlers: { familiar: { postMessage: ({ name, args }) => {
            if (name === "voiceCut") cuts += 1;
            if (name === "voiceCall") {
              const style = globalThis.pressedCall;
              globalThis.pressedCall = null;
              return Promise.resolve(style);
            }
            calls.push({ name, session: args?.session ?? null, style: args?.style ?? null });
            return Promise.resolve();
          } } } },
        };
        globalThis.document = {
          hidden: false,
          addEventListener(name, fn) { (documentListeners[name] ||= []).push(fn); },
          createElement: () => el(),
          createTextNode: (text) => ({ text }),
        };
        const store = #{stored.to_json};
        globalThis.localStorage = {
          getItem: (key) => store[key] ?? null,
          setItem: (key, value) => { store[key] = value; },
          removeItem: (key) => { delete store[key]; },
        };
        globalThis.navigator = {};
        globalThis.pressedCall = #{pressed.to_json};
        globalThis.threadMetadata = #{metadata.to_json};

        const { initVoice } = await import(#{session_module.to_json});
        const lines = [];
        const saves = [];
        const finished = [];
        const sent = [];
        const voice = initVoice({
          composer: el(), input: el(), avatar: el(), panel: el(),
          prefs: {
            interview: ["interview mode"],
            chat:      ["chat mode"],
            stop:      ["stop listening"],
            address:   ["hey {name}"],
            pause_ms:  300,
          },
          conversation: () => ({ familiar_name: "Byte", mode: "familiar", metadata: globalThis.threadMetadata }),
          send: async (body) => { sent.push(body); return { id: 1 }; },
          withdraw: async () => ({ withdrawn: false }),
          notes: {
            add: async (entry) => {
              lines.push(entry.text);
              saves.push({ line: entry.line, text: entry.text, partial: !!entry.partial });
              return { id: 9 };
            },
            undo: async () => ({}),
            finish: async (session) => { finished.push(session); return {}; },
          },
        });
        const say = (text, runs = null) => {
          (listeners["familiar:voice"] || []).forEach((fn) => fn({ detail: { type: "partial", text, runs } }));
        };
        const settle = () => new Promise((resolve) => setImmediate(resolve));
        const wait = async (ms) => {
          for (let elapsed = 0; elapsed < ms; elapsed += 10) {
            mock.timers.tick(10);
            await settle();
          }
        };
        const hide = () => {
          document.hidden = true;
          documentListeners.visibilitychange.forEach((fn) => fn());
        };
        const endCall = () => {
          (listeners["familiar:call"] || []).forEach((fn) => fn({ detail: { type: "end" } }));
        };
        const stopped = (error) => {
          (listeners["familiar:voice"] || []).forEach((fn) => fn({ detail: { type: "stopped", error } }));
        };

        if (#{start}) {
          await voice.toggle();
          say("Interview mode");
          await wait(400);
        }
        #{steps}
        await wait(50);
        const beforeStop = lines.slice();
        const savesBeforeStop = saves.slice();
        console.log(JSON.stringify({
          beforeStop, saves: savesBeforeStop, calls, cuts, finished, sent, active: voice.active,
          cutsAtTurn: globalThis.cutsAtTurn ?? null,
        }));
      JS
      symbolize: true,
    )
  end

  it "ends a line at a pause while the phone keeps relabeling who said it" do
    result = run(
      <<~JS,
        const heard = cuts;
        say("Tell me about scaling.", [{ speaker: 1, text: "Tell me about scaling." }]);
        for (let i = 0; i < 10 && cuts === heard; i++) {
          await wait(100);
          say("Tell me about scaling.", [{ speaker: i % 2 + 1, text: "Tell me about scaling." }]);
        }
      JS
    )

    expect(result[:beforeStop]).to eq(["Tell me about scaling."])
  end

  it "saves a line every few seconds while it's still being said, under one id" do
    result = run(
      <<~JS,
        const words = [];
        for (let i = 0; i < 28; i++) {
          words.push(`word${i}`);
          say(words.join(" "));
          await wait(200);
        }
      JS
    )

    expect(result[:saves]).to be_present
    expect(result[:saves]).to all(include(partial: true))
    expect(result[:saves].pluck(:line).uniq.size).to eq(1)
    expect(result[:saves].first[:text]).to start_with("word0 word1")
  end

  it "keeps a long line as it was when the recognizer starts over mid-line" do
    result = run(
      <<~JS,
        say("So the job runner we built handled about forty thousand jobs a day");
        await wait(100);
        say("and then");
        await wait(400);
      JS
    )

    expect(result[:beforeStop]).to eq(
      ["So the job runner we built handled about forty thousand jobs a day", "and then"],
    )
  end

  it "ends a line when someone else starts talking, without cutting off the recognizer" do
    result = run(
      <<~JS,
        const before = cuts;
        say("Tell me about scaling", [{ speaker: 1, text: "Tell me about scaling" }]);
        await wait(100);
        say("Tell me about scaling Sure, the job runner", [
          { speaker: 1, text: "Tell me about scaling" },
          { speaker: 2, text: "Sure, the job runner" },
        ]);
        await wait(100);
        globalThis.cutsAtTurn = cuts - before;
        say("Tell me about scaling Sure, the job runner handled it", [
          { speaker: 1, text: "Tell me about scaling" },
          { speaker: 2, text: "Sure, the job runner handled it" },
        ]);
        await wait(400);
      JS
    )

    expect(result[:beforeStop]).to eq(["Tell me about scaling", "Sure, the job runner handled it"])
    expect(result[:saves].pluck(:line).uniq.size).to eq(2)
    expect(result[:cutsAtTurn]).to eq(0)
  end

  it "doesn't end a line for a word or two from someone else" do
    result = run(
      <<~JS,
        say("So we sharded it mm-hm", [
          { speaker: 1, text: "So we sharded it" },
          { speaker: 2, text: "mm-hm" },
        ]);
        await wait(400);
      JS
    )

    expect(result[:beforeStop]).to eq(["So we sharded it mm-hm"])
  end

  it "records while taking notes and stops recording when they stop" do
    result = run(
      <<~JS,
        voice.stop();
      JS
    )

    names = result[:calls].pluck(:name)
    record = result[:calls].reverse.find { |call| call[:name] == "voiceRecord" }
    expect(record).to include(style: "interview", session: be_present)
    expect(names.rindex("voiceRecordStop")).to be > names.rindex("voiceRecord")
  end

  it "takes notes from the moment listening starts", :aggregate_failures do
    result = run(
      <<~JS,
        await voice.toggle();
        say("Ask Speaker 2 where the baby soaps are");
        await wait(400);
      JS
      start: false,
    )

    expect(result[:beforeStop]).to eq(["Ask Speaker 2 where the baby soaps are"])
    expect(result[:sent]).to be_empty
    expect(result[:calls]).to include(include(name: "voiceRecord", style: "notes"))
  end

  it "sends each pause to Familiar when a chat phrase is the first thing said", :aggregate_failures do
    result = run(
      <<~JS,
        await voice.toggle();
        say("Chat mode");
        await wait(400);
        say("Turn on the office light");
        await wait(400);
      JS
      start: false,
    )

    expect(result[:beforeStop]).to be_empty
    expect(result[:sent]).to eq(["Turn on the office light"])
  end

  it "keeps a chat phrase alone mid-notes as notes, but switches when said by name", :aggregate_failures do
    result = run(
      <<~JS,
        await voice.toggle();
        say("Pick up the soaps");
        await wait(400);
        say("Chat mode");
        await wait(400);
        say("Hey Byte, chat mode");
        await wait(400);
        say("Turn on the office light");
        await wait(400);
      JS
      start: false,
    )

    expect(result[:beforeStop]).to eq(["Pick up the soaps", "Chat mode"])
    expect(result[:finished].length).to eq(1)
    expect(result[:sent]).to eq(["Turn on the office light"])
  end

  it "switches on a chat phrase said in the pause after the Familiar's name", :aggregate_failures do
    result = run(
      <<~JS,
        await voice.toggle();
        say("Pick up the soaps");
        await wait(400);
        say("Hey Byte");
        await wait(400);
        say("Chat mode");
        await wait(400);
        say("Turn on the office light");
        await wait(400);
      JS
      start: false,
    )

    expect(result[:beforeStop]).to eq(["Pick up the soaps"])
    expect(result[:sent]).to eq(["Turn on the office light"])
  end

  it "sends each pause to Familiar once Familiar sets a mode for this session", :aggregate_failures do
    result = run(
      <<~JS,
        await voice.toggle();
        const session = calls.find((call) => call.name === "voiceRecord").session;
        globalThis.threadMetadata = { listening_mode: { instruction: "Put everything on Todo", label: "Todo", session } };
        voice.onConversation();
        say("Bananas");
        await wait(400);
      JS
      start: false,
    )

    expect(result[:sent]).to eq(["Bananas"])
    expect(result[:finished].length).to eq(1)
  end

  it "starts as chat when a mode set from a typed message is already on" do
    result = run(
      <<~JS,
        await voice.toggle();
        say("Bananas");
        await wait(400);
      JS
      start:    false,
      metadata: { listening_mode: { instruction: "Put everything on Todo", label: "Todo" } },
    )

    expect(result[:sent]).to eq(["Bananas"])
  end

  it "takes a call pressed as a meeting as notes, and ends them when the call ends", :aggregate_failures do
    result = run(
      <<~JS,
        await wait(50);
        endCall();
        await wait(50);
      JS
      start:   false,
      pressed: "meeting",
    )

    names = result[:calls].pluck(:name)
    record = result[:calls].find { |call| call[:name] == "voiceRecord" }
    expect(record).to include(style: "meeting", session: be_present)
    expect(names.index("voiceRecordStop")).to be > names.index("voiceRecord")
    expect(result[:finished]).to eq([record[:session]])
    expect(result[:active]).to be(false)
  end

  it "records a call pressed as chat without taking notes", :aggregate_failures do
    result = run(
      <<~JS,
        await wait(50);
        endCall();
        await wait(50);
      JS
      start:   false,
      pressed: "chat",
    )

    record = result[:calls].find { |call| call[:name] == "voiceRecord" }
    expect(record).to include(style: "chat")
    expect(result[:calls].pluck(:name)).to include("voiceRecordStop")
    expect(result[:finished]).to be_empty
    expect(result[:active]).to be(false)
  end

  it "listens again by itself when the app's listener gives out in notes" do
    result = run(
      <<~JS,
        stopped("Speech recognition isn't available right now.");
        await wait(1300);
        say("Still here");
        await wait(400);
      JS
    )

    expect(result[:active]).to be(true)
    expect(result[:calls].count { |call| call[:name] == "voiceStart" }).to eq(2)
    expect(result[:beforeStop]).to eq(["Still here"])
    interview = result[:calls].index { |call| call[:name] == "voiceRecord" && call[:style] == "interview" }
    expect(result[:calls].drop(interview).pluck(:name)).not_to include("voiceRecordStop")
  end

  it "picks notes a reload cut off back up, in the same session, without finishing them" do
    open = { session: "s-left", style: "interview", at: (Time.current.to_f * 1000).to_i }
    result = run(
      <<~JS,
        await wait(100);
        say("And that's the team");
        await wait(400);
      JS
      stored: { "familiar-voice-notes-open" => open.to_json },
      start:  false,
    )

    expect(result[:active]).to be(true)
    expect(result[:finished]).to be_empty
    expect(result[:calls]).to include(include(name: "voiceRecord", session: "s-left", style: "interview"))
    expect(result[:beforeStop]).to eq(["And that's the team"])
  end

  it "finishes notes that were stopped, or left too long, instead of picking them up" do
    stale = { session: "s-old", style: "meeting", at: 1.hour.ago.to_i * 1000 }
    result = run(
      "await wait(50);",
      stored: { "familiar-voice-notes-open" => stale.to_json },
      start:  false,
    )
    stopped = run(
      "await wait(50);",
      stored: { "familiar-voice-notes-open" => { session: "s-done", finishing: true }.to_json },
      start:  false,
    )

    expect(result).to include(active: false, finished: ["s-old"])
    expect(result[:calls].pluck(:name)).to include("voiceRecordStop")
    expect(stopped).to include(active: false, finished: ["s-done"])
  end

  it "saves what was heard when the app leaves the screen mid-line" do
    result = run(
      <<~JS,
        say("Half a thought about the");
        hide();
      JS
    )

    expect(result[:beforeStop]).to eq(["Half a thought about the"])
  end
end

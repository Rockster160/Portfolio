require "rails_helper"

# The hands-free session in notes, driven by a fake recognizer: what it hears
# becomes lines saved to the notes.
RSpec.describe "Voice session notes (JS-side)" do
  let(:bundle) {
    out = Rails.root.join("tmp/spec_voice_session.mjs").to_s
    source = Rails.root.join("app/javascript/src/pages/byte/voice/session.js").to_s
    esbuild = Rails.root.join("node_modules/.bin/esbuild").to_s
    _, stderr, status = Open3.capture3(
      esbuild,
      source,
      "--bundle",
      "--format=esm",
      "--log-level=error",
      "--outfile=#{out}",
    )
    raise "esbuild failed: #{stderr}" unless status.success?

    out
  }

  # `steps` is the JS run once interview mode is on: `say(text, runs)`,
  # `wait(ms)`, `hide()`, and `cuts`, how many times the page ended a line.
  def run(steps)
    JsRunner.eval_module(
      <<~JS,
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
        globalThis.window = {
          BuddyNative: true,
          addEventListener(name, fn) { (listeners[name] ||= []).push(fn); },
          removeEventListener() {},
          webkit: { messageHandlers: { buddy: { postMessage: ({ name }) => {
            if (name === "voiceCut") cuts += 1;
            return Promise.resolve();
          } } } },
        };
        globalThis.document = {
          hidden: false,
          addEventListener(name, fn) { (documentListeners[name] ||= []).push(fn); },
          createElement: () => el(),
          createTextNode: (text) => ({ text }),
        };
        globalThis.localStorage = { getItem: () => null, setItem() {}, removeItem() {} };
        globalThis.navigator = {};

        const { initVoice } = await import(#{bundle.to_json});
        const lines = [];
        const voice = initVoice({
          composer: el(), input: el(), avatar: el(), panel: el(),
          prefs: { interview: ["interview mode"], stop: ["stop listening"], pause_ms: 300 },
          conversation: () => ({ buddy_name: "Byte", mode: "buddy" }),
          send: async () => ({ id: 1 }),
          withdraw: async () => ({ withdrawn: false }),
          notes: {
            add: async (entry) => { lines.push(entry.text); return { id: 9 }; },
            undo: async () => ({}),
            finish: async () => ({}),
          },
        });
        const say = (text, runs = null) => {
          (listeners["buddy:voice"] || []).forEach((fn) => fn({ detail: { type: "partial", text, runs } }));
        };
        const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
        const hide = () => {
          document.hidden = true;
          documentListeners.visibilitychange.forEach((fn) => fn());
        };

        await voice.toggle();
        say("Interview mode");
        await wait(400);
        #{steps}
        await wait(50);
        const beforeStop = lines.slice();
        console.log(JSON.stringify({ beforeStop }));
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

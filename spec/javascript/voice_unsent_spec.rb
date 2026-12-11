require "rails_helper"

# Lines of voice notes waiting on the server, kept in the browser until saved.
RSpec.describe "Voice notes kept until saved (JS-side)" do
  let(:module_path) { Rails.root.join("app/javascript/src/pages/familiar/voice/unsent.js").to_s }
  let(:lines) {
    [
      { line: "a", session: "s", text: "one" },
      { line: "b", session: "s", text: "two" },
    ]
  }

  # `answers` is what each save does in turn: "ok", "fail" or 404.
  def run(lines, answers, take_back: nil)
    JsRunner.eval_module(<<~JS, symbolize: true)
      const store = {};
      globalThis.localStorage = {
        getItem: (key) => store[key] ?? null,
        setItem: (key, value) => { store[key] = value; },
        removeItem: (key) => { delete store[key]; },
      };
      const { keepLine, sendUnsent, takeBackLine, unsentLines } = await import(#{module_path.to_json});
      #{lines.to_json}.forEach((line) => keepLine(line));
      const takenBack = #{take_back.to_json} ? takeBackLine(#{take_back.to_json})?.text ?? null : null;
      const answers = #{answers.to_json};
      const sent = [];
      const add = async (entry) => {
        const answer = answers.shift() ?? "ok";
        if (answer === 404) throw Object.assign(new Error("gone"), { status: 404 });
        if (answer === "fail") throw new Error("offline");
        sent.push(entry.text);
      };
      const done = await sendUnsent(add, { retryMs: [0, 0] });
      console.log(JSON.stringify({
        done, sent, takenBack,
        left: unsentLines().map((entry) => entry.text),
        stored: JSON.parse(store[#{"familiar-voice-notes-unsent".to_json}] || "[]").length,
      }));
    JS
  end

  it "sends what's kept in order and keeps nothing after" do
    expect(run(lines, [])).to eq(done: true, sent: ["one", "two"], takenBack: nil, left: [], stored: 0)
  end

  it "tries a line again before giving up, and holds the rest behind it" do
    expect(run(lines, ["fail", "ok", "fail", "fail", "fail"])).to include(
      done: false, sent: ["one"], left: ["two"], stored: 1,
    )
  end

  it "drops a line with nowhere to go rather than holding everything up" do
    expect(run(lines, [404])).to include(done: true, sent: ["two"], left: [])
  end

  it "takes back the last line said before it ever went" do
    expect(run(lines, [], take_back: "s")).to include(takenBack: "two", sent: ["one"])
  end

  it "keeps only the latest words of a line saved again, in its first place" do
    again = [*lines, { line: "a", session: "s", text: "one and more" }]

    expect(run(again, [])).to include(sent: ["one and more", "two"], left: [])
  end

  it "still sends newer words for a line that arrived while its older words were on the way" do
    result = JsRunner.eval_module(
      <<~JS,
        globalThis.localStorage = { getItem: () => null, setItem() {}, removeItem() {} };
        const { keepLine, sendUnsent, unsentLines } = await import(#{module_path.to_json});
        keepLine({ line: "a", session: "s", text: "Tell me" });
        const sent = [];
        const add = async (entry) => {
          if (entry.text === "Tell me") keepLine({ line: "a", session: "s", text: "Tell me more" });
          sent.push(entry.text);
        };
        await sendUnsent(add, { retryMs: [] });
        const left = unsentLines().map((entry) => entry.text);
        await sendUnsent(add, { retryMs: [] });
        console.log(JSON.stringify({ sent, left }));
      JS
      symbolize: true,
    )

    expect(result).to eq(sent: ["Tell me", "Tell me more"], left: ["Tell me more"])
  end
end

require "rails_helper"

# What's tapped during a game reaches the server however the taps line up with
# the requests carrying them.
RSpec.describe "Games offline queue" do
  let(:preamble) {
    <<~JS
      const stored = {};
      globalThis.localStorage = {
        getItem: (key) => stored[key] ?? null,
        setItem: (key, value) => { stored[key] = value; },
      };
      const requests = [];
      globalThis.fetch = (url, opts) => new Promise((resolve, reject) => {
        requests.push({ scores: JSON.parse(opts.body).scores.map((s) => s.delta), resolve, reject });
      });
      const queue = await import(#{Rails.root.join("app/javascript/src/pages/games/offline_queue.js").to_s.to_json});
      const score = (delta) => queue.enqueue({ kind: "score", play_client_uuid: "a-b", payload: { delta } });
      const flush = () => queue.flushQueue({ csrfToken: "" });
      const settle = () => new Promise((resolve) => setTimeout(resolve, 5));
      const ok = { ok: true, status: 200 };
      const report = (extra = {}) => process.stdout.write(JSON.stringify({
        sent: requests.map((r) => r.scores), pending: queue.pendingCount("a-b"), ...extra,
      }));
    JS
  }

  def run(script)
    JsRunner.eval_module("#{preamble}\n#{script}", symbolize: true)
  end

  it "sends a score added while an earlier one is still going out" do
    result = run(<<~JS)
      score(3);
      const done = flush();
      score(5);
      requests[0].resolve(ok);
      await settle();
      requests[1]?.resolve(ok);
      await done;
      report();
    JS

    expect(result).to eq({ sent: [[3], [5]], pending: 0 })
  end

  it "makes a flush asked for mid-send wait for what was added since" do
    result = run(<<~JS)
      score(3);
      flush();
      score(5);
      let finished = false;
      const second = flush().then(() => { finished = true; });
      requests[0].resolve(ok);
      await settle();
      const early = finished;
      requests[1].resolve(ok);
      await second;
      report({ early });
    JS

    expect(result).to eq({ sent: [[3], [5]], pending: 0, early: false })
  end

  it "keeps everything when the send fails, and sends it all next time" do
    result = run(<<~JS)
      score(3);
      const failing = flush();
      score(5);
      requests[0].reject(new Error("offline"));
      await failing;
      const kept = queue.pendingCount("a-b");
      const retry = flush();
      requests[1].resolve(ok);
      await retry;
      report({ kept });
    JS

    expect(result).to eq({ sent: [[3], [3, 5]], pending: 0, kept: 2 })
  end

  it "sends and clears entries queued without an id" do
    result = run(<<~JS)
      stored["games:offline_queue:v1"] = JSON.stringify([
        { kind: "score", play_client_uuid: "a-b", payload: { delta: 7 }, queued_at: 1 },
      ]);
      const done = flush();
      requests[0].resolve(ok);
      await done;
      report();
    JS

    expect(result).to eq({ sent: [[7]], pending: 0 })
  end

  # Signed out, a page's old token is what gets refused, before anything looks at who sent it.
  it "keeps what's refused for an old token, and drops what the server won't ever take" do
    result = run(<<~JS)
      const refused = (error) => ({ ok: false, status: 422, json: async () => ({ error }) });
      score(3);
      const first = flush();
      requests[0].resolve(refused("stale_csrf"));
      await first;
      const kept = queue.pendingCount("a-b");
      const second = flush();
      requests[1].resolve(refused("no such player"));
      await second;
      report({ kept });
    JS

    expect(result).to eq({ sent: [[3], [3]], pending: 0, kept: 1 })
  end
end

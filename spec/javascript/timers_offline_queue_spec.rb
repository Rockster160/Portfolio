require "rails_helper"

# Timer presses made offline wait in the queue until the server takes them.
RSpec.describe "Timers offline queue" do
  def run(script)
    JsRunner.eval_module(<<~JS, symbolize: true)
      const stored = {};
      const storage = { getItem: (key) => stored[key] ?? null, setItem: (key, value) => { stored[key] = value; } };
      globalThis.localStorage = storage;
      globalThis.sessionStorage = storage;
      const queue = await import(#{Rails.root.join("app/javascript/src/pages/timers/offline_queue.js").to_s.to_json});
      ["start", "pause"].forEach((press) => queue.enqueue({ url: `/timers/items/1/${press}`, method: "POST" }));
      const answers = (answer) => { globalThis.fetch = async () => answer; };
      const left = async () => { await queue.flushQueue({ csrfToken: "" }); return queue.queueLength(); };
      #{script}
    JS
  end

  # Signed out, a page's old token is what gets refused, before anything looks at who sent it.
  it "keeps every press while signed out, and sends them after" do
    result = run(<<~JS)
      answers({ ok: false, status: 422, json: async () => ({ error: "stale_csrf" }) });
      const old_token = await left();
      answers({ ok: true, status: 200, redirected: true });
      const login_page = await left();
      answers({ ok: false, status: 401 });
      const refused = await left();
      answers({ ok: true, status: 200 });
      console.log(JSON.stringify({ old_token, login_page, refused, signed_in: await left() }));
    JS

    expect(result).to eq(old_token: 2, login_page: 2, refused: 2, signed_in: 0)
  end

  it "drops a press the server won't ever take" do
    result = run(<<~JS)
      answers({ ok: false, status: 422, json: async () => ({ errors: ["gone"] }) });
      console.log(JSON.stringify({ left: await left() }));
    JS

    expect(result).to eq(left: 0)
  end
end

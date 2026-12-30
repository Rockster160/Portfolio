require "rails_helper"

# How any page notices its sign-in has lapsed (support/session_check.js).
RSpec.describe "Session check" do
  let(:preamble) {
    <<~JS
      const on = {};
      let signedIn = true;
      let drawnFor = "5";
      let mode = "online";
      let status = 200;
      const asked = [];
      const said = [];
      const listen = (type, fn) => { (on[type] ||= []).push(fn); };
      const location = { origin: "https://app.test", href: "https://app.test/chores", pathname: "/chores", search: "", assign: () => {} };
      const kept = new Map([["signed_out:tried_at", String(Date.now() * 2)]]);
      globalThis.sessionStorage = { getItem: (k) => kept.get(k), setItem: (k, v) => kept.set(k, v) };
      globalThis.CustomEvent = class { constructor(type, { detail }) { this.detail = detail; } };
      class XHR { addEventListener(_, fn) { this.done = fn; } send() { this.done(); } }
      globalThis.window = {
        location, addEventListener: listen, XMLHttpRequest: XHR,
        dispatchEvent: (event) => said.push(event.detail.signedOut),
        fetch: async (url) => {
          if (mode === "offline") throw new TypeError("Failed to fetch");
          if (url !== "/signed_in") return { status, ok: status < 400, url: `https://app.test${url}` };
          asked.push(url);
          return { ok: true, status: 200, json: async () => ({ signed_in: signedIn }) };
        },
      };
      globalThis.document = {
        hidden: false, body: {}, activeElement: null, readyState: "complete", addEventListener: listen,
        documentElement:  { classList: { toggle: () => {} } },
        querySelector:    (which) => (which.includes("signed-in-user") ? { content: drawnFor } : which.includes("banner") ? {} : null),
        querySelectorAll: () => [],
      };
      Object.defineProperty(globalThis, "navigator", { configurable: true, value: {} });
      await import(#{Rails.root.join("app/javascript/src/support/session_check.js").to_s.to_json});
      const settle = () => new Promise((resolve) => setTimeout(resolve, 5));
      const get = async (url, answer) => { status = answer; await window.fetch(url).catch(() => {}); await settle(); };
      const realLater = globalThis.setTimeout;
      const later = [];
      globalThis.setTimeout = (fn, ms) => (ms > 1000 ? later.push(fn) : realLater(fn, ms));
      const report = (extra = {}) => console.log(JSON.stringify({ asked: asked.length, said, ...extra }));
    JS
  }

  def run(script) = JsRunner.eval_module("#{preamble}\n#{script}", symbolize: true)

  it "asks when anything is refused, and says so when nobody is signed in" do
    result = run(<<~JS)
      signedIn = false;
      await get("/chores/sync", 200);
      const before = asked.length;
      await get("/chores/sync", 401);
      report({ before });
    JS

    expect(result).to eq(before: 0, asked: 1, said: [true])
  end

  it "hears a refusal through XMLHttpRequest" do
    result = run(<<~JS)
      signedIn = false;
      const xhr = new window.XMLHttpRequest();
      Object.assign(xhr, { responseURL: "https://app.test/lists/5", status: 422 });
      xhr.send();
      await settle();
      report();
    JS

    expect(result).to eq(asked: 1, said: [true])
  end

  # A save that fails validation is refused too, and a page can go on being refused.
  it "says nothing when someone is signed in, and doesn't keep asking" do
    result = run(<<~JS)
      await get("/chores/items", 422);
      await get("/chores/items", 422);
      report();
    JS

    expect(result).to eq(asked: 1, said: [])
  end

  it "asks once more a little later, for a sign-in that lapsed just after an answer" do
    result = run(<<~JS)
      await get("/chores/items", 422);
      signedIn = false;
      await get("/chores/sync", 401);
      await get("/chores/sync", 401);
      later.forEach((fn) => fn());
      await settle();
      report({ waiting: later.length });
    JS

    expect(result).to eq(asked: 2, waiting: 1, said: [true])
  end

  it "takes no answer as no news" do
    result = run(<<~JS)
      await get("/chores/sync", 401);
      mode = "offline";
      document.hidden = true; on.visibilitychange.forEach((fn) => fn());
      await get("/chores/sync", 401);
      report();
    JS

    expect(result).to eq(asked: 1, said: [])
  end

  it "ignores other sites, and pages that weren't drawn for anyone" do
    result = run(<<~JS)
      signedIn = false;
      await get("https://elsewhere.test/thing", 401);
      drawnFor = "";
      await get("/chores/sync", 401);
      report();
    JS

    expect(result).to eq(asked: 0, said: [])
  end

  it "notices signing back in elsewhere on coming back to the page" do
    result = run(<<~JS)
      signedIn = false;
      await get("/chores/sync", 401);
      signedIn = true;
      for (const hidden of [true, false]) { document.hidden = hidden; on.visibilitychange.forEach((fn) => fn()); }
      await settle();
      report();
    JS

    expect(result).to eq(asked: 2, said: [true, false])
  end
end

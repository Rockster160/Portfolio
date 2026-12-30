require "rails_helper"

# What gets an app that's stuck on an old copy current again (support/arrival.js,
# support/full_reload.js).
RSpec.describe "Apps catching up" do
  def run(script)
    support = Rails.root.join("app/javascript/src/support")
    JsRunner.eval_module(script.gsub("SUPPORT", support.to_s), symbolize: true)
  end

  it "counts opening the app or coming back to it, until a touch or a reload" do
    seen = run(
      <<~JS,
        const on = {};
        const listen = (type, fn) => { (on[type] ||= []).push(fn); };
        let clock = 1e9;
        globalThis.window = { addEventListener: listen };
        globalThis.document = { hidden: false, addEventListener: listen };
        const kept = new Map();
        const storage = { getItem: (k) => kept.get(k), setItem: (k, v) => kept.set(k, v) };
        const { initArrival } = await import("SUPPORT/arrival.js");
        const arrival = initArrival({ now: () => clock, storage });
        const fire = (type) => on[type].forEach((fn) => fn());
        const away = (ms) => {
          document.hidden = true; fire("visibilitychange");
          clock += ms;
          document.hidden = false; fire("visibilitychange");
        };
        const out = { opened: arrival.justArrived() };
        clock += 11_000;
        out.a_while_later = arrival.justArrived();
        away(5_000);
        out.popped_out = arrival.justArrived();
        away(61_000);
        out.came_back = arrival.justArrived();
        fire("pointerdown");
        out.touched = arrival.justArrived();
        away(61_000);
        arrival.noteReload();
        out.reloaded_already = arrival.justArrived();
        console.log(JSON.stringify(out));
      JS
    )

    expect(seen).to eq(
      opened: true, a_while_later: false, popped_out: false, came_back: true, touched: false, reloaded_already: false
    )
  end

  it "reloads everything only once the server has the real page, and keeps what hasn't sent" do
    seen = run(
      <<~JS,
        const store = {
          "familiar:messages:v2:4": "[]", "familiar:conversations:v1": "[]", "familiar.hearth.items.4": "[]",
          "familiar:outbound_queue:v2": "[1]", "familiar:muted": "1",
        };
        Object.defineProperty(store, "removeItem", { value: (key) => { delete store[key]; } });
        globalThis.localStorage = store;
        const deleted = [];
        const went = [];
        globalThis.window = {
          location: { origin: "https://familiar.test", pathname: "/", search: "", replace: (url) => went.push(url) },
          caches: { keys: async () => ["familiar-v26", "lists-v1"], delete: async (key) => deleted.push(key) },
        };
        Object.defineProperty(globalThis, "navigator", { configurable: true, value: {} });
        const { fullReload } = await import("SUPPORT/full_reload.js");
        const answers = (body, status = 200) => { globalThis.fetch = async () => new Response(body, { status }); };
        const out = {};
        answers("<h1>Bad gateway</h1>", 502);
        out.down = await fullReload("familiar");
        answers("", 401);
        out.lapsed = await fullReload("familiar");
        answers("some other page");
        out.wrong_page = await fullReload("familiar");
        out.untouched = [Object.keys(store).length, deleted.length, went.length];
        answers('<meta name="familiar-shell" content="ok">');
        out.up = await fullReload("familiar");
        console.log(JSON.stringify({ ...out, kept: Object.keys(store), deleted, went: went.length }));
      JS
    )

    expect(seen).to eq(
      down: "unreachable", lapsed: "signed_out", wrong_page: "unreachable", untouched: [5, 0, 0], up: nil,
      kept: ["familiar:outbound_queue:v2", "familiar:muted"], deleted: ["familiar-v26"], went: 1
    )
  end

  # The pages open from kept copies, so one that stayed put would look signed in and save nothing.
  it "goes to sign in by itself, unless someone is mid-way through something or it's a wall screen" do
    seen = run(
      <<~JS,
        const on = {};
        const went = [];
        const kept = new Map();
        const state = { modal: false, kiosk: false, draft: "", keep: false };
        globalThis.sessionStorage = { getItem: (k) => kept.get(k), setItem: (k, v) => kept.set(k, v) };
        globalThis.CustomEvent = class { constructor(type) { this.type = type; } };
        globalThis.window = {
          dispatchEvent: () => {},
          location: { pathname: "/agenda/month", search: "?date=2027-01-02", assign: (url) => went.push(url) },
        };
        globalThis.document = {
          hidden: false, body: {}, activeElement: null,
          documentElement:  { classList: { toggle: () => {} } },
          addEventListener: (type, fn) => { on[type] = fn; },
          querySelector:    (which) => {
            if (which.includes("banner")) return {};
            if (which.includes("keep-open")) return state.keep || null;
            return (which.includes("kiosk") ? state.kiosk : state.modal) || null;
          },
          querySelectorAll: () => [{ offsetParent: {}, value: state.draft }],
        };
        Object.defineProperty(globalThis, "navigator", { configurable: true, value: {} });
        const { setSignedOut, signInByItself } = await import("SUPPORT/signed_out.js");
        const lapse = (over) => {
          Object.assign(state, { modal: false, kiosk: false, draft: "", keep: false }, over);
          kept.clear();
          went.length = 0;
          setSignedOut(false);
          setSignedOut(true);
          return went.length;
        };
        const out = { modal: lapse({ modal: true }), draft: lapse({ draft: "half a mess" }), wall: lapse({ kiosk: true }), unsaved_page: lapse({ keep: true }) };
        out.left_alone = lapse({ modal: true });
        state.modal = false;
        signInByItself();
        out.next_time = went.length;
        out.at_once = lapse({});
        out.to = went[0];
        signInByItself();
        out.once = went.length;
        console.log(JSON.stringify(out));
      JS
    )

    expect(seen).to eq(
      modal: 0, draft: 0, wall: 0, unsaved_page: 0, left_alone: 0, next_time: 1, at_once: 1, once: 1,
      to: "/login?return_to=%2Fagenda%2Fmonth%3Fdate%3D2027-01-02"
    )
  end
end

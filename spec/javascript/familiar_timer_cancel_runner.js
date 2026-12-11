// Drives Familiar's timer chips through a cancel and prints what the stack looked
// like at each step, as JSON for familiar_timer_cancel_spec.rb.
//
// Everything the module touches is stubbed and recorded rather than performed:
// the chips are plain objects that remember their listeners, so a cancel is one
// synthetic click on the chip's ×, and `fetch` is a script the test sets per
// step so a DELETE can be made to fail on demand.

// The module warns on a failed cancel, which is correct and which this file
// causes on purpose. Left on, the stack trace prints the whole bundled data URL.
console.warn = () => {};

const requests = [];
let fetchPlan = () => ({ ok: true, json: async () => ({}) });

globalThis.fetch = async (url, opts = {}) => {
  const method = opts.method || "GET";
  requests.push(`${method} ${url}`);
  const res = fetchPlan(url, method);
  if (res instanceof Error) throw res;
  return res;
};

globalThis.localStorage = {
  store: {},
  getItem(k) { return this.store[k] ?? null; },
  setItem(k, v) { this.store[k] = String(v); },
};

// Timers the module schedules. Held rather than run, so the runner decides when
// the cancel-failed flash clears.
const pendingTimeouts = [];

globalThis.window = {
  setInterval: () => 1,
  clearInterval: () => {},
  setTimeout: (fn) => {
    pendingTimeouts.push(fn);
    return pendingTimeouts.length;
  },
  addEventListener: () => {},
  removeEventListener: () => {},
  innerWidth:  400,
  innerHeight: 800,
};

function fakeElement(tag) {
  return {
    tag,
    className:   "",
    textContent: "",
    dataset:     {},
    listeners:   {},
    children:    [],
    style:       { setProperty() {} },
    appendChild(child) {
      child.parent = this;
      this.children.push(child);
    },
    addEventListener(name, fn) { this.listeners[name] = fn; },
    setAttribute(name, value) { this[name] = value; },
    getBoundingClientRect() { return { left: 0, top: 0, bottom: 20, width: 100, height: 80 }; },
    remove() {
      if (this.parent) this.parent.children = this.parent.children.filter((c) => c !== this);
    },
  };
}

// Recorded, not ignored: while a timer rings the module puts a capture-phase
// `pointerdown` on the document (armAck), and a tap on the chip fires BOTH that
// and the chip's own handler. Modelling only one of them would test a tap that
// doesn't happen.
const docListeners = {};

globalThis.document = {
  createElement: fakeElement,
  // Selector-aware: the alarm reads the hero's `dataset.familiarTheme` to pick a
  // face, and apiCall reads the CSRF meta. One shape can't answer both.
  querySelector: (sel) => (
    sel === "[data-familiar-hero]"
      ? { dataset: { familiarTheme: "byte" } }
      : { getAttribute: () => "csrf" }
  ),
  addEventListener: (name, fn) => { docListeners[name] = fn; },
  removeEventListener: (name) => { delete docListeners[name]; },
};
// Where a menu opened off a chip is mounted, off the page root.
const appRoot = fakeElement("div");

const container = {
  hidden:   false,
  children: [],
  set innerHTML(_v) { this.children = []; },
  get innerHTML() { return ""; },
  appendChild(child) { this.children.push(child); },
  querySelector: () => null,
  closest: () => appRoot,
};

// Bundled rather than imported directly: `timers.js` reaches for "./alarm"
// with no extension, which is what the rest of app/javascript does and what
// esbuild resolves for the real build. Node's ESM loader will not, so the
// alternative to bundling here is an extension on one import for the sake of a
// test, out of step with every other file.
const { build } = await import("esbuild");
const bundled = await build({
  entryPoints: [new URL("../../app/javascript/src/pages/familiar/timers.js", import.meta.url).pathname],
  bundle:      true,
  format:      "esm",
  write:       false,
  logLevel:    "silent",
});
const { initFamiliarTimers } = await import(
  `data:text/javascript;base64,${Buffer.from(bundled.outputFiles[0].text).toString("base64")}`
);

// A ringing timer starts the alarm, which paints Familiar's face.
const hero = { dataset: {}, setExpression() {} };
const stack = initFamiliarTimers({ container, hero, isFamiliarActiveFn: () => true });

// A running countdown with ten minutes left, as the server serializes one.
function timerPayload(over = {}) {
  return {
    id:            94,
    name:          "Quiet time",
    timer_page_id: 2,
    started_at:    new Date(Date.now() - 60_000).toISOString(),
    end_at:        new Date(Date.now() + 600_000).toISOString(),
    duration_ms:   660_000,
    ...over,
  };
}

// The same timer, past its end_at — which is what makes the chip ring. The
// countdown reaching zero is the moment, not the server's word for it, so
// `fired_at` being absent is the normal state for the first few seconds.
function ringingPayload(over = {}) {
  return timerPayload({ end_at: new Date(Date.now() - 5_000).toISOString(), ...over });
}

async function reset(payload = timerPayload()) {
  pendingTimeouts.length = 0;
  fetchPlan = (url) => ({
    ok:   true,
    json: async () => (url === "/familiar/timers" ? { page_id: 2, timers: [payload] } : {}),
  });
  await stack.hydrate();
  requests.length = 0;
}

function closeButton(chip) {
  return chip.children.find((n) => n.className === "familiar-chip-close");
}

// A press and a release in the same place, the way a browser delivers them.
function press(node, target, { from = [0, 0], to = from } = {}) {
  node.listeners.pointerdown?.({ clientX: from[0], clientY: from[1], target });
  node.listeners.click?.({
    clientX: to[0], clientY: to[1], detail: 1, target,
    stopPropagation() {}, preventDefault() {},
  });
}

// A cancel: one press on the chip's ×.
function dismiss(chip) {
  const btn = closeButton(chip);
  if (!btn) return false;

  press(btn, btn);
  return true;
}

// A tap on the chip's own body. The document's capture-phase handler runs
// first when one is armed, exactly as the browser would; `closest` finds no
// button above the target, which is what the real DOM would answer for a tap
// that missed the ×.
const body = { closest: () => null };

function tap(chip) {
  docListeners.pointerdown?.({ clientX: 0, pointerId: 1 });
  press(chip, body);
}

// The same press with the finger travelling: a drag, or a scroll that began on
// a chip. It used to pause the timer.
function drag(chip) {
  docListeners.pointerdown?.({ clientX: 0, pointerId: 1 });
  press(chip, body, { from: [0, 0], to: [60, 0] });
}

const view = () => container.children.map((c) => ({
  id:      c.dataset.timerId,
  pending: c.dataset.pending ?? null,
  wired:   Boolean(c.listeners.click),
  closes:  Boolean(closeButton(c)),
}));

const out = {};

// ---- the × itself ----------------------------------------------------------
await reset();
out.close_label = closeButton(container.children[0])?.textContent ?? null;
out.close_aria = closeButton(container.children[0])?.["aria-label"] ?? null;

// ---- the DELETE never lands ----------------------------------------------
// Prod timer 94: swiped away, gone from the corner, and it rang an hour later.
fetchPlan = () => new Error("offline");
dismiss(container.children[0]);
await new Promise((r) => setTimeout(r, 0));
out.failed_requests = [...requests];
out.after_failed_cancel = view();
// The flash is temporary; the chip underneath is not.
pendingTimeouts.forEach((fn) => fn());
out.after_flash_clears = view();

// ---- the DELETE lands ------------------------------------------------------
await reset();
fetchPlan = () => ({ ok: true, json: async () => ({}) });
dismiss(container.children[0]);
await new Promise((r) => setTimeout(r, 0));
out.ok_requests = [...requests];
out.after_ok_cancel = view();

// ---- while it is still in the air -----------------------------------------
await reset();
let release = null;
fetchPlan = () => ({
  ok:   true,
  json: () => new Promise((r) => { release = () => r({}); }),
});
dismiss(container.children[0]);
await new Promise((r) => setTimeout(r, 0));
out.in_flight = view();
// The × comes off a chip that is already going, so there is nothing to press a
// second time and no second DELETE to send.
requests.length = 0;
out.second_cancel = dismiss(container.children[0]);
out.second_cancel_requests = [...requests];
release?.();
await new Promise((r) => setTimeout(r, 0));
out.after_release = view();

// ---- a drag is not a tap ---------------------------------------------------
// Rocco, 17 Sep: "A drag on it should not be counted as a click."
await reset();
fetchPlan = () => ({ ok: true, json: async () => timerPayload({ paused_at: new Date().toISOString() }) });
drag(container.children[0]);
await new Promise((r) => setTimeout(r, 0));
out.after_drag_requests = [...requests];

// ---- tapping a chip that is RINGING ---------------------------------------
// It used to pause, which left a countdown with nowhere to go parked at zero.
//
// The ring ARRIVES here, by broadcast: the countdown crossing zero while
// somebody is looking at it.
await reset();
fetchPlan = () => ({ ok: true, json: async () => ({}) });
stack.applyBroadcast({ data: { timer: ringingPayload() } });
out.ringing_state = view();
out.ack_armed_while_ringing = Object.keys(docListeners);
tap(container.children[0]);
await new Promise((r) => setTimeout(r, 0));
out.ringing_tap_requests = [...requests];
out.after_ringing_tap = view();

// Once the server has stamped `fired_at` the ack has something to confirm, so
// BOTH calls go out. The chip still has to end up gone: a confirm landing
// after the cancel must not put it back, which is the shape that resurrects a
// chip nobody is expecting.
await reset();
fetchPlan = (url) => ({
  ok:   true,
  json: async () => (
    url.endsWith("/confirm")
      ? { ...timerPayload(), started_at: null, end_at: null, confirmed_at: new Date().toISOString() }
      : {}
  ),
});
stack.applyBroadcast({
  data: { timer: ringingPayload({ fired_at: new Date(Date.now() - 1_000).toISOString() }) },
});
tap(container.children[0]);
await new Promise((r) => setTimeout(r, 0));
out.fired_tap_requests = [...requests].sort();
out.after_fired_tap = view();

// ---- a ring found on loading ----------------------------------------------
// Loading the page (or a socket reconnecting) is nobody tapping: a timer that
// went off and was never acknowledged rings, and waits for a tap.
pendingTimeouts.length = 0;
fetchPlan = (url) => ({
  ok:   true,
  json: async () => (
    url === "/familiar/timers"
      ? { page_id: 2, timers: [ringingPayload({ fired_at: new Date(Date.now() - 1_000).toISOString() })] }
      : {}
  ),
});
requests.length = 0;
await stack.hydrate();
await new Promise((r) => setTimeout(r, 0));
out.hydrated_ring_requests = [...requests];
out.hydrated_ack_armed = Object.keys(docListeners);
fetchPlan = () => ({ ok: true, json: async () => ({ ...timerPayload(), started_at: null, end_at: null }) });
docListeners.pointerdown?.({ target: {} });
await new Promise((r) => setTimeout(r, 0));
out.hydrated_tap_requests = [...requests];

// ---- tapping a chip that is still COUNTING --------------------------------
await reset();
fetchPlan = () => ({ ok: true, json: async () => timerPayload({ paused_at: new Date().toISOString() }) });
tap(container.children[0]);
await new Promise((r) => setTimeout(r, 0));
out.running_tap_requests = [...requests];
out.after_running_tap = view();

// ---- tapping a rotation that is still COUNTING ----------------------------
// The laundry got rotated before the clock said so. The tap asks how it went
// instead of pausing, and each answer goes to the server as the card's would.
const rotationPayload = () => timerPayload({
  name:     "Rotate Laundry",
  rotation: { again: "Rotated", item: "Fold Laundry", list: "TODO" },
});
const menuLabels = () => (appRoot.children[0]?.children || []).map((b) => [
  b.textContent,
  b.children[0]?.textContent ?? null,
]);
await reset(rotationPayload());
tap(container.children[0]);
await new Promise((r) => setTimeout(r, 0));
out.rotation_tap_requests = [...requests];
out.rotation_menu = menuLabels();
const rotated = appRoot.children[0].children[0];
rotated.listeners.click();
await new Promise((r) => setTimeout(r, 0));
out.rotation_answer_requests = [...requests];
out.rotation_menu_after_answer = appRoot.children.length;

// ---- the server says it went, by broadcast --------------------------------
await reset();
stack.applyBroadcast({ data: { reason: "archived", timer: timerPayload() } });
out.after_archived_broadcast = view();

process.stdout.write(JSON.stringify(out));

// The kitchen tablet's decisions and its timer store, as JSON for
// kitchen_spec.rb: recipe tabs and pins, soft-off timing,
// and what a timer tap sends, online and off.

// The store keeps its timers and queue in localStorage outside the app.
const kept = new Map();
globalThis.localStorage = {
  getItem: (key) => (kept.has(key) ? kept.get(key) : null),
  setItem: (key, value) => kept.set(key, String(value)),
  removeItem: (key) => kept.delete(key),
};
globalThis.document = { querySelector: () => null };

const logic = await import("../../app/javascript/src/pages/kitchen/logic.js");
const { createKitchenTimers } = await import("../../app/javascript/src/pages/kitchen/timers.js");

const recipe = (id, title) => ({ id, title });
const recipes = [recipe(1, "Waffles"), recipe(2, "brownies"), recipe(3, "Chili"), recipe(4, "Tacos")];
const titles = (list) => list.map((r) => r.title);

const MIN = 60000;
const out = {
  soft_off: {
    touched_recently:   logic.softOffDue({ now: 31 * MIN, lastTouchAt: 2 * MIN, minutes: 30 }),
    quiet_long_enough:  logic.softOffDue({ now: 31 * MIN, lastTouchAt: 0, minutes: 30 }),
    timer_just_cleared: logic.softOffDue({ now: 31 * MIN, lastTouchAt: 0, lastTimerAt: 30 * MIN, minutes: 30 }),
    never:              logic.softOffDue({ now: 999 * MIN, lastTouchAt: 0, minutes: 0 }),
  },
  tabs: (() => {
    const colors = ["red", "blue"];
    let pins = logic.togglePin([], 4, colors);
    pins = logic.togglePin(pins, 1, colors);
    const pinned = titles(logic.tabOrder(recipes, pins));
    const freed = logic.togglePin(pins, 4, colors);
    const refilled = logic.togglePin(freed, 3, colors);
    const tabs = logic.tabOrder(recipes, pins);
    return {
      none:       titles(logic.tabOrder(recipes, [])),
      pinned:     pinned,
      colors:     pins.map((p) => p.color),
      unpinned:   titles(logic.tabOrder(recipes, freed)),
      refilled:   refilled.map((p) => [p.id, p.color]),
      shown_kept: logic.shownRecipe(tabs, 3),
      shown_gone: logic.shownRecipe(tabs, 99),
      shown_none: logic.shownRecipe([], 3),
      reordered:  logic.reorder([1, 2, 3, 4, 5], [4, 1, 5]),
      newcomer:   logic.reorder([1, 2, 3], [3, 1, 9]),
    };
  })(),
};

// ---- the timer store --------------------------------------------------------

function network() {
  const net = { mode: "offline", sent: [], nextId: 900 };
  globalThis.fetch = async (url, init = {}) => {
    if (net.mode === "offline") throw new TypeError("Failed to fetch");
    const body = init.body ? JSON.parse(init.body) : null;
    net.sent.push({ method: init.method || "GET", url, body });
    if (net.mode === "refuse" && init.method === "POST" && url === "/familiar/timers") {
      return new Response("{}", { status: 422 });
    }
    if (init.method === "POST" && url === "/familiar/timers") {
      return new Response(JSON.stringify({ id: net.nextId++ }), { status: 201 });
    }
    return new Response("{}", { status: 200 });
  };
  return net;
}

const settle = () => new Promise((resolve) => setTimeout(resolve, 20));

// Started offline for someone else, paused before the start could land.
{
  kept.clear();
  const net = network();
  const timers = createKitchenTimers({ timersUrl: "/familiar/timers", me: 1 });
  const timer = timers.start({ name: "Pizza", seconds: 900, temperature: "425°", owner: 2 });
  await settle();
  timers.pause(timer.key);
  await settle();
  out.offline = {
    sent_while_offline: net.sent.length,
    waiting:            timers.queue.entries().map((e) => e.kind),
    running_here:       timers.all().map((t) => [t.name, !!t.paused_at]),
  };
  net.mode = "online";
  await timers.flush();
  await settle();
  out.online = {
    sent:      net.sent.map((r) => [r.method, r.url]),
    start:     net.sent[0]?.body,
    server_id: timers.all()[0]?.server_id,
    waiting:   timers.queue.entries().length,
  };
}

// A start the server refuses carries on as this tablet's own.
{
  kept.clear();
  const net = network();
  net.mode = "refuse";
  const timers = createKitchenTimers({ timersUrl: "/familiar/timers", me: 1 });
  const timer = timers.start({ name: "Eggs", seconds: 420, owner: 1 });
  await timers.flush();
  await settle();
  out.refused = {
    owner:   timers.all().find((t) => t.key === timer.key)?.owner,
    waiting: timers.queue.entries().length,
  };
}

// A tablet-only timer never touches the network; stopping a synced one still
// waiting takes its start back, and stopping one mid-send cancels it after.
{
  kept.clear();
  const net = network();
  const timers = createKitchenTimers({ timersUrl: "/familiar/timers", me: 1 });
  timers.start({ name: "Rice", seconds: 1080 });
  const waiting = timers.start({ name: "Pasta", seconds: 600, owner: 1 });
  await settle();
  timers.stop(waiting.key);
  const midSend = timers.start({ name: "Eggs", seconds: 420, owner: 1 });
  timers.stop(midSend.key);
  net.mode = "online";
  await timers.flush();
  await settle();
  out.local = {
    sent:    net.sent.map((r) => [r.method, r.url, r.body?.name || null]),
    left:    timers.all().map((t) => t.name),
    waiting: timers.queue.entries().length,
  };
}

// Sleep unpins what was pinned by hand; a sent recipe's pin lasts until the
// tablet has been used since it came.
{
  const colors = ["red", "blue", "green"];
  const byHand = logic.togglePin(logic.togglePin([], 1, colors), 2, colors);
  const sent = logic.holdPin(byHand, 3, colors);
  const resent = logic.holdPin(byHand, 2, colors);
  const ids = (pins) => pins.map((p) => p.id);
  out.sleep = {
    by_hand:        ids(logic.pinsAfterSleep(byHand)),
    sent_unused:    ids(logic.pinsAfterSleep(sent)),
    sent_used:      ids(logic.pinsAfterSleep(logic.releasePins(sent))),
    resent_pinned:  ids(logic.pinsAfterSleep(resent)),
    sent_color:     sent.find((p) => p.id === 3).color,
    nothing_held:   logic.releasePins(byHand) === byHand,
  };
}

// A pinned recipe's circle steps aside while the timer it started runs.
{
  kept.clear();
  network();
  const timers = createKitchenTimers({ timersUrl: "/familiar/timers", me: 1 });
  const pinned = [{ key: "pinned:7:0" }, { key: "pinned:7:1" }];
  const shown = () => logic.idlePinned(pinned, timers.all()).map((entry) => entry.key);
  const before = shown();
  timers.start({ name: "Rice", seconds: 600 });
  const unrelated = shown();
  const pilaf = timers.start({ name: "Pilaf", seconds: 900, owner: 1, from: "pinned:7:0" });
  const running = shown();
  timers.stop(pilaf.key);
  out.pinned = { before, unrelated, running, stopped: shown() };
}

// A recipe sent from a phone: opened the first time, never again.
{
  const sent = { key: "a", from: "Chelsea", recipe: { id: 9, title: "Curry" } };
  const first = logic.takeSent([], sent);
  const again = logic.takeSent(first.taken, sent);
  const crowded = logic.takeSent(["x", "y"], { ...sent, key: "b" }, { keep: 2 });
  out.sent = {
    opened:  first.open,
    again:   again.open,
    taken:   again.taken,
    crowded: crowded.taken,
  };
}

// A sheet's backdrop: a tap on it closes the sheet, a drag out of a field doesn't.
{
  const sheet = { name: "sheet" };
  const field = { name: "field" };
  let closed = 0;
  const dismiss = logic.backdropDismiss(sheet, () => { closed += 1; });
  const press = (down, up) => {
    dismiss.pointerdown({ target: down });
    dismiss.click({ target: up });
    return closed;
  };
  out.backdrop = {
    dragged_out:   press(field, sheet),
    tapped:        press(sheet, sheet),
    tapped_inside: press(field, field),
  };
}

// The Menu tab: rolls dealt from the deck, the tablet's own energy, and a
// dealt meal shown before the server has it.
{
  const rolls = [
    { dish_id: 1, side_ids: [5] },
    { dish_id: 1, side_ids: [5] },
    { dish_id: 2, side_ids: [] },
  ];
  const first = logic.dealFrom(rolls, 0, { dish_id: 1, side_ids: [5] });
  const after = logic.dealFrom(rolls, first.cursor, first.pick);
  const pending = { "2026-12-21:dinner": { body: { date: "2026-12-21", meal: "dinner", dish_id: 2, side_ids: [] }, missing: ["Salmon"] } };
  const days = [{ date: "2026-12-21", meals: [{ meal: "lunch", dish_id: 3, side_ids: [], missing: [] }] }];
  out.menu = {
    skips_shown:   first.pick.dish_id,
    used_up:       after.pick,
    energy_keys:   [logic.energyKey(null), logic.energyKey(2)],
    override:      logic.menuEnergy({ date: "2026-12-21", level: 3 }, "2026-12-21", 1),
    stale:         logic.menuEnergy({ date: "2026-12-20", level: 3 }, "2026-12-21", 1),
    unset:         logic.menuEnergy(null, "2026-12-21", null),
    shown:         logic.shownMeals(["lunch", "dinner", "breakfast"], days, pending, "2026-12-21")
      .map((row) => [row.meal, row.dish_id, row.missing]),
    stays_put:     [
      logic.rollStaysPut({ count: 1, only: { dish_id: 4, side_ids: [9] } }, { dish_id: 4, side_ids: [9] }),
      logic.rollStaysPut({ count: 1, only: { dish_id: 4, side_ids: [9] } }, { dish_id: 2, side_ids: [] }),
      logic.rollStaysPut({ count: 2, only: null }, { dish_id: 4, side_ids: [9] }),
      logic.rollStaysPut({ count: 0, only: null }, { dish_id: null, side_ids: [] }),
    ],
  };
}

// A timer a Familiar started for the kitchen joins the tablet once, sends no
// start, and stays gone once stopped here.
{
  kept.clear();
  const net = network();
  net.mode = "online";
  const timers = createKitchenTimers({ timersUrl: "/familiar/timers", me: 1 });
  const server = { id: 700, owner: 1, name: "Pasta", duration_ms: 600000, started_at: new Date().toISOString(), end_at: new Date(Date.now() + 600000).toISOString() };
  timers.adopt([server]);
  timers.adopt([server]);
  const adopted = timers.all().map((t) => [t.name, t.server_id]);
  timers.stop(timers.all()[0].key);
  await timers.flush();
  await settle();
  timers.adopt([server]);
  out.adopt = {
    adopted,
    sent:  net.sent.map((r) => [r.method, r.url]),
    after: timers.all().length,
  };
}

console.log(JSON.stringify(out));
// The queue keeps retry timers for anything still waiting; the cases are done.
process.exit(0);

// The kitchen tablet's decisions and its timer store, as JSON for
// kitchen_spec.rb: recipe grouping, soft-off timing, the pinned-recipe halves,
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

const recipe = (id, title, tags = []) => ({ id, title, tags: ["kitchen", ...tags] });
const many = [
  recipe(1, "Deep Dish", ["Pizza", "Dinner"]),
  recipe(2, "Waffles", ["Breakfast"]),
  recipe(3, "Tacos", ["Dinner"]),
  recipe(4, "Pancakes", ["breakfast"]),
  recipe(5, "Lemonade"),
  recipe(6, "Brownies", ["Dessert"]),
  recipe(7, "Chili", ["dinner"]),
];
const names = (groups) => groups.map((g) => [g.tag, g.recipes.map((r) => r.title)]);

const MIN = 60000;
const out = {
  grouping: {
    few:  names(logic.groupRecipes(many.slice(0, 3))),
    many: names(logic.groupRecipes(many)),
  },
  soft_off: {
    touched_recently:   logic.softOffDue({ now: 31 * MIN, lastTouchAt: 2 * MIN, minutes: 30 }),
    quiet_long_enough:  logic.softOffDue({ now: 31 * MIN, lastTouchAt: 0, minutes: 30 }),
    timer_just_cleared: logic.softOffDue({ now: 31 * MIN, lastTouchAt: 0, lastTimerAt: 30 * MIN, minutes: 30 }),
    never:              logic.softOffDue({ now: 999 * MIN, lastTouchAt: 0, minutes: 0 }),
  },
  pins: (() => {
    let state = { pins: [], view: { left: null, right: null } };
    const steps = {};
    state = logic.pin(state.pins, state.view, 1);
    steps.first = state.view;
    state = logic.pin(state.pins, state.view, 2);
    steps.second = state.view;
    state = logic.pin(state.pins, state.view, 3);
    steps.third = state.view;
    steps.tab_on_left = logic.show(state.view, 1, logic.nearerHalf(100, 0, 1000));
    steps.tab_showing = logic.show(state.view, 3, "left");
    state = logic.pin(state.pins, state.view, 4);
    state = logic.pin(state.pins, state.view, 5);
    steps.fifth_pins = state.pins;
    steps.fifth_view = state.view;
    state = logic.unpin(state.pins, state.view, state.view.left);
    steps.after_unpin = state.view;
    return steps;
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

console.log(JSON.stringify(out));
// The queue keeps retry timers for anything still waiting; the cases are done.
process.exit(0);

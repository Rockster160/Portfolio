// Drives the real sync layer, store and queue, loaded in the order the bundle runs them, against a
// fake server, and prints what each launch and return left on the calendar, as JSON for
// agenda_sync_spec.rb.
const fs = require("fs");
const path = require("path");

const SRC = path.resolve(__dirname, "..", "..", "app", "javascript", "src", "agenda_store");
const START = Date.UTC(2026, 5, 22, 18);
const MINUTE = 60 * 1000;
const realSetTimeout = setTimeout;

let clock = START;
Date.now = () => clock;
// Only the short waits run, the rest being for the next day and for giving up, and only on the page
// that's still open.
let opened = 0;
global.setTimeout = (fn, ms) => {
  const page = opened;
  return ms <= 1000 ? realSetTimeout(() => { if (page === opened) fn(); }, 0) : 0;
};
global.requestAnimationFrame = (fn) => fn();
global.CustomEvent = class { constructor(type, opts) { this.type = type; this.detail = opts?.detail; } };

const storage = new Map();
const areaOf = (map) => ({
  getItem:    (key) => (map.has(key) ? map.get(key) : null),
  setItem:    (key, value) => { map.set(key, String(value)); },
  removeItem: (key) => { map.delete(key); },
  key:        (index) => Array.from(map.keys())[index] ?? null,
  get length() { return map.size; },
});

let server = null;
let asked = [];
global.fetch = async (url, options = {}) => {
  const method = options.method || "GET";
  asked.push(method === "GET" ? url.split("?")[0].replace("/agenda/sync/", "") : `${method} ${url}`);
  const { status = 200, body = {} } = server(url, method);
  if (status === 0) throw new TypeError("offline");
  return { ok: status < 300, status, headers: new Map([["content-type", "application/json"]]), json: async () => body };
};

// A page load, on whatever storage the last one left.
function open({ pathname = "/agenda", user = "" } = {}) {
  Object.keys(require.cache).filter((file) => file.startsWith(SRC)).forEach((file) => delete require.cache[file]);
  opened += 1;
  const handlers = {};
  const listen = (type, fn) => { (handlers[type] = handlers[type] || []).push(fn); };
  global.localStorage = areaOf(storage);
  global.sessionStorage = areaOf(new Map());
  global.document = {
    visibilityState:  "visible",
    addEventListener: listen,
    querySelector:    (selector) => (selector.includes("signed-in-user") ? { content: user } : null),
    querySelectorAll: () => [],
  };
  const page = { reloaded: 0, fire: (type) => (handlers[type] || []).forEach((fn) => fn({})) };
  global.window = {
    localStorage, addEventListener: listen, dispatchEvent: () => {},
    location: { pathname, reload: () => { page.reloaded += 1; } },
  };
  fs.readdirSync(SRC).filter((file) => file.endsWith(".js")).sort().forEach((file) => require(path.join(SRC, file)));
  asked = [];
  return Object.assign(page, { store: window.AgendaStore, queue: window.AgendaMutationQueue, sync: window.AgendaSync });
}

const settle = () => new Promise((resolve) => realSetTimeout(resolve, 10));
const item = (id, name) => ({ id, name, start_at: START / 1000, end_at: START / 1000 + 3600, updated_at: 1 });
const names = (page) => Object.values(page.store.getState().items).map((row) => row.name).sort();

function answers({ user = 1, items = [], day = "2026-06-22", calendars = [1], changed = [] } = {}) {
  return (url, method) => {
    if (method !== "GET") return { body: { id: 90, updated_at: 1, name: "Dinner", presentation_attrs: {} } };
    const envelope = {
      user_id: user, server_ts: clock, day_key: day, timezone: "America/Denver", agendas: calendars.map((id) => ({ id })), schedules: [],
    };
    if (url.includes("bootstrap")) return { body: { ...envelope, items, window: { from: "2026-05-22", to: null }, history_from: null } };
    return { body: { ...envelope, items: changed } };
  };
}

async function launched(options) {
  storage.clear();
  clock = START;
  server = answers(options);
  const page = open();
  await page.sync.boot();
  await settle();
  asked = [];
  return page;
}

async function back(page, minutes, options) {
  clock += minutes * MINUTE;
  server = answers(options);
  page.sync.scheduleDelta();
  await settle();
  return { asked: asked.splice(0), names: names(page) };
}

async function returns() {
  const both = { items: [item("7", "Dinner"), item("8", "Deleted")] };
  const after = { items: [item("7", "Dinner")] };
  return {
    soon:         await back(await launched(both), 1, after),
    later:        await back(await launched(both), 10, after),
    next_day:     await back(await launched(both), 1, { ...after, day: "2026-06-23" }),
    new_calendar: await back(await launched(both), 1, { ...after, calendars: [1, 2] }),
  };
}

// The first launch finds no connection, and the page stays open.
async function failedLaunch() {
  await launched({ items: [item("7", "Dinner")] });
  server = () => ({ status: 0 });
  const page = open();
  await page.sync.boot();
  const offline = names(page);
  return { offline, back: (await back(page, 1, { items: [item("7", "Lunch")] })).names };
}

function add(page, name) {
  const mid = page.queue.newMutationId();
  const id = page.queue.newTempId();
  page.store.upsertItem({ ...item(id, name), client_mutation_id: mid });
  page.queue.enqueue({ client_mutation_id: mid, kind: "create", url: "/agenda_items", method: "POST", body: {}, target_id: id });
}

// One person's calendar and unsent event are on the device when another signs in.
async function anotherPerson() {
  const first = await launched({ user: 1, items: [item("7", "Private")] });
  server = () => ({ status: 0 });
  add(first, "Unsent");
  await first.queue.flush();

  server = answers({ user: 2, items: [item("8", "Theirs")] });
  const switched = open();
  const booted = switched.sync.boot();
  switched.fire("load");
  await booted;
  await settle();
  const out = { reloaded: switched.reloaded, sent: asked.filter((line) => line.startsWith("POST")) };

  const second = open();
  await second.sync.boot();
  await second.queue.flush();
  await settle();
  out.second = { names: names(second), waiting: second.queue.loadQueue().length, reloaded: second.reloaded };

  // The sign-in page saw nobody signed in, so the next one doesn't draw a calendar until it's sure.
  open({ pathname: "/login", user: "" });
  server = answers({ user: 1, items: [item("7", "Private")] });
  const unsure = open();
  const again = unsure.sync.boot();
  out.before_sure = names(unsure);
  await again;
  const third = open();
  server = (url, method) => (method === "GET" ? answers({ user: 1, items: [item("7", "Private")] })(url, method) : { status: 0 });
  await third.sync.boot();
  out.back = { names: names(third), waiting: third.queue.loadQueue().length };
  return out;
}

// Pages outside the Agenda run the queue too.
async function elsewhere(user) {
  const page = await launched({ user: 1 });
  server = () => ({ status: 0 });
  add(page, "Unsent");
  await page.queue.flush();
  server = answers({ user: 1 });
  const other = open({ pathname: "/lists", user });
  await other.queue.flush();
  return asked;
}

async function refusedInBundle() {
  const page = await launched({});
  const good = server;
  server = (url, method) => (method === "GET" ? good(url, method) : { status: 422, body: { errors: ["No"] } });
  add(page, "Refused");
  await page.queue.flush();
  return names(page);
}

(async () => {
  const out = {
    returns:         await returns(),
    failed_launch:   await failedLaunch(),
    another_person:  await anotherPerson(),
    elsewhere_same:  await elsewhere("1"),
    elsewhere_other: await elsewhere("2"),
    refused:         await refusedInBundle(),
  };
  process.stdout.write(JSON.stringify(out));
  process.exit(0);
})();

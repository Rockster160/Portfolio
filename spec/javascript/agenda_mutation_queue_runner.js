// Drives the real mutation queue and its reconciler against a fake server and
// prints what each left in the AgendaStore, as JSON for
// agenda_mutation_queue_spec.rb.
const path = require("path");

const memory = new Map();
let room = Infinity; // how much storage takes before it refuses
global.localStorage = {
  getItem:    (key) => (memory.has(key) ? memory.get(key) : null),
  setItem:    (key, value) => {
    const size = Array.from(memory).reduce((sum, [k, v]) => sum + (k === key ? 0 : v.length), String(value).length);
    if (size > room) throw new Error("QuotaExceededError");
    memory.set(key, String(value));
  },
  removeItem: (key) => memory.delete(key),
  key:        (index) => Array.from(memory.keys())[index] ?? null,
  get length() { return memory.size; },
};
global.sessionStorage = global.localStorage;
global.document = {
  visibilityState:  "visible",
  addEventListener: () => {},
  querySelector:    () => null,
  querySelectorAll: () => [],
};
global.window = { addEventListener: () => {}, dispatchEvent: () => {} };
global.CustomEvent = class { constructor(type, opts) { this.type = type; this.detail = opts?.detail; } };

let answer = null;
let respond = null;
const sent = [];
global.fetch = async (url, options) => {
  if (!respond) return answer;
  sent.push(`${options.method} ${url}`);
  const { status, body, type = "application/json" } = respond(url, options);
  if (status === 0) throw new TypeError("offline");
  return { ok: status < 300, status, headers: new Map([["content-type", type]]), json: async () => body };
};

const SRC = path.resolve(__dirname, "..", "..", "app", "javascript", "src", "agenda_store");
const AgendaStore = require(path.join(SRC, "store.js"));
const Queue = require(path.join(SRC, "mutation_queue.js"));
window.AgendaStore = AgendaStore;
window.AgendaMutationQueue = Queue;
require(path.join(SRC, "queue_reconciler.js"));
require(path.join(SRC, "..", "agenda", "event_actions.js"));
const Actions = window.AgendaActions;

function reply(status, body) {
  answer = { ok: status < 300, status, json: async () => body };
}

async function create(status, body=() => ({ error: "Not Found" })) {
  memory.clear();
  AgendaStore.reset();
  const mid = Queue.newMutationId();
  const tempId = Queue.newTempId();
  AgendaStore.upsertItem({ id: tempId, client_mutation_id: mid, name: "Clean the bathrooms" });
  reply(status, body(mid));
  Queue.enqueue({
    client_mutation_id: mid,
    kind:               "create",
    url:                "/agenda_items",
    method:             "POST",
    body:               {},
    target_id:          tempId,
  });
  await Queue.flush();
  return {
    temp_left: !!AgendaStore.getItem(tempId),
    ids:       Object.keys(AgendaStore.getState().items),
    dropped:   Queue.loadDropped().length,
  };
}

async function refusedEdit() {
  memory.clear();
  AgendaStore.reset();
  AgendaStore.upsertItem({ id: "7", name: "Renamed here" });
  reply(422, { error: "nope" });
  Queue.enqueue({ kind: "update", url: "/agenda_items/7", method: "PATCH", body: {}, target_id: "7" });
  await Queue.flush();
  return { kept: AgendaStore.getItem("7")?.name || null, dropped: Queue.loadDropped().length };
}

const attrs = (id) => ({ "item-id": id, "item-url": `/agenda_items/${id}` });
const shown = (id) => {
  const item = AgendaStore.getItem(id);
  return item && {
    name:      item.name,
    status:    item.status,
    attendees: (item.attendees || []).map((person) => person.display_name),
    answer:    item.self_response || null,
  };
};

// A flush asked for while one is under way joins it, so this waits for that one too.
async function drained() {
  await new Promise((resolve) => setTimeout(resolve, 5));
  await Queue.flush();
}

function fresh() {
  memory.clear();
  AgendaStore.reset();
  sent.length = 0;
}

function newEvent() {
  const mid = Queue.newMutationId();
  const tempId = Queue.newTempId();
  AgendaStore.upsertItem({ id: tempId, client_mutation_id: mid, name: "Dinner", status: "confirmed", presentation_attrs: attrs(tempId) });
  Queue.enqueue({ client_mutation_id: mid, kind: "create", url: "/agenda_items", method: "POST", body: {}, target_id: tempId });
  return { mid, tempId };
}

// An event made, shared and marked tentative with no connection, then sent once there is one.
async function offlineInvite() {
  fresh();
  respond = () => ({ status: 0 });
  const { mid, tempId } = newEvent();
  Actions.invite(tempId, [{ id: 5, name: "Lisa" }]);
  Actions.setStatus(tempId, "tentative");
  await drained();
  const offline = shown(tempId);
  sent.length = 0;
  const server = { id: 90, client_mutation_id: mid, name: "Dinner", status: "confirmed", attendees: [], updated_at: 1, presentation_attrs: attrs(90) };
  respond = (url, options) => {
    if (options.method === "POST" && url.endsWith("/invitations")) {
      server.attendees = [{ user_id: 5, display_name: "Lisa", response_status: "needsAction" }];
    }
    if (options.method === "PATCH") server.status = "tentative";
    server.updated_at += 1;
    return { status: 200, body: Object.assign({}, server) };
  };
  await drained();
  const out = { offline, sent: sent.slice(), after: shown("90"), temp_left: !!AgendaStore.getItem(tempId), dropped: Queue.loadDropped().length };
  // A page still holding the old id reaches the same event.
  Actions.respond(tempId, "accepted");
  out.late = Queue.loadQueue().map((op) => op.url).concat(sent.slice(-1));
  await drained();
  respond = null;
  return out;
}

// What waited on an event the server wouldn't save goes with it.
async function refusedWithInvites() {
  fresh();
  respond = () => ({ status: 0 });
  const { tempId } = newEvent();
  Actions.invite(tempId, [{ id: 5, name: "Lisa" }]);
  await drained();
  sent.length = 0;
  respond = () => ({ status: 422, body: {} });
  await drained();
  respond = null;
  return { sent: sent.slice(), left: Queue.loadQueue().length, dropped: Queue.loadDropped().length, ids: Object.keys(AgendaStore.getState().items) };
}

// An invite that didn't take goes back to how the event was.
async function refusedInvite() {
  fresh();
  AgendaStore.upsertItem({ id: "7", name: "Dinner", attendees: [], presentation_attrs: attrs("7") });
  respond = () => ({ status: 422, body: {} });
  Actions.invite("7", [{ address: "nobody" }]);
  const during = shown("7").attendees;
  await drained();
  respond = null;
  return { during, after: shown("7").attendees };
}

// The server's copy from before a change here doesn't undo it on the way.
async function serverCopyWhilePending() {
  fresh();
  AgendaStore.upsertItem({ id: "7", name: "Dinner", status: "confirmed", updated_at: 1, presentation_attrs: attrs("7") });
  respond = () => ({ status: 0 });
  Actions.setStatus("7", "tentative");
  await drained();
  AgendaStore.upsertItem({ id: "7", name: "Dinner", status: "confirmed", updated_at: 99, presentation_attrs: attrs("7") });
  respond = null;
  return shown("7").status;
}

// A repeating event made with no connection is on the calendar at once, and a
// change to one of its dates waits for the series and goes to its real id.
async function offlineSeries() {
  fresh();
  AgendaStore.applyBootstrap({ server_ts: 1, items: [], agendas: [{ id: 3, name: "Ours" }], schedules: [], timezone: "America/Denver" });
  respond = () => ({ status: 0 });
  Actions.createSeries({
    agenda_id: 3, name: "Swim", kind: "event", start_time: "16:00", duration_minutes: 60, all_day: false,
    starts_on: "2026-06-23", until_on: null, occurrence_count: 3, recurrence: { freq: "weekly", by_day: ["tue"] },
  });
  await drained();
  const dates = () => AgendaStore.itemsForRange("2026-06-22", "2026-08-30").map((item) => item.id.replace(/temp:[\w-]+?(?=-2026)/, "new"));
  const out = { offline: dates() };
  const tempId = AgendaStore.itemsForRange("2026-06-22", "2026-06-24")[0].id;
  Actions.setReminder(tempId, [60]);
  AgendaStore.applyBootstrap({ server_ts: 2, items: [], agendas: [{ id: 3, name: "Ours" }], schedules: [], timezone: "America/Denver" });
  out.after_sync = dates();
  sent.length = 0;
  respond = (url) => (url === "/agenda_schedules" ? { status: 200, body: { id: 44 } } : { status: 200, body: {} });
  await drained();
  respond = null;
  return Object.assign(out, { saved: dates(), sent: sent.slice(), late: Actions.current(tempId)?.id });
}

function add(name) {
  const mid = Queue.newMutationId();
  const tempId = Queue.newTempId();
  AgendaStore.upsertItem({ id: tempId, client_mutation_id: mid, name });
  Queue.enqueue({
    client_mutation_id: mid, kind: "create", url: "/agenda_items", method: "POST", body: { name }, target_id: tempId,
  });
  return tempId;
}

const waiting = () => Queue.loadQueue().map((op) => op.body.name);

// With no room left, the cached calendar makes way, and past that it's sent from memory.
async function fullStorage() {
  fresh();
  memory.set("agenda:store:v1", "x".repeat(5000));
  room = 5000;
  add("Hello");
  const out = { made_room: waiting(), cache_gone: !memory.has("agenda:store:v1") };
  room = 0;
  add("Dinner");
  out.from_memory = waiting();
  room = Infinity;
  sent.length = 0;
  respond = () => ({ status: 200, body: { id: 1 } });
  await drained();
  respond = null;
  return Object.assign(out, { sent: sent.length, left: waiting() });
}

// Another page adds one while this one's send is on its way.
async function twoPages() {
  fresh();
  add("Dinner");
  respond = () => {
    const other = { ...Queue.loadQueue()[0], place: Date.now() + 5, client_mutation_id: "other", target_id: "temp:other", body: { name: "Hello" } };
    memory.set(`agenda:mutation_op:v2:${String(other.place).padStart(15, "0")}:other`, JSON.stringify(other));
    respond = () => ({ status: 0 });
    return { status: 200, body: { id: 1 } };
  };
  await drained();
  return waiting();
}

// Signed out, every address answers with the login page.
async function signedOut() {
  fresh();
  add("Hello");
  respond = () => ({ status: 200, type: "text/html; charset=utf-8", body: null });
  await drained();
  respond = null;
  return waiting();
}

function oldList() {
  fresh();
  memory.set("agenda:mutation_queue:v1", JSON.stringify([
    { client_mutation_id: "a", kind: "create", body: { name: "First" }, target_id: "temp:a" },
    { client_mutation_id: "b", kind: "create", body: { name: "Second" }, target_id: "temp:b" },
  ]));
  return waiting();
}

function lost() {
  fresh();
  const kept = add("Dinner");
  AgendaStore.upsertItem({ id: "temp:gone", client_mutation_id: "gone", name: "Hello" });
  Queue.dropUnsendable();
  return {
    shown:   Object.keys(AgendaStore.getState().items).map((id) => (id === kept ? "Dinner" : id)),
    dropped: Queue.loadDropped().map((op) => op.name),
  };
}

(async () => {
  const out = {
    full_storage: await fullStorage(),
    two_pages:    await twoPages(),
    signed_out:   await signedOut(),
    old_list:     oldList(),
    lost:         lost(),
    offline_series: await offlineSeries(),
    refused_create: await create(404),
    saved_create:   await create(201, (mid) => ({ id: 1612, client_mutation_id: mid, presentation_attrs: {} })),
    refused_edit:   await refusedEdit(),
    offline_invite: await offlineInvite(),
    refused_with_invites: await refusedWithInvites(),
    refused_invite: await refusedInvite(),
    server_copy:    await serverCopyWhilePending(),
  };
  process.stdout.write(JSON.stringify(out));
  // Retries of the sends that found no connection are still waiting to go.
  process.exit(0);
})();

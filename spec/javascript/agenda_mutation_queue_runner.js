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
const Account = require(path.join(SRC, "account.js"));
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

const edit = (id, item, extra = {}) => Queue.enqueue({
  client_mutation_id: Queue.newMutationId(), kind: "update", url: `/agenda_items/${id}`, method: "PATCH",
  body: { ...extra, agenda_item: item }, target_id: id, dedup_key: `update:${id}`,
});
const bodies = () => Queue.loadQueue().map((op) => op.body);

// Google won't take the first of them, over and over.
async function stuckHead() {
  fresh();
  respond = (url) => (url.includes("/7") ? { status: 502, body: { errors: ["Google said no"] } } : { status: 200, body: { id: 1 } });
  edit("7", { name: "Stuck" });
  Queue.enqueue({ kind: "rsvp", url: "/agenda_items/7/respond", method: "POST", body: {}, target_id: "7" });
  edit("8", { name: "Fine" });
  for (let i = 0; i < 4; i += 1) await Queue.flush();
  const op = Queue.loadQueue()[0];
  const out = { sent: Array.from(new Set(sent)), left: Queue.loadQueue().map((o) => o.url), said: op.trouble.error, why: Queue.waitingFor() };
  // Once it's taken, what waited behind it goes too, in order.
  sent.length = 0;
  respond = () => ({ status: 200, body: { id: 7 } });
  await drained();
  respond = null;
  return Object.assign(out, { then: sent.slice(), after: Queue.loadQueue().length });
}

async function heldBack(status) {
  fresh();
  add("Hello");
  respond = () => ({ status, body: {} });
  await drained();
  respond = null;
  return { left: waiting(), why: Queue.waitingFor(), dropped: Queue.loadDropped().length };
}

// Renamed, then dragged, with no connection.
function editThenDrag() {
  fresh();
  edit("7", { name: "New name", start_at: 100, end_at: 200 }, { scope: "occurrence" });
  edit("7", { start_at: 300, end_at: 400 });
  const together = bodies();
  fresh();
  edit("7", { name: "All of them" }, { scope: "series", agenda_schedule: { start_time: "09:00" } });
  edit("7", { start_at: 300, end_at: 400 }, { scope: "occurrence" });
  edit("7", { name: "All again" }, { scope: "series", agenda_schedule: { start_time: "10:00" } });
  return { together, apart: bodies().map((body) => body.scope) };
}

// It was changed on another device after it was edited here.
async function changedElsewhere(kind) {
  fresh();
  const theirs = { id: "7", name: "Theirs", updated_at: 50, presentation_attrs: attrs("7") };
  AgendaStore.upsertItem({ id: "7", name: "Mine", updated_at: 1, presentation_attrs: attrs("7") });
  if (kind === "destroy") AgendaStore.removeItem("7");
  Queue.enqueue({
    client_mutation_id: "mine", kind, url: "/agenda_items/7", method: kind === "destroy" ? "DELETE" : "PATCH",
    body: { agenda_item: { name: "Mine" } }, target_id: "7", name: "Mine",
  });
  respond = () => ({ status: 409, body: { errors: ["x"], current: theirs } });
  await drained();
  const out = { shown: AgendaStore.getItem("7")?.name, said: Queue.loadDropped().map((entry) => entry.error) };
  sent.length = 0;
  respond = () => ({ status: 0 });
  Queue.retryDropped();
  out.again = { shown: AgendaStore.getItem("7")?.name || null, body: bodies(), dropped: Queue.loadDropped().length };
  await drained();
  respond = null;
  return out;
}

// An event the server turned down, with an invite waiting on it, sent again.
async function tryAgain() {
  fresh();
  respond = () => ({ status: 0 });
  const { tempId } = newEvent();
  Actions.invite(tempId, [{ id: 5, name: "Lisa" }]);
  await drained();
  respond = () => ({ status: 422, body: { errors: ["No"] } });
  await drained();
  const refused = Object.keys(AgendaStore.getState().items).length;
  sent.length = 0;
  respond = (url, options) => ({ status: 200, body: { id: 90, updated_at: 1, attendees: [], presentation_attrs: attrs(90) } });
  Queue.retryDropped();
  const drawn = shown(tempId)?.name;
  await drained();
  respond = null;
  return { refused, drawn, sent: sent.slice(), dropped: Queue.loadDropped().length };
}

// The answer to a change to a whole series, opened from a date that has no row of its own.
async function phantomAnswer() {
  fresh();
  const series = { id: 44, agenda_id: 3, name: "Swim", kind: "event", freq: "daily", start_time: "16:00", duration_minutes: 60, starts_on: "2026-06-22" };
  AgendaStore.applyBootstrap({ server_ts: 1, day_key: "2026-06-22", items: [], agendas: [{ id: 3 }], schedules: [series], timezone: "America/Denver" });
  const id = "p-44-2026-06-23";
  const date = AgendaStore.findItem(id);
  AgendaStore.patchItem(Object.assign({}, date, { name: "Swim club", start_at: date.start_at + 86400 }));
  const names = () => AgendaStore.itemsForRange("2026-06-23", "2026-06-24").map((item) => item.id);
  const moved = names();
  respond = () => ({ status: 200, body: Object.assign({}, date, { phantom: true, name: "Swim club" }) });
  edit(id, { name: "Swim club" }, { scope: "series" });
  await drained();
  respond = null;
  AgendaStore.upsertSchedule(Object.assign({}, series, { until_on: "2026-06-22" }));
  return { moved, kept: AgendaStore.getItem(id), after_ending: names() };
}

// Someone else signs in on this device, and then the first person comes back.
async function anotherPerson() {
  fresh();
  Account.become(1);
  respond = () => ({ status: 0 });
  add("Mine");
  await drained();
  AgendaStore.upsertItem({ id: "7", name: "Private" });
  Account.become(2);
  const out = { theirs: { queue: waiting(), shown: Object.keys(AgendaStore.getState().items).length } };
  sent.length = 0;
  respond = () => ({ status: 200, body: { id: 1 } });
  await Queue.flush();
  out.sent_as_them = sent.length;
  Queue.dismissDropped();
  Account.become(1);
  Queue.redraw();
  out.back = { queue: waiting(), shown: Object.values(AgendaStore.getState().items).map((item) => item.name) };
  respond = null;
  return out;
}

(async () => {
  const out = {
    stuck_head:      await stuckHead(),
    signed_out_401:  await heldBack(401),
    too_many:        await heldBack(429),
    offline_worker:  await (async () => {
      fresh();
      add("Hello");
      respond = () => ({ status: 503, body: { offline: true } });
      await drained();
      respond = null;
      return { why: Queue.waitingFor(), attempts: Queue.loadQueue()[0].attempts || 0 };
    })(),
    edit_then_drag:  editThenDrag(),
    changed_elsewhere: await changedElsewhere("update"),
    deleted_changed:   await changedElsewhere("destroy"),
    try_again:       await tryAgain(),
    phantom_answer:  await phantomAnswer(),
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
    another_person: await anotherPerson(),
  };
  process.stdout.write(JSON.stringify(out));
  // Retries of the sends that found no connection are still waiting to go.
  process.exit(0);
})();

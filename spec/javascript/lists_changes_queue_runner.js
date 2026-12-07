// Drives the lists change queue with a stubbed browser and prints what
// happened at each step, as JSON for lists_changes_queue_spec.rb.
//
// `localStorage` is a plain map, `fetch` answers from a script the runner
// sets per step, and the Lists app's bridge records every copy it is handed.
const store = new Map();
const appCopies = [];
const requests = [];
const events = [];
let answer = null;
let uuidCounter = 0;

globalThis.localStorage = {
  getItem: (key) => (store.has(key) ? store.get(key) : null),
  setItem: (key, value) => store.set(key, String(value)),
  removeItem: (key) => store.delete(key),
  key: (index) => Array.from(store.keys())[index] ?? null,
  get length() {
    return store.size;
  },
};

globalThis.window = {
  crypto: {
    randomUUID: () => {
      uuidCounter += 1;
      return "00000000-0000-4000-8000-" + String(uuidCounter).padStart(12, "0");
    },
  },
  webkit: {
    messageHandlers: {
      lists: {
        postMessage: (message) => {
          appCopies.push(JSON.parse(JSON.stringify(message)));
          return Promise.resolve({ ok: true });
        },
      },
    },
  },
  addEventListener: () => {},
};

globalThis.document = {
  querySelector: () => null,
  dispatchEvent: (event) => events.push([event.type, event.detail]),
};
globalThis.CustomEvent = class {
  constructor(type, init) {
    this.type = type;
    this.detail = init?.detail;
  }
};

globalThis.fetch = (url, init) => {
  const body = JSON.parse(init.body);
  requests.push({ url, uuids: body.changes.map((change) => change.uuid) });
  if (answer === "offline") return Promise.reject(new TypeError("Failed to fetch"));
  if (answer === "server_error") return Promise.resolve({ ok: false, status: 503, json: async () => ({}) });

  const results = body.changes.map((change) => ({
    uuid: change.uuid,
    status: answer === "missing" ? "missing" : "applied",
  }));
  return Promise.resolve({ ok: true, status: 200, json: async () => ({ results }) });
};

const queue = await import("../../app/javascript/src/lists/changes_queue.js");

const settle = () => new Promise((resolve) => setTimeout(resolve, 5));
const kinds = () => queue.pending().map((change) => change.kind);
const out = {};

// Offline: a tick and an add are kept, in order, and handed to the app.
answer = "offline";
const tick = queue.enqueue({ list_id: 7, kind: "check", item: "41" });
out.kept_before_any_send = kinds();
out.app_copy_after_first_write = appCopies.at(-1).args.queue.map((change) => change.uuid);
out.tick_has_uuid_and_time = Boolean(tick.uuid && tick.pressed_at);
queue.enqueue({ list_id: 7, kind: "add", name: "Milk" });
await queue.flush();
out.offline_keeps = kinds();

// The same name retyped twice while waiting is sent once.
queue.enqueue({ list_id: 7, kind: "edit", item: "41", field: "name", value: "Eggs" });
queue.enqueue({ list_id: 7, kind: "edit", item: "41", field: "name", value: "Eggs (dozen)" });
out.edits_waiting = queue.pending().filter((change) => change.kind === "edit").map((change) => change.value);

// A 5xx is no answer: everything stays.
answer = "server_error";
await queue.flush();
out.server_error_keeps = kinds();

// Signal back: one request, oldest first, and the queue is empty after.
answer = "applied";
requests.length = 0;
await queue.flush();
await settle();
out.sent_in_order = requests[0]?.uuids.length === 3 && requests[0].uuids[0] === tick.uuid;
out.after_answer = kinds();
out.app_copy_after_answer = appCopies.at(-1).args.queue.length;
out.answered_event = events.some(([type]) => type === "lists:changes-answered");

// A change whose list is gone is answered, so it is dropped, not retried.
queue.enqueue({ list_id: 99, kind: "uncheck", item: "5" });
answer = "missing";
await queue.flush();
await settle();
out.missing_dropped = kinds();

// The old per-list queue moves across once, with uuids.
store.set(
  "list_queue_12",
  JSON.stringify([
    "Bread",
    { type: "check", id: 3, checked: false },
    { type: "edit", id: 4, field: "category", value: "Dairy" },
    { type: "reorder" },
  ]),
);
answer = "offline";
queue.migrateLegacy();
out.migrated = queue.pending(12).map((change) => [change.kind, change.item ?? change.name]);
out.legacy_key_left = store.has("list_queue_12");
out.migrated_have_uuids = queue.pending(12).every((change) => /^[0-9a-f-]{36}$/.test(change.uuid));

console.log(JSON.stringify(out));

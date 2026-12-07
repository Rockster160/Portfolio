// Every change made on a lists page, kept on the device until the server has
// answered for it.
//
// A change is saved here BEFORE it is drawn, so whatever happens next (no
// signal, the app closed a second later, the phone locked) it is still here
// and still goes. Each one carries a uuid minted at the tap. The server keeps
// what it has carried out by that uuid (ListChanges), so sending the same
// change twice, from here and from the Lists app's own background upload,
// changes the list once.
//
// In the Lists app, every write is also handed to the app (`listQueue`), which
// keeps its own copy outside the web view and sends it from the background
// once the app is closed.
//
// A change: { uuid, list_id, kind, item, name, section_id, field, value, pressed_at }
//   kind  add | check | uncheck | remove | edit
//   item  an item id, or "client:<uuid of its add>" for one added here that
//         the server hasn't numbered yet

const KEY = "lists.changes";
const LEGACY_PREFIX = "list_queue_";
const BATCH = 50;
const MAX_RETRY_MS = 60 * 1000;

let inFlight = false;
let retryTimer = null;
let retryDelay = 2000;
const listeners = new Set();

export function uuid() {
  if (window.crypto && typeof window.crypto.randomUUID === "function") {
    return window.crypto.randomUUID();
  }
  const bytes = new Uint8Array(16);
  (window.crypto || window.msCrypto).getRandomValues(bytes);
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  const hex = Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");
  return [
    hex.slice(0, 8),
    hex.slice(8, 12),
    hex.slice(12, 16),
    hex.slice(16, 20),
    hex.slice(20),
  ].join("-");
}

export function pending(listId) {
  const all = load();
  if (listId === undefined || listId === null) return all;
  return all.filter((change) => String(change.list_id) === String(listId));
}

export function onChange(fn) {
  listeners.add(fn);
  return () => listeners.delete(fn);
}

function load() {
  try {
    const raw = JSON.parse(localStorage.getItem(KEY));
    return Array.isArray(raw) ? raw : [];
  } catch (_e) {
    return [];
  }
}

function save(queue) {
  try {
    localStorage.setItem(KEY, JSON.stringify(queue));
  } catch (_e) {
    // Storage refused: the app's own copy (below) still has it.
  }
  mirrorToApp(queue);
  listeners.forEach((fn) => {
    try {
      fn(queue);
    } catch (_e) {
      // One listener failing never stops the queue.
    }
  });
}

function appBridge() {
  return window.webkit?.messageHandlers?.lists || null;
}

// Resolves once the app has written its copy, or straight away outside it.
function mirrorToApp(queue) {
  const bridge = appBridge();
  if (!bridge) return Promise.resolve(true);
  try {
    return Promise.resolve(
      bridge.postMessage({ name: "listQueue", args: { queue: queue } }),
    ).catch(() => false);
  } catch (_e) {
    return Promise.resolve(false);
  }
}

// An edit to the same field of the same item replaces one still waiting, so a
// name retyped five times offline is sent once.
export function enqueue(change) {
  const entry = Object.assign(
    { uuid: uuid(), pressed_at: new Date().toISOString() },
    change,
  );
  entry.list_id = Number(entry.list_id) || entry.list_id;

  let queue = load();
  if (entry.kind === "edit") {
    queue = queue.filter(
      (other) =>
        !(
          other.kind === "edit" &&
          String(other.list_id) === String(entry.list_id) &&
          other.item === entry.item &&
          other.field === entry.field
        ),
    );
  }
  queue.push(entry);
  save(queue);
  flushSoon();
  return entry;
}

function csrfToken() {
  return document.querySelector("meta[name=csrf-token]")?.getAttribute("content") || "";
}

export function flushSoon() {
  clearTimeout(retryTimer);
  retryTimer = setTimeout(flush, 0);
}

function scheduleRetry() {
  clearTimeout(retryTimer);
  retryTimer = setTimeout(flush, retryDelay);
  retryDelay = Math.min(retryDelay * 2, MAX_RETRY_MS);
}

// Sends what's waiting, oldest first. Every change the server answers for is
// done with, whatever the answer: one whose list or item is gone can never
// land, and keeping it would hold the rest up forever. No answer at all (no
// signal, a 5xx, signed out) keeps everything for the next try.
export function flush() {
  if (inFlight) return Promise.resolve(false);

  const batch = load().slice(0, BATCH);
  if (batch.length === 0) {
    retryDelay = 2000;
    return Promise.resolve(true);
  }

  inFlight = true;
  return fetch("/lists/changes", {
    method: "POST",
    credentials: "same-origin",
    headers: {
      "Content-Type": "application/json",
      Accept: "application/json",
      "X-CSRF-Token": csrfToken(),
      "X-Requested-With": "XMLHttpRequest",
    },
    body: JSON.stringify({ changes: batch }),
  })
    .then((resp) => {
      if (!resp.ok) throw new Error("status " + resp.status);
      return resp.json();
    })
    .then((json) => {
      const answers = {};
      (json.results || []).forEach((result) => {
        answers[result.uuid] = result;
      });
      const queue = load().filter((change) => !answers[change.uuid]);
      inFlight = false;
      retryDelay = 2000;
      save(queue);
      document.dispatchEvent(
        new CustomEvent("lists:changes-answered", { detail: answers }),
      );
      if (queue.length > 0) flushSoon();
      return true;
    })
    .catch(() => {
      inFlight = false;
      scheduleRetry();
      return false;
    });
}

// The page's queue before changes carried uuids: one localStorage key per
// list, entries without ids. Moved over once, so nothing typed offline on an
// older copy of the page is lost.
export function migrateLegacy() {
  const keys = [];
  for (let i = 0; i < localStorage.length; i++) {
    const key = localStorage.key(i);
    if (key && key.startsWith(LEGACY_PREFIX)) keys.push(key);
  }
  if (keys.length === 0) return;

  const queue = load();
  keys.forEach((key) => {
    const listId = Number(key.slice(LEGACY_PREFIX.length));
    let entries = [];
    try {
      entries = JSON.parse(localStorage.getItem(key)) || [];
    } catch (_e) {
      entries = [];
    }
    entries.forEach((entry) => {
      if (typeof entry === "string") entry = { type: "create", name: entry };
      const base = { uuid: uuid(), list_id: listId, pressed_at: new Date().toISOString() };
      if (entry.type === "create" && entry.name) {
        queue.push(Object.assign(base, { kind: "add", name: entry.name, section_id: entry.sectionId || null }));
      } else if (entry.type === "check" && entry.id) {
        queue.push(Object.assign(base, { kind: entry.checked ? "check" : "uncheck", item: String(entry.id) }));
      } else if (entry.type === "edit" && entry.id) {
        queue.push(Object.assign(base, { kind: "edit", item: String(entry.id), field: entry.field, value: entry.value }));
      }
    });
    localStorage.removeItem(key);
  });
  save(queue);
}

// Re-sends the whole queue to the app, so a copy the app lost (reinstalled,
// signed out and back in) is rebuilt from the page's.
export function mirror() {
  return mirrorToApp(load());
}

window.addEventListener("online", () => flushSoon());

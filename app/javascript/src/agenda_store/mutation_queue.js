// Offline-first mutation queue for the agenda PWA. Mirrors the Chores
// pattern: every mutation writes to BOTH the AgendaStore (optimistic
// state) AND the persisted queue BEFORE attempting any network. The
// user can dismiss the app the instant they click — the queue replays
// next time the app opens, in the background if a tab is alive, on a
// fresh boot otherwise.
//
// Contract per queue item:
//   {
//     client_mutation_id: <uuid>,     // identity across retries / dedup
//     queued_at:          <iso8601>,  // user's wall-clock at click time
//     kind:               <"create"|"update"|"destroy"|"complete"|"rsvp">,
//     url:                <string>,   // mutation endpoint
//     method:             <"POST"|"PATCH"|"DELETE">,
//     body:               <object>,   // request payload (client_mutation_id embedded)
//     temp_id?:           <"temp:..."> // optimistic id, swapped on confirm
//   }
//
// Each op has a localStorage entry of its own, keyed by the order it was made
// in. Two pages open at once (a tab and the app, a page being replaced) each
// write only the ops they add or finish, so neither can put back a list from
// before the other's. When storage is full the cached calendar gives up its
// room, since the server has all of that, and an op that still doesn't fit is
// kept in memory and sent from there.
//
// Flush strategy:
//   * single-flight; concurrent flush() calls collapse into one drain
//   * head-of-line: drain in FIFO so order is preserved
//   * 4xx → permanent failure; drop the op into the "dropped" bucket
//     so the existing dismissable banner surfaces it. The optimistic
//     store mutation stays — the user manually undoes if needed.
//   * 5xx / network → exponential backoff, halt and retry on next
//     online/visibility/connect trigger
//   * 200 with `deduped: true` → idempotent retry confirmed; treat as
//     a normal success
//
// The Service Worker is set to network-only for mutations and returns
// a synthetic 503 when offline, so the queue's offline fallback kicks
// in seamlessly without page-side network detection logic.

const OP_PREFIX    = "agenda:mutation_op:v2:";
// The whole queue in one entry, as pages used to keep it. Read once and split up.
const LIST_KEY     = "agenda:mutation_queue:v1";
// The store's own cache of the calendar (store.js).
const CACHE_KEY    = "agenda:store:v1";
const DROPPED_KEY  = "agenda:mutation_dropped:v1";
const TAB_ID_KEY   = "agenda:tab_id:v1";
const REAL_IDS_KEY = "agenda:real_ids:v1";

function newMutationId() {
  if (typeof window !== "undefined" && window.crypto && window.crypto.randomUUID) {
    return window.crypto.randomUUID();
  }
  return `m-${Date.now()}-${Math.random().toString(36).slice(2, 12)}`;
}

function newTempId() {
  return `temp:${newMutationId()}`;
}

function tabId() {
  try {
    let id = sessionStorage.getItem(TAB_ID_KEY);
    if (!id) {
      id = newMutationId();
      sessionStorage.setItem(TAB_ID_KEY, id);
    }
    return id;
  } catch (_) {
    return "no-storage";
  }
}

// Ops storage wouldn't take, by key.
const unstored = new Map();
let lastPlace = 0;

// Where an op goes in line: after every one made before it.
function nextPlace() {
  lastPlace = Math.max(Date.now(), lastPlace + 1);
  return lastPlace;
}

const keyOf = (op) => `${OP_PREFIX}${String(op.place).padStart(15, "0")}:${op.client_mutation_id}`;

function storedKeys() {
  const keys = [];
  try {
    for (let i = 0; i < localStorage.length; i += 1) {
      const key = localStorage.key(i);
      if (key && key.startsWith(OP_PREFIX)) keys.push(key);
    }
  } catch (_) { /* storage disabled: everything is in `unstored` */ }
  return keys;
}

function readOp(key) {
  if (unstored.has(key)) return unstored.get(key);
  try { return JSON.parse(localStorage.getItem(key)); }
  catch (_) { return null; }
}

function splitOldList() {
  let old = null;
  try { old = localStorage.getItem(LIST_KEY); }
  catch (_) { return; }
  if (!old) return;
  let ops = [];
  try { ops = JSON.parse(old) || []; }
  catch (_) { /* unreadable, so there's nothing to carry over */ }
  localStorage.removeItem(LIST_KEY);
  ops.forEach((op) => writeOp(Object.assign({}, op, { place: nextPlace() })));
}

function loadQueue() {
  splitOldList();
  return Array.from(new Set(storedKeys().concat(Array.from(unstored.keys()))))
    .sort()
    .map(readOp)
    .filter(Boolean);
}

function writeOp(op) {
  const key = keyOf(op);
  const text = JSON.stringify(op);
  unstored.delete(key);
  try {
    localStorage.setItem(key, text);
    return;
  } catch (_) { /* full: make room and try again */ }
  try {
    localStorage.removeItem(CACHE_KEY);
    localStorage.setItem(key, text);
  } catch (err) {
    console.error("[agenda queue] not stored, sending from memory", err);
    unstored.set(key, op);
  }
}

function saveOp(op) {
  writeOp(op);
  notifySubscribers();
}

function removeOps(ops) {
  ops.forEach((op) => {
    const key = keyOf(op);
    unstored.delete(key);
    try { localStorage.removeItem(key); } catch (_) { /* storage disabled */ }
  });
  notifySubscribers();
}

function loadDropped() {
  try { return JSON.parse(localStorage.getItem(DROPPED_KEY) || "[]"); }
  catch (_) { return []; }
}

function saveDropped(list) {
  try { localStorage.setItem(DROPPED_KEY, JSON.stringify(list)); }
  catch (err) { console.error("[agenda queue] dropped persist failed", err); }
  notifySubscribers();
}

// ----- subscription -----

const subscribers = new Set();
function subscribe(fn) {
  subscribers.add(fn);
  return () => subscribers.delete(fn);
}
function notifySubscribers() {
  subscribers.forEach((fn) => {
    try { fn(loadQueue(), loadDropped()); }
    catch (err) { console.warn("[agenda queue] subscriber error", err); }
  });
}

// Cross-tab coordination — when another tab drains an op, refresh our
// view of the queue (badge, dropped banner). The dedup_key + server's
// client_mutation_id idempotency prevent double-send.
if (typeof window !== "undefined") {
  window.addEventListener("storage", (e) => {
    if (e.key?.startsWith(OP_PREFIX) || e.key === DROPPED_KEY) notifySubscribers();
  });
  // Belt-and-braces re-notify on focus/visibility/online — if a
  // subscriber missed an update (e.g. the badge was painted before the
  // mutation queue module finished loading, or a cross-tab storage
  // event got dropped by the browser under load), the spinner can
  // otherwise stay visible after the underlying queue is empty.
  // Cheap idempotent call — subscribers all read the live queue length.
  ["focus", "online"].forEach((evt) => {
    window.addEventListener(evt, () => notifySubscribers());
  });
  if (typeof document !== "undefined") {
    document.addEventListener("visibilitychange", () => {
      if (document.visibilityState === "visible") notifySubscribers();
    });
  }
}

// ----- temp ids -----
//
// An event can be changed, answered or shared before its own save has landed.
// Those ops name it by its `temp:` id, and wait behind the save in the queue.
// Once the save answers, the real id takes the temp one's place in every op
// still waiting, and is remembered for ops made later from a page that hasn't
// redrawn yet. A repeating event is the same, and its dates carry its id
// inside theirs (`p-temp:…-2026-01-05`).

const REAL_IDS_KEPT = 200;

function loadRealIds() {
  try { return JSON.parse(localStorage.getItem(REAL_IDS_KEY) || "{}") || {}; }
  catch (_) { return {}; }
}

function rememberRealId(tempId, realId) {
  const known = Object.entries(loadRealIds()).filter(([key]) => key !== tempId);
  const kept = known.slice(-(REAL_IDS_KEPT - 1)).concat([[tempId, String(realId)]]);
  try { localStorage.setItem(REAL_IDS_KEY, JSON.stringify(Object.fromEntries(kept))); }
  catch (err) { console.error("[agenda queue] id persist failed", err); }
}

// The date a repeating event's own id is followed by is no part of the temp id.
const TEMP_ID = /temp(?::|%3A)([\w-]+?)(?=-\d{4}-\d{2}-\d{2}(?!\d)|[^\w-]|$)/i;

function realIdFor(id) {
  const text = String(id);
  const found = TEMP_ID.exec(text);
  const realId = found && loadRealIds()[`temp:${found[1]}`];
  return realId ? text.replace(found[0], realId) : text;
}

const creates = (op) => op.kind === "create" || op.kind === "create-schedule";

function tempIdOf(op) {
  const found = TEMP_ID.exec(`${op.url || ""} ${creates(op) ? "" : op.target_id || ""}`);
  return found ? `temp:${found[1]}` : null;
}

function swapId(op, fromId, toId) {
  const swap = (text) => (text == null ? text : String(text)
    .split(encodeURIComponent(fromId)).join(encodeURIComponent(toId))
    .split(fromId).join(toId));
  return Object.assign({}, op, {
    url:       swap(op.url),
    target_id: swap(op.target_id),
    dedup_key: swap(op.dedup_key),
  });
}

function withRealId(op) {
  const tempId = tempIdOf(op);
  const realId = tempId && loadRealIds()[tempId];
  return realId ? swapId(op, tempId, realId) : op;
}

// Whether something changed here on this item is still on its way to the server.
function hasPendingFor(id) {
  if (id == null) return false;
  const wanted = String(id);
  return loadQueue().some((op) => op.target_id != null && String(op.target_id) === wanted);
}

// ----- enqueue -----

// Adds an op to the queue. If an op with the same `client_mutation_id`
// or a same-target `dedup_key` already sits there (e.g. user typed,
// paused, typed again), the latest body wins but the original
// client_mutation_id + queued_at are preserved so the server's
// idempotency lookup still matches the first attempt.
function enqueue(op) {
  if (!op || !op.url || !op.method) return;
  op = withRealId(op);
  const q = loadQueue();
  const stamped = Object.assign({
    queued_at:          new Date().toISOString(),
    client_mutation_id: op.client_mutation_id || newMutationId(),
  }, op, { place: nextPlace() });

  // The op being sent right now is already on its way as it was, so a newer
  // version of it goes behind it rather than into it.
  const idx = q.findIndex((p) => p.client_mutation_id !== sendingId && (
    p.client_mutation_id === stamped.client_mutation_id ||
    (op.dedup_key && p.dedup_key === op.dedup_key)
  ));
  if (idx >= 0) {
    // Preserve the original identity but update body + payload to the
    // freshest version so a debounced typed edit collapses cleanly. What a
    // refusal puts back is how things were before the first of them.
    if (q[idx].revert) stamped.revert = q[idx].revert;
    stamped.client_mutation_id = q[idx].client_mutation_id;
    stamped.queued_at          = q[idx].queued_at;
    stamped.place              = q[idx].place;
  }
  saveOp(stamped);
  // `requestedId` is the id the caller made, which a dedup collapse
  // above may have swapped for the earlier op's.
  if (typeof window !== "undefined") {
    window.dispatchEvent(new CustomEvent("agenda:mutation-enqueued", {
      detail: { requestedId: op.client_mutation_id, op: stamped },
    }));
  }
  return stamped;
}

// Resolves with the server's response once the op with this id
// drains, or null if the server refused it. Only this tab's waiters:
// another tab draining the op leaves them pending.
const resolvedWaiters = new Map();
function whenResolved(clientMutationId) {
  return new Promise((resolve) => {
    const waiting = resolvedWaiters.get(clientMutationId) || [];
    waiting.push(resolve);
    resolvedWaiters.set(clientMutationId, waiting);
  });
}
function settleWaiters(op, payload) {
  const waiting = resolvedWaiters.get(op.client_mutation_id);
  if (!waiting) return;
  resolvedWaiters.delete(op.client_mutation_id);
  waiting.forEach((resolve) => resolve(payload));
}

// ----- flush -----

let flushing = false;
let sendingId = null;
let backoffMs = 0;

// When each item was last saved from here, by the server's clock. An op made
// before that answer came back would carry an earlier time than the row it's
// changing and be turned away as out of date, by nothing but the person's own
// previous change.
const savedAt = new Map();

function mutationTime(op) {
  const queued = Date.parse(op.queued_at) || Date.now();
  return Math.max(queued, savedAt.get(String(op.target_id)) || 0);
}
// 500ms first retry (was 2s) — the pending-spinner badge is keyed off
// queue length, so a single transient 5xx used to keep the badge
// visible for 2 full seconds after the underlying mutation actually
// recovered on retry. 500ms still gives a real server breathing room
// without that visual lag.
const BACKOFF_BASE = 500;
const BACKOFF_CAP  = 60_000;

async function flush() {
  if (flushing) return;
  flushing = true;
  try {
    while (true) {
      const q = loadQueue();
      if (q.length === 0) { backoffMs = 0; return; }

      const op = q[0];
      const orphan = tempIdOf(op);
      // Its event was never saved, so there's nothing for it to change.
      if (orphan && !q.some((p) => creates(p) && p.target_id === orphan)) {
        popHead(op);
        settleWaiters(op, null);
        continue;
      }

      let res;
      sendingId = op.client_mutation_id;
      try {
        res = await fetch(op.url, {
          method:      op.method,
          credentials: "same-origin",
          headers: {
            "Content-Type":         "application/json",
            "Accept":               "application/json",
            "X-CSRF-Token":         csrfToken(),
            "X-Requested-With":     "XMLHttpRequest",
            "X-Client-Mutation-At": String(mutationTime(op)),
            "X-Agenda-Tab-Id":      tabId(),
          },
          body: op.body ? JSON.stringify(op.body) : undefined,
        });
      } catch (_e) {
        // Network drop — leave queued, schedule a retry. The page-side
        // resume triggers (online / visibility / Monitor reconnect) will
        // call flush() again.
        scheduleRetry();
        return;
      }

      // A page instead of an answer: the login page a signed-out request is sent on to. Nothing
      // was saved, so it waits for them to be signed in again.
      if (res.ok && isPage(res)) {
        scheduleRetry();
        return;
      }

      if (res.ok || res.status === 409) {
        // 200 / 201 / 204: server accepted. 409: server has a fresher
        // version and gave us the canonical row — either way the op is
        // resolved; drop the head of the queue. The response (if JSON)
        // feeds the store reconciliation hook.
        const payload = await readJson(res);
        const saved = payload && payload.current && typeof payload.current === "object" ? payload.current : payload;
        // `updated_at` is in whole seconds, so the next one up covers all of it.
        if (saved?.id && saved.updated_at) savedAt.set(String(saved.id), (Number(saved.updated_at) + 1) * 1000);
        popHead(op);
        // An answer about another id is the event under the one it has now: its first real id, or
        // the row a date of a repeating event just got.
        const targetId = op.target_id && String(op.target_id);
        const named = saved?.presentation_attrs || (op.kind === "create-schedule" && saved?.id);
        if (targetId && named && String(saved.id) !== targetId) {
          if (targetId.startsWith("temp:")) rememberRealId(targetId, saved.id);
          loadQueue().forEach((waiting) => {
            if (waiting.target_id !== targetId && tempIdOf(waiting) !== targetId) return;
            saveOp(swapId(waiting, targetId, String(saved.id)));
          });
        }
        // Clear pending UI markers BEFORE the reconciler runs — same
        // contract as `queue_reconciler.js#clearPendingMarkers` but lives
        // here as a backstop so the lifecycle never depends on a single
        // hook firing. A failure inside `onMutationResolved` (subscriber
        // throws, store guard short-circuits, etc.) used to strand the
        // row in `.is-pending` forever; doing it here guarantees the
        // class clears on every successful resolve.
        clearPendingMarkersForOp(op, payload);
        if (payload && typeof onMutationResolved === "function") {
          try { onMutationResolved(op, payload, { conflict: res.status === 409 }); }
          catch (err) { console.warn("[agenda queue] reconcile hook error", err); }
        }
        settleWaiters(op, payload || {});
        backoffMs = 0;
        continue;
      }

      if (res.status >= 400 && res.status < 500) {
        // Permanent failure — drop into the user-visible dismissable
        // bucket so they see what didn't apply. The reconcile hook is
        // told, so a refused create can come off the screen; any other
        // optimistic change stays put for the user to revert.
        const refusal = await readJson(res);
        popHead(op);
        if (creates(op) && op.target_id) dropDependents(op.target_id);
        const dropped = loadDropped();
        dropped.push({
          client_mutation_id: op.client_mutation_id,
          url:                op.url,
          method:             op.method,
          status:             res.status,
          name:               opName(op),
          error:              [].concat(refusal?.errors || refusal?.error || [])[0] || null,
          dropped_at:         new Date().toISOString(),
        });
        saveDropped(dropped);
        if (typeof onMutationResolved === "function") {
          try { onMutationResolved(op, null, { refused: true }); }
          catch (err) { console.warn("[agenda queue] reconcile hook error", err); }
        }
        settleWaiters(op, null);
        continue;
      }

      // 5xx — transient. Halt + retry.
      scheduleRetry();
      return;
    }
  } finally {
    sendingId = null;
    flushing = false;
  }
}

// What the event an op is about is called.
function opName(op) {
  const item = typeof window !== "undefined" && op.target_id && window.AgendaStore?.findItem?.(op.target_id);
  return op.name || op.body?.agenda_item?.name || op.body?.agenda_schedule?.name || (item && item.name) || null;
}

// Everything waiting on an event the server wouldn't save.
function dropDependents(tempId) {
  const gone = loadQueue().filter((op) => tempIdOf(op) === tempId);
  if (!gone.length) return;
  removeOps(gone);
  gone.forEach((op) => settleWaiters(op, null));
}

// Gives up on one that hasn't been sent, as if the server had turned it down,
// but with nothing to tell the person: they're the one who dropped it.
function drop(clientMutationId) {
  const op = loadQueue().find((p) => p.client_mutation_id === clientMutationId);
  if (!op) return;
  removeOps([op]);
  if (creates(op) && op.target_id) dropDependents(op.target_id);
  if (typeof onMutationResolved === "function") {
    try { onMutationResolved(op, null, { refused: true }); }
    catch (err) { console.warn("[agenda queue] reconcile hook error", err); }
  }
  settleWaiters(op, null);
}

function popHead(op) {
  sendingId = null;
  removeOps([op]);
}

function isPage(res) {
  return /text\/html/i.test(res.headers?.get?.("content-type") || "");
}

// Events drawn here that never saved and have nothing waiting to send them: what was made is
// gone, so they come off the calendar and the "wasn't saved" notice names them.
function dropUnsendable() {
  const store = window.AgendaStore;
  if (!store) return;
  const { items, schedules } = store.getState();
  const waiting = new Set(loadQueue().map((op) => String(op.target_id)));
  const lost = (rows) => Object.values(rows).filter((row) => (
    String(row.id).startsWith("temp:") && !waiting.has(String(row.id)) && !loadRealIds()[row.id]
  ));
  const gone = [...lost(items), ...lost(schedules)];
  if (!gone.length) return;
  lost(items).forEach((row) => store.removeItem(row.id));
  lost(schedules).forEach((row) => store.removeSchedule(row.id));
  saveDropped(loadDropped().concat(gone.map((row) => ({
    client_mutation_id: row.client_mutation_id || row.id,
    name:               row.name || null,
    error:              null,
    dropped_at:         new Date().toISOString(),
  }))));
}

// Strip the optimistic `.is-pending` / `.is-pending-delete` markers stamped
// in `agenda.js` at submit time. Matched DOM nodes are anything carrying
// the op's `target_id` OR the canonical id returned in the response, so a
// `temp:` row swapped out by `upsertItem`'s reconciliation still gets
// cleaned up properly.
function clearPendingMarkersForOp(op, payload) {
  if (typeof document === "undefined") return;
  const itemPayload = payload && payload.current && typeof payload.current === "object"
    ? payload.current
    : payload;
  const ids = new Set();
  if (op && op.target_id) ids.add(String(op.target_id));
  if (itemPayload && itemPayload.id) ids.add(String(itemPayload.id));
  ids.forEach((id) => {
    if (!id) return;
    const esc = (window.CSS && window.CSS.escape)
      ? window.CSS.escape(id)
      : String(id).replace(/"/g, '\\"');
    document.querySelectorAll(`[data-item-id="${esc}"]`).forEach((el) => {
      el.classList.remove("is-pending");
      el.classList.remove("is-pending-delete");
    });
  });
}

function scheduleRetry() {
  backoffMs = Math.min(backoffMs ? backoffMs * 2 : BACKOFF_BASE, BACKOFF_CAP);
  setTimeout(() => { flush().catch(() => {}); }, backoffMs);
}

async function readJson(res) {
  try { return await res.json(); }
  catch (_) { return null; }
}

function csrfToken() {
  const meta = document.querySelector('meta[name="csrf-token"]');
  return meta ? meta.getAttribute("content") : "";
}

// Reconciliation hook — set by the bootstrap script so the queue can
// dispatch into the store without a circular import. Receives:
//   onMutationResolved(op, responsePayload, { conflict })
let onMutationResolved = null;
function setReconcileHook(fn) { onMutationResolved = fn; }

// ----- dropped bucket -----

function dismissDropped() {
  saveDropped([]);
}

// ----- public surface -----

const AgendaMutationQueue = {
  enqueue,
  flush,
  drop,
  loadQueue,
  loadDropped,
  dismissDropped,
  subscribe,
  setReconcileHook,
  whenResolved,
  hasPendingFor,
  dropUnsendable,
  realIdFor,
  newMutationId,
  newTempId,
  tabId,
  DROPPED_KEY,
};

if (typeof module !== "undefined" && module.exports) module.exports = AgendaMutationQueue;
if (typeof window !== "undefined") {
  window.AgendaMutationQueue = AgendaMutationQueue;
  // Auto-drain on connectivity returning so a pending queue replays
  // immediately when the user comes back online — they don't have to
  // wait for a render tick or interaction.
  window.addEventListener("online", () => flush().catch(() => {}));
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "visible") flush().catch(() => {});
  });
  // On page load, drain whatever sat in the queue from a previous
  // session (offline edit + browser quit, app killed mid-flight).
  window.addEventListener("load", () => flush().catch(() => {}));
}

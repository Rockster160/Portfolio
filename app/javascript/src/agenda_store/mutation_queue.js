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
//   * signed out (401, or the login page) / 408 / 429 → nothing is wrong with
//     the op, so it waits, and `waitingFor()` says why
//   * any other 4xx → permanent failure; the whole op goes into the "dropped"
//     bucket, which the banner names and can send again. The optimistic
//     store mutation stays — the user manually undoes if needed.
//   * 409 → the same, except the server's copy is shown: it was changed
//     somewhere else since
//   * 5xx / network → exponential backoff, halt and retry on next
//     online/visibility/connect trigger. An op that has had several 5xx lets
//     the ones about other things go ahead of it.
//   * 200 with `deduped: true` → idempotent retry confirmed; treat as
//     a normal success
//
// The Service Worker is set to network-only for mutations and returns
// a synthetic 503 when offline, so the queue's offline fallback kicks
// in seamlessly without page-side network detection logic.

const Account = require("./account");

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

// This person's waiting changes, in order.
function loadQueue() {
  splitOldList();
  return Array.from(new Set(storedKeys().concat(Array.from(unstored.keys()))))
    .sort()
    .map(readOp)
    .filter((op) => op && Account.owns(op.user_id));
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

// Whether a change is only in this page, and gone if it's closed before saving.
function inMemory() { return unstored.size > 0; }

// The refused changes storage wouldn't take, everyone's.
let unstoredDropped = null;

function allDropped() {
  if (unstoredDropped) return unstoredDropped;
  try { return JSON.parse(localStorage.getItem(DROPPED_KEY) || "[]") || []; }
  catch (_) { return []; }
}

function loadDropped() {
  return allDropped().filter((entry) => Account.owns(entry.user_id));
}

function saveDropped(list) {
  const others = allDropped().filter((entry) => !Account.owns(entry.user_id));
  const all = others.concat(list.map((entry) => Object.assign({ user_id: Account.current() }, entry)));
  writeDropped(all);
  notifySubscribers();
}

function writeDropped(all) {
  const text = JSON.stringify(all);
  unstoredDropped = null;
  try {
    localStorage.setItem(DROPPED_KEY, text);
    return;
  } catch (_) { /* full: make room and try again */ }
  try {
    localStorage.removeItem(CACHE_KEY);
    localStorage.setItem(DROPPED_KEY, text);
  } catch (err) {
    console.error("[agenda queue] refused changes not stored", err);
    unstoredDropped = all;
  }
}

// ----- someone else signing in -----

// Marks what's waiting as `userId`'s, with how each event looks here, before the calendar is
// cleared for someone else.
function setAside(userId) {
  loadQueue().forEach((op) => {
    writeOp(Object.assign({}, op, { user_id: userId, drawn: drawnFor(op) }));
  });
  writeDropped(allDropped().map((entry) => (
    Account.owns(entry.user_id) ? Object.assign({}, entry, { user_id: userId }) : entry
  )));
}

// Puts events with a waiting change back on a calendar that was cleared since.
function redraw() {
  loadQueue().forEach((op) => draw(op, op.drawn));
}

// How the event an op is about looks here now.
function drawnFor(op) {
  const store = window.AgendaStore;
  if (!store || op.target_id == null) return null;
  if (op.kind === "create-schedule") return { schedule: store.getSchedule(op.target_id) };
  return { item: store.getItem(op.target_id) };
}

function draw(op, drawn, { over = false } = {}) {
  const store = window.AgendaStore;
  if (!store) return;
  if (drawn?.schedule && (over || !store.getSchedule(drawn.schedule.id))) store.upsertSchedule(drawn.schedule);
  if (drawn?.item && (over || !store.getItem(drawn.item.id))) store.patchItem(drawn.item);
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
// paused, typed again), the two become one under the original
// client_mutation_id + queued_at, so the server's idempotency lookup still
// matches the first attempt. An edit keeps the fields only the earlier one
// changed.
function enqueue(op) {
  if (!op || !op.url || !op.method) return;
  op = withRealId(op);
  const q = loadQueue();
  const now = new Date().toISOString();
  const stamped = Object.assign({
    queued_at:          now,
    client_mutation_id: op.client_mutation_id || newMutationId(),
    user_id:            Account.current(),
  }, op, { place: nextPlace() });

  // The op being sent right now is already on its way as it was, so a newer
  // version of it goes behind it rather than into it. Only the last one can take
  // it: going into an earlier one would move it ahead of what came between.
  const waiting = q.filter((p) => p.client_mutation_id !== sendingId && (
    p.client_mutation_id === stamped.client_mutation_id ||
    (op.dedup_key && p.dedup_key === op.dedup_key)
  )).pop();
  const body = waiting && mergedBody(waiting, op);
  if (body !== undefined) {
    // What a refusal puts back is how things were before the first of them.
    if (waiting.revert) stamped.revert = waiting.revert;
    stamped.body               = body;
    stamped.client_mutation_id = waiting.client_mutation_id;
    stamped.queued_at          = waiting.queued_at;
    stamped.changed_at         = now;
    stamped.place              = waiting.place;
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

// What the server is sent for two edits of one event made before either was
// sent, or undefined when they have to go separately: edits of different parts of
// a series, and a rule set by the first that a field of the second would contradict.
function mergedBody(waiting, op) {
  const before = waiting.body?.agenda_item;
  const after = op.body?.agenda_item;
  if (!before || !after) return op.body || null;
  const scopeOf = (body) => body.scope || "occurrence";
  if (scopeOf(waiting.body) !== scopeOf(op.body)) return undefined;
  if (waiting.body.agenda_schedule && !op.body.agenda_schedule) return undefined;
  return Object.assign({}, waiting.body, op.body, { agenda_item: Object.assign({}, before, after) });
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
  const queued = Date.parse(op.changed_at || op.queued_at) || Date.now();
  return Math.max(queued, savedAt.get(String(op.target_id)) || 0);
}
// 500ms first retry (was 2s) — the pending-spinner badge is keyed off
// queue length, so a single transient 5xx used to keep the badge
// visible for 2 full seconds after the underlying mutation actually
// recovered on retry. 500ms still gives a real server breathing room
// without that visual lag.
const BACKOFF_BASE = 500;
const BACKOFF_CAP  = 60_000;

// Five-hundreds on one op before others stop waiting for it.
const STUCK_AFTER = 3;

// Why nothing is being sent: "offline", "signed_out", "trouble", or null.
let stalled = null;
function setStalled(why) {
  if (stalled === why) return;
  stalled = why;
  notifySubscribers();
}
function waitingFor() { return loadQueue().length ? stalled : null; }

// Asks who is signed in ahead of the first send (sync.js). Answers "ok", or what
// `waitingFor` should say.
let checkUser = null;
function setUserCheck(fn) { checkUser = fn; }

// What an op is about. Ops that share any of these keep their order: a date of a
// repeating event is about its series too.
function subjects(op) {
  const path = decodePath(op.url);
  const ids = [op.target_id, /^\/agenda_items\/([^/?]+)/.exec(path)?.[1]].filter((id) => id != null).map(String);
  const about = new Set([op.client_mutation_id, ...ids]);
  ids.forEach((id) => {
    const series = /^p-(.+)-\d{4}-\d{2}-\d{2}$/.exec(id)?.[1] || window.AgendaStore?.getItem(id)?.agenda_schedule_id;
    if (series) about.add(`series:${series}`);
  });
  if (op.kind === "create-schedule") about.add(`series:${op.target_id}`);
  return about;
}

function decodePath(url) {
  try { return decodeURIComponent(url || ""); }
  catch (_) { return url || ""; }
}

// The first op that isn't about anything in `held`, or about something an op
// skipped here is.
function nextOp(queue, held) {
  const skipping = new Set(held);
  return queue.find((op) => {
    const about = subjects(op);
    if (!Array.from(about).some((subject) => skipping.has(subject))) return true;
    about.forEach((subject) => skipping.add(subject));
    return false;
  });
}

async function flush() {
  if (flushing) return;
  flushing = true;
  // What the ops passed over this time are about.
  const held = new Set();
  try {
    if (checkUser && loadQueue().length) {
      const who = await checkUser();
      if (who !== "ok") {
        setStalled(who);
        scheduleRetry();
        return;
      }
    }

    while (true) {
      const q = loadQueue();
      const op = nextOp(q, held);
      if (!op) {
        if (q.length) {
          setStalled("trouble");
          scheduleRetry();
        } else {
          stalled = null;
          backoffMs = 0;
        }
        return;
      }

      const orphan = tempIdOf(op);
      // Its event was never saved, so there's nothing for it to change.
      if (orphan && !q.some((p) => creates(p) && p.target_id === orphan)) {
        finish(op);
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
        sendingId = null;
        setStalled("offline");
        scheduleRetry();
        return;
      }

      // A page instead of an answer: where a request is sent on to when it's signed out, and
      // also when what it's about is gone. Still signed in, it's the second.
      const page = res.ok && isPage(res);
      if (res.status === 401 || (page && (!checkUser || (await checkUser({ again: true })) !== "ok"))) {
        sendingId = null;
        setStalled("signed_out");
        scheduleRetry();
        return;
      }

      if (res.status === 408 || res.status === 429) {
        sendingId = null;
        setStalled("trouble");
        scheduleRetry();
        return;
      }

      const gone = page || res.status === 404 || res.status === 410;
      if ((res.ok && !page) || (gone && op.kind === "destroy")) {
        // 200 / 201 / 204: server accepted. Deleting something already gone is
        // done too. The response (if JSON) feeds the store reconciliation hook.
        const payload = gone ? null : await readJson(res);
        stalled = null;
        accept(op, payload);
        backoffMs = 0;
        continue;
      }

      if (page || (res.status >= 400 && res.status < 500)) {
        // Permanent failure — keep it in the user-visible dismissable
        // bucket so they see what didn't apply and can send it again. The
        // reconcile hook is told, so a refused create can come off the screen
        // and the server's copy can take the place of a change made over it.
        const refusal = page ? null : await readJson(res);
        stalled = null;
        refuse(op, page ? 404 : res.status, refusal);
        continue;
      }

      const trouble = await readJson(res);
      // The service worker's stand-in for an answer when there's no network.
      if (trouble?.offline) {
        sendingId = null;
        setStalled("offline");
        scheduleRetry();
        return;
      }

      const attempts = noteTrouble(op, res.status, trouble);
      sendingId = null;
      if (attempts < STUCK_AFTER) {
        setStalled("trouble");
        scheduleRetry();
        return;
      }
      subjects(op).forEach((subject) => held.add(subject));
    }
  } finally {
    sendingId = null;
    flushing = false;
  }
}

function accept(op, payload) {
  // `updated_at` is in whole seconds, so the next one up covers all of it.
  if (payload?.id && payload.updated_at) savedAt.set(String(payload.id), (Number(payload.updated_at) + 1) * 1000);
  finish(op);
  // An answer about another id is the event under the one it has now: its first real id, or
  // the row a date of a repeating event just got.
  const targetId = op.target_id && String(op.target_id);
  const named = payload?.presentation_attrs || (op.kind === "create-schedule" && payload?.id);
  if (targetId && named && String(payload.id) !== targetId) {
    if (targetId.startsWith("temp:")) rememberRealId(targetId, payload.id);
    loadQueue().forEach((waiting) => {
      if (waiting.target_id !== targetId && tempIdOf(waiting) !== targetId) return;
      saveOp(swapId(waiting, targetId, String(payload.id)));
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
  if (payload) tellReconciler(op, payload, {});
  settleWaiters(op, payload || {});
}

function refuse(op, status, refusal) {
  const drawn = drawnFor(op);
  finish(op);
  const dependents = creates(op) && op.target_id ? dropDependents(op.target_id) : [];
  const conflict = status === 409;
  const said = [].concat(refusal?.errors || refusal?.error || [])[0] || null;
  const deleted = status === 404 && !creates(op);
  const reason = (conflict && "changed somewhere else") || said || (deleted && "deleted somewhere else") || null;
  saveDropped(loadDropped().concat([{
    client_mutation_id: op.client_mutation_id,
    url:                op.url,
    method:             op.method,
    status,
    name:               opName(op),
    error:              reason,
    dropped_at:         new Date().toISOString(),
    op,
    drawn,
    dependents,
  }]));
  clearPendingMarkersForOp(op, null);
  tellReconciler(op, null, { refused: true, conflict, current: conflict ? refusal?.current : null });
  settleWaiters(op, null);
}

// Counts a five-hundred against an op, with what the server said about it.
function noteTrouble(op, status, answer) {
  const attempts = (op.attempts || 0) + 1;
  const error = [].concat(answer?.errors || answer?.error || [])[0] || null;
  // Another page may have finished it by now, and writing it would bring it back.
  if (loadQueue().some((p) => p.client_mutation_id === op.client_mutation_id)) {
    saveOp(Object.assign({}, op, { attempts, trouble: { status, error } }));
  }
  return attempts;
}

function tellReconciler(op, payload, context) {
  if (typeof onMutationResolved !== "function") return;
  try { onMutationResolved(op, payload, context); }
  catch (err) { console.warn("[agenda queue] reconcile hook error", err); }
}

// What the event an op is about is called.
function opName(op) {
  const item = typeof window !== "undefined" && op.target_id && window.AgendaStore?.findItem?.(op.target_id);
  return op.name || op.body?.agenda_item?.name || op.body?.agenda_schedule?.name || (item && item.name) || null;
}

// Everything waiting on an event the server wouldn't save.
function dropDependents(tempId) {
  const gone = loadQueue().filter((op) => tempIdOf(op) === tempId);
  if (!gone.length) return gone;
  removeOps(gone);
  gone.forEach((op) => settleWaiters(op, null));
  return gone;
}

// Gives up on one that hasn't been sent, as if the server had turned it down,
// but with nothing to tell the person: they're the one who dropped it.
function drop(clientMutationId) {
  const op = loadQueue().find((p) => p.client_mutation_id === clientMutationId);
  if (!op) return;
  removeOps([op]);
  if (creates(op) && op.target_id) dropDependents(op.target_id);
  tellReconciler(op, null, { refused: true });
  settleWaiters(op, null);
}

function finish(op) {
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
  const ids = new Set();
  if (op && op.target_id) ids.add(String(op.target_id));
  if (payload && payload.id) ids.add(String(payload.id));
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

let retryTimer = null;
function scheduleRetry() {
  backoffMs = Math.min(backoffMs ? backoffMs * 2 : BACKOFF_BASE, BACKOFF_CAP);
  clearTimeout(retryTimer);
  retryTimer = setTimeout(() => { flush().catch(() => {}); }, backoffMs);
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
//   onMutationResolved(op, responsePayload, { refused, conflict, current })
// where `current` is the server's copy of an event changed somewhere else since.
let onMutationResolved = null;
function setReconcileHook(fn) { onMutationResolved = fn; }

// ----- dropped bucket -----

function dismissDropped() {
  saveDropped([]);
}

// Whether there's anything of a refused change left to send.
const retriable = (entry) => !!entry.op;

// Sends the refused changes again, drawn as they were, made now rather than when they first were.
function retryDropped() {
  const again = loadDropped().filter(retriable);
  saveDropped(loadDropped().filter((entry) => !retriable(entry)));
  again.forEach(({ op, drawn, dependents }) => {
    [op, ...(dependents || [])].forEach((change) => {
      const { place, queued_at, changed_at, attempts, trouble, ...kept } = change;
      enqueue(kept);
    });
    if (op.kind === "destroy") window.AgendaStore?.removeItem(op.target_id);
    else draw(op, drawn, { over: true });
  });
  return flush();
}

// ----- public surface -----

const AgendaMutationQueue = {
  enqueue,
  flush,
  drop,
  loadQueue,
  loadDropped,
  dismissDropped,
  retryDropped,
  retriable,
  waitingFor,
  inMemory,
  setUserCheck,
  setAside,
  redraw,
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

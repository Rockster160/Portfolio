// Sync layer for AgendaStore — handles the network side of bootstrap,
// delta, and lazy backfill (page). Subscribes to the Monitor agenda
// broadcast to drive incremental refresh; rolls over to a fresh
// bootstrap on logical-day change so the carry-over set and today
// markers stay correct.
//
// Shape:
//   AgendaSync.boot()                 — fire on every page load. Returns
//                                       Promise that resolves once first
//                                       authoritative payload lands.
//   AgendaSync.scheduleDelta()        — debounced poll for delta since
//                                       last server_ts. Called by the
//                                       Monitor handler on broadcast.
//   AgendaSync.ensureRangeLoaded(from, to)
//                                     — pulls a page if any portion of
//                                       the range is below the store's
//                                       known floor. Used by the cal
//                                       views when the user jumps to
//                                       historical dates.

const Store = require("./store");

const ENDPOINTS = {
  bootstrap: "/agenda/sync/bootstrap",
  delta:     "/agenda/sync/delta",
  page:      "/agenda/sync/page",
};

let bootPromise = null;
let lastSyncTs = readLastSyncTs();
let deltaTimer = null;
let pageInflight = new Map(); // key -> Promise (dedupe identical lazy pulls)

function readLastSyncTs() {
  if (typeof window === "undefined" || !window.localStorage) return 0;
  return Number(window.localStorage.getItem(Store.LS_LAST_SYNC_TS) || "0") || 0;
}

function writeLastSyncTs(ts) {
  lastSyncTs = ts;
  if (typeof window === "undefined" || !window.localStorage) return;
  try { window.localStorage.setItem(Store.LS_LAST_SYNC_TS, String(ts)); }
  catch (err) { /* ignore */ }
}

async function fetchJSON(url, opts) {
  const res = await fetch(url, Object.assign({
    credentials: "same-origin",
    headers: { Accept: "application/json" },
  }, opts || {}));
  if (!res.ok) throw new Error(`${url} → ${res.status}`);
  return await res.json();
}

// Cold-start. Hydrates from localStorage so the user sees the last-
// known calendar in the first paint, then fires the network bootstrap
// in the background to refresh. Subsequent calls return the same
// Promise to dedupe simultaneous boots from multiple subscribers.
function boot() {
  if (bootPromise) return bootPromise;

  const hadCache = Store.hydrateFromLocal();
  const rolledOver = hadCache && Store.isDayRolledOver();

  bootPromise = (async () => {
    try {
      const payload = await fetchJSON(ENDPOINTS.bootstrap);
      Store.applyBootstrap(payload);
      writeLastSyncTs(payload.server_ts);
      setTimeout(noticeLost, LOST_AFTER);
      loadHistory().catch((err) => console.warn("[AgendaSync] history failed", err));
    } catch (err) {
      console.warn("[AgendaSync] bootstrap failed", err);
      // We still have whatever was in localStorage; subscriber paints
      // from that. Caller can retry by re-invoking boot() after a wait.
    }
  })();

  return bootPromise.then(() => ({ hadCache, rolledOver }));
}

// Something made here moments ago may be saved and not back yet, so this waits, then asks for
// what's new before saying anything was lost.
const LOST_AFTER = 5000;

async function noticeLost() {
  try { await runDelta(); }
  catch (_) { return; }
  window.AgendaMutationQueue?.dropUnsendable();
}

function scheduleDelta() {
  if (deltaTimer) return;
  // Coalesce broadcast bursts (Google sync can fire many in a row when
  // catching up). 200ms is short enough to feel instantaneous, long
  // enough to batch a flurry.
  deltaTimer = setTimeout(() => {
    deltaTimer = null;
    runDelta().catch((err) => console.warn("[AgendaSync] delta failed", err));
  }, 200);
}

async function runDelta() {
  if (!lastSyncTs) {
    // Never bootstrapped — promote to full boot.
    return boot();
  }
  const sinceIso = new Date(lastSyncTs).toISOString();
  const payload = await fetchJSON(`${ENDPOINTS.delta}?since=${encodeURIComponent(sinceIso)}`);
  Store.applyDelta(payload);
  writeLastSyncTs(payload.server_ts);
}

// Lazy backfill. The store's `windowFrom` is the earliest date for
// which the bootstrap-or-page set is authoritative; if the caller
// wants a range earlier than that floor, fire a page request to cover
// it. Multiple concurrent calls collapse to one inflight request per
// (from, to) pair.
async function ensureRangeLoaded(fromISO, toISO) {
  const floor = Store.getWindowFrom();
  if (!floor || fromISO >= floor) return; // nothing to backfill
  // Nothing starts before the oldest item, so a range older than it has
  // nothing to fetch. Undefined means the server hasn't said.
  const history = Store.getHistoryFrom();
  if (history === null) return;
  if (history) {
    if (toISO < history) return;
    if (fromISO < history) fromISO = history;
  }
  const effectiveTo = toISO < floor ? toISO : addDays(floor, -1);
  // The oldest item can start after the range, and then nothing in it is missing.
  if (fromISO > effectiveTo) return;
  const key = `${fromISO}..${effectiveTo}`;
  if (pageInflight.has(key)) return pageInflight.get(key);
  const p = (async () => {
    let failed = false;
    try {
      const url = `${ENDPOINTS.page}?from=${encodeURIComponent(fromISO)}&to=${encodeURIComponent(effectiveTo)}`;
      const payload = await fetchJSON(url);
      Store.applyPage(payload);
    } catch (err) {
      failed = true;
      console.warn("[AgendaSync] page failed", err);
    } finally {
      pageInflight.delete(key);
      announceRangeLoading({ failed });
    }
  })();
  pageInflight.set(key, p);
  announceRangeLoading({ failed: false });
  return p;
}

// The page endpoint's cap on one range.
const HISTORY_PAGE_DAYS = 366;

// Pulls every item between the oldest one and the bootstrap window, newest
// year first, so scrolling back through the calendar draws from the store
// instead of asking for each month. Stops on a failed pull; the next launch
// carries on from wherever it reached.
async function loadHistory() {
  for (;;) {
    const history = Store.getHistoryFrom();
    const floor = Store.getWindowFrom();
    if (!history || !floor || history >= floor) return;
    const to = addDays(floor, -1);
    const yearBack = addDays(to, -(HISTORY_PAGE_DAYS - 1));
    await ensureRangeLoaded(yearBack < history ? history : yearBack, to);
    if (Store.getWindowFrom() === floor) return;
  }
}

function isLoadingRange() {
  return pageInflight.size > 0;
}

// The pages draw from whatever the store holds, so dates older than it
// render empty until their page lands. This tells them a page is on its
// way, so the empty days read as loading rather than as nothing on.
function announceRangeLoading({ failed }) {
  if (typeof window === "undefined" || typeof window.dispatchEvent !== "function") return;
  if (typeof CustomEvent === "undefined") return;
  window.dispatchEvent(new CustomEvent("agenda:range-loading", {
    detail: { loading: isLoadingRange(), failed },
  }));
}

function addDays(iso, n) {
  const [y, m, d] = String(iso).split("-").map(Number);
  const dt = new Date(Date.UTC(y, m - 1, d + n, 12, 0, 0));
  const yy = dt.getUTCFullYear();
  const mm = String(dt.getUTCMonth() + 1).padStart(2, "0");
  const dd = String(dt.getUTCDate()).padStart(2, "0");
  return `${yy}-${mm}-${dd}`;
}

// Monitor subscription. Hooks the shared agenda broadcast channel —
// any change to an item / schedule / preference / agenda triggers
// either a preference-only patch (no fetch) or a debounced delta
// (catches the change + any other concurrent changes). Falls back
// gracefully if the Monitor singleton isn't loaded yet (page-init
// order is preimports → src/**); the boot() handler will register
// once it's available.
function subscribeMonitor() {
  if (typeof window === "undefined" || !window.Monitor) return false;
  if (subscribeMonitor.subscribed) return true;
  subscribeMonitor.subscribed = true;

  window.Monitor.subscribe("agenda", {
    received(data) {
      if (!data || data.id !== "agenda") return;
      // Inline preference snapshot — applied locally without a fetch.
      if (data.data && data.data.preferences) {
        Store.setPreferences(data.data.preferences);
        return;
      }
      // Hard-destroyed items: the delta endpoint is upsert-only and can't
      // return rows that no longer exist, so the server piggybacks the
      // display_ids on the broadcast. Cancelled rows are NOT here — they
      // still come through delta with status:"cancelled" and the store's
      // upsertItem prunes them.
      if (data.data && Array.isArray(data.data.destroyed_item_ids)) {
        data.data.destroyed_item_ids.forEach((id) => Store.removeItem(id));
      }
      scheduleDelta();
    },
    connected() {
      // Reconnect after a drop: catch up anything we missed while the
      // socket was down.
      scheduleDelta();
    },
  });
  return true;
}

// Belt-and-suspenders: PWAs / mobile occasionally lose the websocket
// without firing disconnect; refresh on focus/online so we recover.
function installResumeTriggers() {
  if (typeof window === "undefined") return;
  if (installResumeTriggers.installed) return;
  installResumeTriggers.installed = true;
  window.addEventListener("focus", () => scheduleDelta());
  window.addEventListener("online", () => scheduleDelta());
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "visible") scheduleDelta();
  });
}

const AgendaSync = {
  boot,
  scheduleDelta,
  runDelta,
  ensureRangeLoaded,
  loadHistory,
  isLoadingRange,
  subscribeMonitor,
  installResumeTriggers,
  endpoints: ENDPOINTS,
};

if (typeof module !== "undefined" && module.exports) module.exports = AgendaSync;
if (typeof window !== "undefined") window.AgendaSync = AgendaSync;

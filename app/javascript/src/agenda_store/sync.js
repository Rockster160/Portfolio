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
const Account = require("./account");
const Tz = require("./timezone");

const ENDPOINTS = {
  bootstrap: "/agenda/sync/bootstrap",
  delta:     "/agenda/sync/delta",
  page:      "/agenda/sync/page",
};

let bootPromise = null;
let hydrated = null;
let bootstrapping = null;
let deltaRunning = null;
// When the server last answered or the socket last brought anything: up to then, nothing was
// missed. Past FRESH_FOR a delta isn't enough, since it can't name what was deleted.
let heardAt = 0;
let bootstrapDue = true;
const FRESH_FOR = 5 * 60 * 1000;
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
  // Kept pages look the same signed out, so the page has to be told (support/signed_out.js).
  if (res.ok || res.status === 401) window.SignedOut?.set(res.status === 401);
  if (!res.ok) throw Object.assign(new Error(`${url} → ${res.status}`), { status: res.status });
  return await res.json();
}

// Cold-start. Hydrates from localStorage so the user sees the last-
// known calendar in the first paint, then fires the network bootstrap
// in the background to refresh. Subsequent calls return the same
// Promise to dedupe simultaneous boots from multiple subscribers, until
// one that failed, which the next call tries again.
function boot() {
  if (bootPromise) return bootPromise;

  if (!hydrated) {
    const held = Account.unsure();
    const hadCache = Store.hydrateFromLocal();
    hydrated = { hadCache, held, rolledOver: hadCache && Store.isDayRolledOver() };
    window.AgendaMutationQueue?.redraw();
  }

  bootPromise = bootstrap().catch((err) => {
    console.warn("[AgendaSync] bootstrap failed", err);
    // We still have whatever was in localStorage; subscriber paints from that. Nothing says who
    // is signed in, so it's still whoever this device was holding.
    showHeld();
    bootPromise = null;
  });

  return bootPromise.then(() => hydrated);
}

// Draws the kept calendar once it's known to be this person's.
function showHeld() {
  if (!hydrated?.held) return;
  hydrated.held = false;
  hydrated.hadCache = Store.hydrateFromLocal({ sure: true });
  window.AgendaMutationQueue?.redraw();
}

// The whole calendar again, which is also how anything deleted elsewhere goes.
function bootstrap() {
  if (bootstrapping) return bootstrapping;
  bootstrapping = (async () => {
    bootstrapDue = true;
    const payload = await fetchJSON(ENDPOINTS.bootstrap);
    if (Account.become(payload.user_id)) {
      lastSyncTs = 0;
      Account.startOver();
      return;
    }
    showHeld();
    if (Store.applyBootstrap(payload) === false) return;
    writeLastSyncTs(payload.server_ts);
    bootstrapDue = false;
    heardAt = Date.now();
    setTimeout(noticeLost, LOST_AFTER);
    refreshNextDay(payload);
    loadHistory().catch((err) => console.warn("[AgendaSync] history failed", err));
  })().finally(() => { bootstrapping = null; });
  return bootstrapping;
}

// A calendar left open is asked for again as the day starts.
let dayTimer = null;
function refreshNextDay({ day_key }) {
  const starts = `${String(Store.getDayStartHour()).padStart(2, "0")}:01`;
  const at = Tz.localEpoch(addDays(day_key, 1), starts, Store.getTimezone()) * 1000;
  clearTimeout(dayTimer);
  dayTimer = setTimeout(() => {
    bootstrapDue = true;
    scheduleDelta();
  }, Math.max(at - Date.now(), 60_000));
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
  if (Date.now() - heardAt > FRESH_FOR) bootstrapDue = true;
  if (deltaTimer) return;
  // Coalesce broadcast bursts (Google sync can fire many in a row when
  // catching up). 200ms is short enough to feel instantaneous, long
  // enough to batch a flurry.
  deltaTimer = setTimeout(() => {
    deltaTimer = null;
    runDelta().catch((err) => console.warn("[AgendaSync] delta failed", err));
  }, 200);
}

function runDelta() {
  // Not on a page that draws the calendar yet: its kept copy comes first, or this would replace it.
  if (!hydrated) return boot();
  if (!lastSyncTs || bootstrapDue) return bootstrap();
  if (deltaRunning) return deltaRunning;
  deltaRunning = pullDelta().finally(() => { deltaRunning = null; });
  return deltaRunning;
}

async function pullDelta() {
  const sinceIso = new Date(lastSyncTs).toISOString();
  const payload = await fetchJSON(`${ENDPOINTS.delta}?since=${encodeURIComponent(sinceIso)}`);
  if (Account.become(payload.user_id)) {
    lastSyncTs = 0;
    Account.startOver();
    return;
  }
  // A new day has its own tasks carried over, and a calendar that came or went takes its whole
  // history with it, neither of which a delta holds.
  if (newDay(payload) || calendarsChanged(payload)) return bootstrap();
  if (Store.applyDelta(payload) === false) return;
  writeLastSyncTs(payload.server_ts);
  heardAt = Date.now();
}

function newDay(payload) {
  const day = Store.getDayKey();
  return !!day && !!payload.day_key && payload.day_key !== day;
}

function calendarsChanged(payload) {
  if (!Array.isArray(payload.agendas)) return false;
  const ids = (agendas) => agendas.map((agenda) => String(agenda.id)).sort().join();
  return ids(payload.agendas) !== ids(Store.getAgendas());
}

// Who is signed in, for the queue before it sends anything (mutation_queue.js). `again` when an
// answer has put that in doubt since.
async function checkUser({ again = false } = {}) {
  if (Account.isConfirmed() && !again) return "ok";
  const seen = Account.fromPage();
  if (seen !== undefined && !again) {
    if (!Account.current() || seen === Account.current()) return "ok";
    return "signed_out";
  }
  const holding = Account.current();
  try {
    if (hydrated && !again) await runDelta();
    else await askWho();
    return holding && holding !== Account.current() ? "signed_out" : "ok";
  } catch (err) {
    if (err.status === 401) return "signed_out";
    // The server answering badly to this says nothing about whether it takes changes.
    return err.status ? "ok" : "offline";
  }
}

// On a page that doesn't draw the calendar, only the answer's id matters.
async function askWho() {
  const now = encodeURIComponent(new Date().toISOString());
  const payload = await fetchJSON(`${ENDPOINTS.delta}?since=${now}`);
  if (Account.become(payload.user_id)) Account.startOver();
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
      heardAt = Date.now();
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
  refresh: () => bootstrap().catch((err) => console.warn("[AgendaSync] bootstrap failed", err)),
  checkUser,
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
if (typeof window !== "undefined") {
  window.AgendaSync = AgendaSync;
  window.AgendaMutationQueue?.setUserCheck(checkUser);
}

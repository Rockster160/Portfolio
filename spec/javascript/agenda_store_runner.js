// Drives the real AgendaStore (store.js) and prints what it did, as JSON for
// agenda_store_spec.rb: which server envelopes it accepted and whether a
// rejected one left the cached items alone, and what scheduleOccurrences hands
// the search modal for a recurring series with no materialized row.
const path = require("path");

// Stubbed BEFORE requiring the store, so its localStorage paths no-op.
global.window = { localStorage: undefined };

const SRC = path.resolve(__dirname, "..", "..", "app", "javascript", "src", "agenda_store");
const AgendaStore = require(path.join(SRC, "store.js"));
const Tz          = require(path.join(SRC, "timezone.js"));

// ---- envelopes ----------------------------------------------------------

const VALID_BOOTSTRAP = {
  server_ts:        1_700_000_000_000,
  day_key:          "2026-06-22",
  items:            [],
  agendas:          [],
  schedules:        [],
};
const VALID_DELTA = {
  server_ts: 1_700_000_001_000,
  day_key:   "2026-06-22",
  items:     [],
};
const VALID_PAGE = {
  server_ts: 1_700_000_002_000,
  day_key:   "2026-06-22",
  items:     [],
  window:    { from: "2026-06-22", to: "2026-06-29" },
};

const SEED_ITEM = {
  id:           "42",
  name:         "Existing item",
  start_at:     1_700_000_100,
  end_at:       1_700_000_700,
  updated_at:   1_700_000_000,
};

function captureItemSnapshot() {
  return JSON.parse(JSON.stringify(AgendaStore.getState().items));
}

function bootstrapWithSeed() {
  // Cold-bootstrap a known valid payload first so `state.items` carries
  // one row. Subsequent malformed payloads must leave this row intact.
  AgendaStore.reset();
  AgendaStore.applyBootstrap(Object.assign({}, VALID_BOOTSTRAP, {
    items: [SEED_ITEM],
  }));
}

function runCase(kind, payload) {
  bootstrapWithSeed();
  const before = captureItemSnapshot();
  let accepted = false;
  if (kind === "bootstrap") {
    accepted = AgendaStore.applyBootstrap(payload) !== false;
  } else if (kind === "delta") {
    accepted = AgendaStore.applyDelta(payload) !== false;
  } else if (kind === "page") {
    accepted = AgendaStore.applyPage(payload) !== false;
  }
  const after = captureItemSnapshot();
  return {
    accepted:                accepted,
    preserved_existing_item: JSON.stringify(before) === JSON.stringify(after) ||
                              !!after[SEED_ITEM.id],
  };
}

const cases = [
  // BOOTSTRAP: malformed payloads MUST be rejected and local state preserved.
  { name: "bootstrap_rejects_null",        run: () => runCase("bootstrap", null) },
  { name: "bootstrap_rejects_no_server_ts",
    run: () => runCase("bootstrap", Object.assign({}, VALID_BOOTSTRAP, { server_ts: undefined })) },
  { name: "bootstrap_rejects_zero_server_ts",
    run: () => runCase("bootstrap", Object.assign({}, VALID_BOOTSTRAP, { server_ts: 0 })) },
  { name: "bootstrap_rejects_no_day_key",
    run: () => runCase("bootstrap", Object.assign({}, VALID_BOOTSTRAP, { day_key: undefined })) },
  { name: "bootstrap_rejects_malformed_day_key",
    run: () => runCase("bootstrap", Object.assign({}, VALID_BOOTSTRAP, { day_key: "yesterday" })) },
  { name: "bootstrap_rejects_no_items",
    run: () => runCase("bootstrap", Object.assign({}, VALID_BOOTSTRAP, { items: undefined })) },
  { name: "bootstrap_rejects_items_not_array",
    run: () => runCase("bootstrap", Object.assign({}, VALID_BOOTSTRAP, { items: "nope" })) },
  { name: "bootstrap_accepts_valid",
    run: () => runCase("bootstrap", VALID_BOOTSTRAP) },

  // DELTA: equally strict envelope; missing/malformed keys must NOT
  // overwrite any local items.
  { name: "delta_rejects_null",   run: () => runCase("delta", null) },
  { name: "delta_rejects_no_server_ts",
    run: () => runCase("delta", Object.assign({}, VALID_DELTA, { server_ts: undefined })) },
  { name: "delta_rejects_malformed_day_key",
    run: () => runCase("delta", Object.assign({}, VALID_DELTA, { day_key: "2026/06/22" })) },
  { name: "delta_accepts_valid", run: () => runCase("delta", VALID_DELTA) },

  // PAGE: same envelope + items must be array.
  { name: "page_rejects_null",   run: () => runCase("page", null) },
  { name: "page_rejects_no_server_ts",
    run: () => runCase("page", Object.assign({}, VALID_PAGE, { server_ts: null })) },
  { name: "page_rejects_no_items",
    run: () => runCase("page", Object.assign({}, VALID_PAGE, { items: undefined })) },
  { name: "page_accepts_valid",  run: () => runCase("page", VALID_PAGE) },
];


const envelopes = Object.fromEntries(cases.map((c) => [c.name, c.run()]));

// ---- schedule occurrences ----------------------------------------------

const TZ    = "America/Denver";
const TODAY = "2026-06-22";

const BIRTHDAY = {
  id:               149,
  agenda_id:        32,
  name:             "Whisper's Birthday",
  kind:             "event",
  freq:             "yearly",
  interval:         1,
  starts_on:        "2000-10-14",
  until_on:         null,
  all_day:          true,
  start_time:       "00:00",
  excluded_dates:   [],
};

const STANDUP = {
  id:               7,
  agenda_id:        1,
  name:             "Tech Stand-Up",
  kind:             "event",
  freq:             "weekly",
  interval:         1,
  by_day:           ["mo"],
  starts_on:        "2026-01-05",
  until_on:         null,
  start_time:       "09:00",
  duration_minutes: 30,
  excluded_dates:   [],
};

// The one occurrence the server has actually written down — today's
// standup. A phantom beside it would be the same morning listed twice.
const STANDUP_ROW = {
  id:                 "5001",
  agenda_id:          1,
  agenda_schedule_id: 7,
  name:               "Tech Stand-Up",
  kind:               "event",
  start_at:           localEpoch(TODAY, "09:00"),
  end_at:             localEpoch(TODAY, "09:30"),
  status:             "confirmed",
  detached:           false,
};

// The store's own wall-clock→epoch conversion, so the seeded row lands
// on exactly the instant a phantom for the same date would.
function localEpoch(dateISO, hhmm) {
  return Tz.localEpoch(dateISO, hhmm, TZ);
}

function boot() {
  AgendaStore.reset();
  AgendaStore.applyBootstrap({
    server_ts: 1_700_000_000_000,
    day_key:   TODAY,
    timezone:  TZ,
    items:     [STANDUP_ROW],
    agendas:   [
      { id: 32, name: "Birthdays", color: "#e91e63", editable: false },
      { id: 1,  name: "Work",      color: "#2196f3", editable: true },
    ],
    schedules: [BIRTHDAY, STANDUP],
  });
}

function named(fragment) {
  return (sched) => (sched.name || "").toLowerCase().includes(fragment);
}

function addDays(dateISO, n) {
  const d = new Date(`${dateISO}T12:00:00Z`);
  d.setUTCDate(d.getUTCDate() + n);
  return d.toISOString().slice(0, 10);
}

function summarize(rows) {
  return rows.map((r) => ({
    id:                 r.id,
    name:               r.name,
    agenda_schedule_id: r.agenda_schedule_id,
    all_day:            r.all_day,
    editable:           r.editable,
    occurrence_date:    r.occurrence_date,
  }));
}

boot();

const occurrences = {
  // A yearly rule with no row anywhere is still found.
  birthday_forward: summarize(AgendaStore.scheduleOccurrences(
    named("whisper"), TODAY, addDays(TODAY, 730), { perSchedule: 12 },
  )),
  // Backwards windows want the most recent, not the oldest.
  birthday_back: summarize(AgendaStore.scheduleOccurrences(
    named("whisper"), addDays(TODAY, -365), TODAY, { perSchedule: 1, take: "last" },
  )),
  // A materialized row already stands for its date; no phantom beside it.
  standup_forward: summarize(AgendaStore.scheduleOccurrences(
    named("stand-up"), TODAY, addDays(TODAY, 21), { perSchedule: 12 },
  )),
  // A predicate that matches nothing walks no rules.
  no_match: summarize(AgendaStore.scheduleOccurrences(
    named("dentist"), TODAY, addDays(TODAY, 730), { perSchedule: 12 },
  )),
  // The calendar's own read, which shares the same suppression map.
  range_today: summarize(AgendaStore.itemsForRange(TODAY, TODAY)),
};

// ---- history -----------------------------------------------------------

// What AgendaSync asks the server for, against a stub that answers every page
// with an empty one for exactly the range asked.
const AgendaSync = require(path.join(SRC, "sync.js"));
const fetched = [];
global.fetch = async (url) => {
  fetched.push(url);
  const params = new URL(url, "https://example.test").searchParams;
  return {
    ok:   true,
    json: async () => ({
      server_ts: 1_700_000_003_000,
      day_key:   TODAY,
      items:     [],
      schedules: [],
      window:    { from: params.get("from"), to: params.get("to") },
    }),
  };
};

function bootstrapHistory(historyFrom, agendas) {
  AgendaStore.applyBootstrap(Object.assign({}, VALID_BOOTSTRAP, {
    window:       { from: "2026-11-21", to: null },
    history_from: historyFrom,
    agendas:      agendas || [{ id: 1, name: "Home" }],
  }));
}

function pages() {
  return fetched.splice(0).map((url) => url.replace("/agenda/sync/page?", ""));
}

async function historyCases() {
  const out = {};

  AgendaStore.reset();
  bootstrapHistory(null);
  await AgendaSync.loadHistory();
  await AgendaSync.ensureRangeLoaded("2008-09-01", "2008-09-28");
  out.no_history = pages();

  AgendaStore.reset();
  bootstrapHistory("2024-07-30");
  await AgendaSync.loadHistory();
  out.history_pull = pages();
  await AgendaSync.ensureRangeLoaded("2008-09-01", "2008-09-28");
  await AgendaSync.ensureRangeLoaded("2025-03-01", "2025-03-31");
  out.after_pull = pages();

  bootstrapHistory("2024-07-30");
  out.floor_next_launch = AgendaStore.getWindowFrom();
  bootstrapHistory("2024-07-30", [{ id: 1, name: "Home" }, { id: 2, name: "Shared" }]);
  out.floor_new_calendar = AgendaStore.getWindowFrom();

  return out;
}

// The zone a delta names replaces the bootstrap's, as an account's zone changes while it's open.
function timezoneCase() {
  AgendaStore.reset();
  AgendaStore.applyBootstrap(Object.assign({}, VALID_BOOTSTRAP, { timezone: "America/Denver" }));
  AgendaStore.applyDelta(Object.assign({}, VALID_DELTA, { timezone: "America/New_York" }));
  const changed = AgendaStore.getTimezone();
  AgendaStore.applyDelta(VALID_DELTA);
  return { changed, kept: AgendaStore.getTimezone() };
}
const timezone = timezoneCase();

historyCases().then((history) => {
  console.log(JSON.stringify({ envelopes, occurrences, history, timezone }));
});

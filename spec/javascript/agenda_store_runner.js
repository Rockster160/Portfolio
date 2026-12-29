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

// ---- dates and clocks --------------------------------------------------

function calendar(zone, schedules, items = []) {
  AgendaStore.reset();
  AgendaStore.applyBootstrap(Object.assign({}, VALID_BOOTSTRAP, { timezone: zone, schedules, items }));
}
const daily = (fields) => Object.assign({
  id: 1, agenda_id: 1, kind: "event", freq: "daily", starts_on: "2027-01-01", excluded_dates: [],
}, fields);
const ids = (from, to) => AgendaStore.itemsForRange(from, to).map((item) => item.id);

function dateCases() {
  const out = {
    epochs: Object.fromEntries([
      ["America/Denver", "2027-03-14", "07:00"],
      ["America/Denver", "2027-03-14", "02:30"],
      ["America/Denver", "2027-11-07", "06:00"],
      ["America/Denver", "2027-11-07", "01:30"],
      ["Europe/Berlin", "2027-03-28", "08:00"],
      ["Europe/Berlin", "2027-10-31", "02:30"],
    ].map(([zone, day, time]) => [`${zone} ${day} ${time}`, Tz.localEpoch(day, time, zone)])),
  };

  // Three days from Sunday, on a week that starts on Monday.
  calendar(TZ, [daily({ freq: "weekly", by_day: ["sun"], all_day: true, start_time: "00:00", duration_minutes: 4320 })]);
  out.into_week = ids("2027-01-04", "2027-01-09");
  out.day_after = ids("2027-01-06", "2027-01-06");
  // One that ends as the day begins isn't on it.
  calendar(TZ, [daily({ freq: "weekly", by_day: ["sun"], start_time: "22:00", duration_minutes: 120 })]);
  out.ends_at_midnight = ids("2027-01-04", "2027-01-04");

  // Two days over the clocks going forward.
  calendar(TZ, [daily({ freq: "weekly", by_day: ["sat"], all_day: true, start_time: "00:00", duration_minutes: 2880 })]);
  const trip = AgendaStore.findItem("p-1-2027-03-13");
  out.trip = { end_at: trip.end_at, last_day: trip.presentation_attrs["end-date"] };

  // The owner is in New York, and whoever is looking is in Denver.
  const late = daily({ timezone: "America/New_York", start_time: "01:00", duration_minutes: 60 });
  calendar(TZ, [late]);
  out.owner_zone = AgendaStore.itemsForRange("2027-01-10", "2027-01-10").map((item) => [item.id, item.start_at]);
  const row = { id: "9", agenda_id: 1, agenda_schedule_id: 1, start_at: out.owner_zone[0]?.[1], end_at: out.owner_zone[0]?.[1] + 3600 };
  calendar(TZ, [late], [row]);
  out.owner_zone_row = ids("2027-01-10", "2027-01-10");
  calendar(TZ, [daily({ timezone: "America/New_York", all_day: true, start_time: "00:00", duration_minutes: 1440 })]);
  out.all_day_zone = AgendaStore.itemsForRange("2027-01-10", "2027-01-10").map((item) => [item.id, item.start_at]);

  // Moved out of the week, it still answers for the day it was on.
  calendar(TZ, [daily({ freq: "weekly", by_day: ["sun"], start_time: "09:00", duration_minutes: 60 })], [{
    id: "9", agenda_id: 1, agenda_schedule_id: 1, detached: true,
    original_start_at: localEpoch("2027-01-10", "09:00"), start_at: localEpoch("2027-01-20", "09:00"), end_at: localEpoch("2027-01-20", "10:00"),
  }]);
  out.moved_away = ids("2027-01-10", "2027-01-16");
  return out;
}
const dates = dateCases();

function invitationCases() {
  const now = 1_800_000_000_000;
  const item = (id, days, extra) => ({
    id: String(id), start_at: now / 1000 + days * 86400, end_at: now / 1000 + days * 86400 + 60, ...extra,
  });
  AgendaStore.reset();
  AgendaStore.applyBootstrap({ ...VALID_BOOTSTRAP, items: [
    item(1, 2, { self_response: "needsAction" }),
    item(2, 1, { self_response: "accepted" }),
    item(3, 3, { self_response: "declined" }),
    item(4, -9, { self_response: "accepted" }),
    item(5, -2, { self_response: "needsAction" }),
    item(6, 1, { self_response: "accepted", organizer: { self: true } }),
    item(7, 1, {}),
  ] });
  const lists = AgendaStore.invitations(now);
  return Object.fromEntries(Object.entries(lists).map(([kind, items]) => [kind, items.map((it) => it.id)]));
}
const invitations = invitationCases();

historyCases().then((history) => {
  console.log(JSON.stringify({ envelopes, occurrences, history, timezone, dates, invitations }));
});

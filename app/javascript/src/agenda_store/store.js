// AgendaStore — single source of truth for the Agenda PWA's client
// state. Mirrors the ChoreStore pattern (hydrate-from-localStorage,
// subscribe(fn), bootstrap/applyDelta, optimistic mutations with
// server-side race guards).
//
// Why this exists:
//   * Every Agenda page (day/week/month/cal_week/cal_month/index)
//     boots an empty shell that hydrates from this store rather than
//     re-rendering ERB server-side on every navigation. Going from
//     "this week" to "three months from now" is a pure in-memory
//     computation: no fetch, no template render, instant paint.
//   * Recurring events are sent down as schedule rules (one per
//     series), not pre-expanded. The store calls Recurrence.expand to
//     materialise phantoms for any visible range — including dates
//     years out — without a server round-trip.
//   * Mutations stay optimistic-first: caller patches the store; the
//     server response reconciles via `server_ts` race guards so a
//     stale broadcast can't undo a fresh local edit.
//
// Persistence: in-memory map + a single localStorage entry under
// "agenda:store:v1". A separate "agenda:lastSyncTs:v1" key holds the
// timestamp delta calls hand to the server. Both keys are versioned so
// a schema change can be rolled out by bumping the suffix; the old key
// is then silently ignored on next hydrate.

const Recurrence = require("./recurrence");
const Tz         = require("./timezone");

const LS_STORE_KEY    = "agenda:store:v1";
const LS_LAST_SYNC_TS = "agenda:lastSyncTs:v1";
const LS_LAST_SYNC_DAY = "agenda:lastSyncDay:v1";

// Bootstrap shape sent by AgendaSyncController#bootstrap. The store
// makes a shallow defensive copy so subsequent mutations can't reach
// back through the caller's reference.
function emptyState() {
  return {
    agendas:               {},  // id -> { id, name, color, slug, source, sort_order, editable, managed_externally }
    schedules:             {},  // id -> serialize_for_client + { editable }
    items:                 {},  // id (string) -> AgendaItem#serialize
    preferences:           null,
    notificationSettings:  {},  // agenda_id -> setting hash
    serverTs:              0,   // ms epoch from the last authoritative payload
    dayKey:                null, // server's perceived-today on last sync
    timezone:              null,
    // Everyone an event can ask: { id, name, username }, by the name they go by here.
    people:                [],
    dayStartHour:          3,
    windowFrom:            null, // ISO date — earliest materialised-item floor known
    // ISO date the oldest item starts, null when there are none, undefined
    // until a bootstrap has said. Nothing older exists to fetch.
    historyFrom:           undefined,
    carryOverIds:          [],
  };
}

let state = emptyState();
let subscribers = new Set();
let persistTimer = null;
// Whether an item still has a change waiting to be sent (queue_reconciler.js).
let pendingFor = () => false;
function setPendingCheck(fn) { pendingFor = fn; }

// Persistence -----------------------------------------------------------

function persist() {
  if (typeof window === "undefined" || !window.localStorage) return;
  if (persistTimer) return;
  // Debounce writes a tick — bootstrap/delta apply lots of upserts in a
  // row and we don't need to thrash localStorage between each.
  persistTimer = requestAnimationFrame(() => {
    persistTimer = null;
    try {
      keep();
      if (state.serverTs)  window.localStorage.setItem(LS_LAST_SYNC_TS, String(state.serverTs));
      if (state.dayKey)    window.localStorage.setItem(LS_LAST_SYNC_DAY, state.dayKey);
    } catch (err) {
      console.warn("[AgendaStore] persist failed", err);
    }
  });
}

const DAYS_KEPT = 60;

// A phone gives a site only a few megabytes, which years of events can fill. When it's all too
// much, only the recent ones are kept, and the older are fetched again next time.
function keep() {
  try {
    window.localStorage.setItem(LS_STORE_KEY, JSON.stringify(state));
  } catch (_) {
    window.localStorage.removeItem(LS_STORE_KEY);
    window.localStorage.setItem(LS_STORE_KEY, JSON.stringify(recentOnly()));
  }
}

function recentOnly() {
  const floor = new Date(Date.now() - DAYS_KEPT * 86_400_000).toISOString().slice(0, 10);
  const cutoff = isoToEpochSecondsFloor(floor);
  const carried = new Set(state.carryOverIds.map(String));
  const items = Object.fromEntries(Object.entries(state.items).filter(([id, item]) => (
    (item.end_at || item.start_at || 0) >= cutoff || carried.has(id) || id.startsWith("temp:") || pendingFor(id)
  )));
  const windowFrom = state.windowFrom && state.windowFrom < floor ? floor : state.windowFrom;
  return Object.assign({}, state, { items, windowFrom });
}

function hydrateFromLocal() {
  if (typeof window === "undefined" || !window.localStorage) return false;
  try {
    const raw = window.localStorage.getItem(LS_STORE_KEY);
    if (!raw) return false;
    const parsed = JSON.parse(raw);
    if (!parsed || typeof parsed !== "object") return false;
    state = Object.assign(emptyState(), parsed);
    // Coerce sub-objects in case localStorage came back as null
    state.agendas              = state.agendas              || {};
    state.schedules            = state.schedules            || {};
    state.items                = state.items                || {};
    state.notificationSettings = state.notificationSettings || {};
    notify("hydrate");
    return true;
  } catch (err) {
    console.warn("[AgendaStore] hydrate failed; ignoring local cache", err);
    return false;
  }
}

// Subscribe pattern -----------------------------------------------------

function subscribe(fn) {
  subscribers.add(fn);
  return () => subscribers.delete(fn);
}

function notify(reason, payload) {
  subscribers.forEach((fn) => {
    try { fn(reason, payload); }
    catch (err) { console.warn("[AgendaStore] subscriber error", err); }
  });
}

// Bootstrap / Delta / Page -----------------------------------------------

// Validates an incoming bootstrap/page/delta payload BEFORE mutating any
// local state. Malformed responses (partial JSON, server error rendered
// as a blob, mid-flight network hang, auth interstitial decoded as JSON)
// get dropped here so the user's optimistic + cached state survives
// untouched. Mirrors the Chores `validateSyncPayload` contract — strict
// at the boundary, never half-apply.
//
// Every envelope MUST carry:
//   * `server_ts` — positive integer (ms epoch). The race-guard cutoff
//     for `upsertItem` and the proof the server actually produced this
//     payload (an HTML auth page decoded as `{}` won't have it).
//   * `day_key` — `YYYY-MM-DD`. Drives day-rollover detection; a missing
//     or malformed value would silently break the rollover bootstrap.
// Bootstrap additionally requires `items` to be an array (the canonical
// item set). Page payloads must carry `items` + a `window` range. Delta
// payloads have no required collection — the keys above are enough proof
// the response is real.
function validateEnvelope(payload) {
  if (!payload || typeof payload !== "object") return false;
  if (!Number.isFinite(payload.server_ts) || payload.server_ts <= 0) return false;
  if (typeof payload.day_key !== "string") return false;
  if (!/^\d{4}-\d{2}-\d{2}$/.test(payload.day_key)) return false;
  return true;
}

function validateBootstrapPayload(payload) {
  if (!validateEnvelope(payload)) return false;
  if (!Array.isArray(payload.items)) return false;
  if (payload.agendas && !Array.isArray(payload.agendas)) return false;
  if (payload.schedules && !Array.isArray(payload.schedules)) return false;
  return true;
}

function validateDeltaPayload(payload) {
  if (!validateEnvelope(payload)) return false;
  if (payload.items && !Array.isArray(payload.items)) return false;
  if (payload.schedules && !Array.isArray(payload.schedules)) return false;
  if (payload.agendas && !Array.isArray(payload.agendas)) return false;
  return true;
}

function validatePagePayload(payload) {
  if (!validateEnvelope(payload)) return false;
  if (!Array.isArray(payload.items)) return false;
  if (payload.schedules && !Array.isArray(payload.schedules)) return false;
  // `window` is optional on a page payload — when present it must carry
  // from/to so the range-pruning step has bounds. When absent, the
  // payload behaves as an additive upsert.
  if (payload.window) {
    if (typeof payload.window !== "object") return false;
    if (payload.window.from && typeof payload.window.from !== "string") return false;
    if (payload.window.to && typeof payload.window.to !== "string") return false;
  }
  return true;
}

function applyBootstrap(payload) {
  if (!validateBootstrapPayload(payload)) {
    console.warn("[AgendaStore] dropping malformed bootstrap payload — keeping local cache");
    return false;
  }
  // Stage the new state on top of the existing one — only swap when the
  // full payload has been parsed cleanly. A throw mid-build leaves the
  // current state intact. Mirrors Chores' "never dump until confirmed".
  const incoming = indexById(payload.items);
  const merged = Object.assign({}, state.items);

  // Authoritative range pruning happens against the merged copy first,
  // then we install the merged object as the new state.items in one
  // assignment.
  const nextWindowFrom = (payload.window && payload.window.from) || null;
  if (nextWindowFrom) {
    const cutoffEpoch = isoToEpochSecondsFloor(nextWindowFrom);
    Object.keys(merged).forEach((id) => {
      const it = merged[id];
      const tEnd = (it.end_at || it.start_at || 0);
      // Optimistic temp rows (id starts with "temp:") are NEVER pruned
      // by a bootstrap — they haven't been confirmed yet and dropping
      // them would lose the user's offline write.
      if (String(id).startsWith("temp:") || pendingFor(id)) return;
      if (tEnd >= cutoffEpoch && !incoming[id]) delete merged[id];
    });
  } else {
    // No window in payload = cold bootstrap. Preserve temp:* rows
    // regardless so an offline-created item survives the first sync.
    Object.keys(merged).forEach((id) => {
      if (!String(id).startsWith("temp:") && !pendingFor(id)) delete merged[id];
    });
  }
  mergeIncoming(merged, incoming);

  // Atomic install — all-or-nothing.
  state.serverTs     = payload.server_ts     || Date.now();
  state.dayKey       = payload.day_key       || null;
  state.timezone     = payload.timezone      || state.timezone;
  state.dayStartHour = (payload.day_start_hour ?? state.dayStartHour) | 0;
  // History pulled on an earlier launch stays loaded (the prune above only
  // touches the bootstrap's own window, and deltas keep it current), so the
  // floor stays where that history reached. A calendar shared since then
  // brings old items no delta carries, so a changed set of calendars pulls
  // the history again.
  const incomingAgendas = indexById(payload.agendas || []);
  const sameAgendas = sameKeys(state.agendas, incomingAgendas);
  const keptFloor = sameAgendas && state.windowFrom && nextWindowFrom && state.windowFrom < nextWindowFrom;
  state.windowFrom   = keptFloor ? state.windowFrom : nextWindowFrom;
  if ("history_from" in payload) state.historyFrom = payload.history_from || null;
  state.carryOverIds = payload.carry_over_ids || [];
  state.agendas      = incomingAgendas;
  const waitingSeries = Object.values(state.schedules).filter((sched) => pendingFor(sched.id));
  state.schedules    = indexById(payload.schedules  || []);
  waitingSeries.forEach((sched) => {
    if (!seriesSaved(sched)) state.schedules[sched.id] = state.schedules[sched.id] || sched;
  });
  state.preferences  = payload.preferences || state.preferences;
  if (Array.isArray(payload.people)) state.people = payload.people;
  state.notificationSettings = indexBy(payload.notification_settings || [], "agenda_id");
  state.items        = merged;

  persist();
  notify("bootstrap");
  return true;
}

// Puts what the server sent over what's here, leaving alone anything changed
// here and not sent yet.
function mergeIncoming(items, incoming) {
  Object.keys(incoming).forEach((id) => {
    if (items[id] && pendingFor(id)) return;
    items[id] = incoming[id];
  });
}

function sameKeys(a, b) {
  const ak = Object.keys(a || {});
  const bk = Object.keys(b || {});
  return ak.length === bk.length && ak.every((k) => k in b);
}

function applyDelta(payload) {
  if (!validateDeltaPayload(payload)) {
    console.warn("[AgendaStore] dropping malformed delta payload — keeping local cache");
    return false;
  }
  if (payload.server_ts >= state.serverTs) state.serverTs = payload.server_ts;
  state.dayKey = payload.day_key;
  // The account's zone changes from its Account page, and every view reads it from here.
  if (payload.timezone)  state.timezone  = payload.timezone;
  if (payload.agendas)   state.agendas   = indexById(payload.agendas);
  if (Array.isArray(payload.people)) state.people = payload.people;
  (payload.schedules || []).forEach((s) => upsertSchedule(s));
  (payload.items     || []).forEach((i) => upsertItem(i));
  persist();
  notify("delta");
  return true;
}

function applyPage(payload) {
  if (!validatePagePayload(payload)) {
    console.warn("[AgendaStore] dropping malformed page payload — keeping local cache");
    return false;
  }
  if (payload.server_ts >= state.serverTs) state.serverTs = payload.server_ts;
  state.dayKey = payload.day_key;
  const { from, to } = payload.window || {};
  const incoming = indexById(payload.items);
  if (from && to) {
    const lo = isoToEpochSecondsFloor(from);
    const hi = isoToEpochSecondsCeil(to);
    Object.keys(state.items).forEach((id) => {
      const it = state.items[id];
      const start = it.start_at || 0;
      const end   = it.end_at   || start;
      const inWindow = (start <= hi) && (end >= lo);
      if (String(id).startsWith("temp:") || pendingFor(id)) return;
      if (inWindow && !incoming[id]) delete state.items[id];
    });
  }
  mergeIncoming(state.items, incoming);
  (payload.schedules || []).forEach((s) => upsertSchedule(s));
  // Track the earliest known materialized floor for lazy-backfill logic.
  if (from && (!state.windowFrom || from < state.windowFrom)) state.windowFrom = from;
  persist();
  notify("page");
  return true;
}

// Mutations -------------------------------------------------------------

// `answer: true` is the server's answer to a change made here, which always
// stands. Anything else gives way to a change still waiting to be sent.
function upsertItem(item, opts) {
  if (!item || !item.id) return;
  const id = String(item.id);
  const answer = !!(opts && opts.answer);
  if (!answer && !id.startsWith("temp:") && pendingFor(id)) return;
  if (item.status === "cancelled") {
    if (state.items[id]) delete state.items[id];
    if (!opts || opts.persist !== false) persist();
    notify("itemRemove", { id: id });
    return;
  }

  // Reconciliation: if the server response carries a `client_mutation_id`
  // and we have an optimistic temp:* row with that mutation id, swap the
  // temp row's id to the server's canonical id so the DOM diff matches
  // by id (no flash, no duplicate render). Mirrors how Chores merges
  // pending → confirmed in-place.
  if (item.client_mutation_id) {
    const mid = item.client_mutation_id;
    const waiting = !answer && Object.keys(state.items).some((existingId) => (
      existingId !== id && existingId.startsWith("temp:") &&
        state.items[existingId]?.client_mutation_id === mid && pendingFor(existingId)
    ));
    if (waiting) return;
    Object.keys(state.items).forEach((existingId) => {
      if (existingId === id) return;
      if (!existingId.startsWith("temp:")) return;
      const ex = state.items[existingId];
      if (ex && ex.client_mutation_id === mid) {
        delete state.items[existingId];
        notify("itemRemove", { id: existingId });
      }
    });
  }

  // A date of a repeating event drawn here ahead of its own row gives way to that row.
  if (item.agenda_schedule_id) {
    const day = epochToDateISO(item.original_start_at || item.start_at, state.timezone || guessLocalTimezone());
    const ahead = `p-${item.agenda_schedule_id}-${day}`;
    if (ahead !== id && state.items[ahead] && (answer || !pendingFor(ahead))) delete state.items[ahead];
  }

  // Stale-time guard — never let an older `updated_at` from a Monitor
  // broadcast overwrite a fresher local copy (e.g. another tab just
  // edited and we received the broadcast before our own response).
  const existing = state.items[id];
  if (!answer && existing && existing.updated_at && item.updated_at &&
      Number(item.updated_at) < Number(existing.updated_at)) {
    // Drop the stale upsert silently. The next delta will deliver the
    // newer version once the server catches up.
    return;
  }

  state.items[id] = item;
  if (!opts || opts.persist !== false) persist();
  notify("itemUpsert", item);
}

// Optimistic write-first surface. The mutation queue calls this BEFORE
// the network drain so the user sees their change immediately and can
// dismiss the app safely — both the store mutation and the queued op
// are persisted before this returns.
//
// `temp:` prefix on the id marks a row that hasn't been confirmed by
// the server yet; bootstrap will preserve it across a wipe, and the
// reconciliation in upsertItem swaps the temp id for the real one once
// the server responds.
function patchItem(item, opts) {
  if (!item || !item.id) return;
  const id = String(item.id);
  const existing = state.items[id] || {};
  state.items[id] = Object.assign({}, existing, item);
  if (!opts || opts.persist !== false) persist();
  notify("itemUpsert", state.items[id]);
}

function removeItem(id) {
  const key = String(id);
  if (!state.items[key]) return;
  delete state.items[key];
  persist();
  notify("itemRemove", { id: key });
}

// Whether the server's copy of a repeating event made here is already in, ahead
// of the answer to the save that made it.
function seriesSaved(sched) {
  const mid = sched.metadata?.client_mutation_id;
  return !!mid && Object.values(state.schedules).some((other) => (
    other !== sched && !String(other.id).startsWith("temp:") && other.metadata?.client_mutation_id === mid
  ));
}

function upsertSchedule(sched, opts) {
  if (!sched || !sched.id) return;
  const mid = !String(sched.id).startsWith("temp:") && sched.metadata?.client_mutation_id;
  if (mid) {
    Object.values(state.schedules).forEach((other) => {
      if (String(other.id).startsWith("temp:") && other.metadata?.client_mutation_id === mid) delete state.schedules[other.id];
    });
  }
  state.schedules[sched.id] = sched;
  if (!opts || opts.persist !== false) persist();
  notify("scheduleUpsert", sched);
}

// A saved repeating event takes its real id, and so does any date of it
// changed while it was being saved.
function adoptSchedule(tempId, realId) {
  const drawn = state.schedules[tempId];
  delete state.schedules[tempId];
  if (drawn && !state.schedules[realId]) state.schedules[realId] = Object.assign({}, drawn, { id: realId });
  Object.keys(state.items).filter((id) => id.startsWith(`p-${tempId}-`)).forEach((id) => {
    const moved = id.replace(tempId, realId);
    const item = state.items[id];
    delete state.items[id];
    state.items[moved] = Object.assign({}, item, {
      id:                 moved,
      agenda_schedule_id: realId,
      presentation_attrs: Object.assign({}, item.presentation_attrs, {
        "item-id":            moved,
        "item-url":           `/agenda_items/${moved}`,
        "agenda-schedule-id": realId,
      }),
    });
  });
  persist();
  notify("scheduleUpsert", state.schedules[realId]);
}

function removeSchedule(id) {
  if (!state.schedules[id]) return;
  delete state.schedules[id];
  Object.keys(state.items).filter((key) => key.startsWith(`p-${id}-`)).forEach((key) => delete state.items[key]);
  persist();
  notify("scheduleRemove", { id });
}

function setPreferences(prefs) {
  state.preferences = prefs;
  persist();
  notify("preferences");
}

// Reads -----------------------------------------------------------------

// Returns AgendaItem-shaped objects (real + phantom) visible in
// [fromISO..toISO]. Phantoms come from expanding every active schedule
// against the range; phantoms shadowed by a materialized override (the
// item carries `original_start_at` matching the phantom date OR a
// matching schedule_id+occurrence date) are suppressed.
// All-day items store `end_at` as Google's EXCLUSIVE next-day midnight.
// For range-overlap checks we need the INCLUSIVE last moment so a
// Sunday-only all-day event doesn't get pulled into the Monday-start
// week (which is what made Tela's Birthday on Sun Jun 21 render in the
// Mon Jun 22 - Sun Jun 28 week, falling back to the first cell when
// layoutAllDayChips couldn't find a cell for Sun Jun 21).
function inclusiveEnd(item) {
  const raw = item.end_at || item.start_at || 0;
  return item.all_day ? raw - 1 : raw;
}

// Set of `<schedule_id>:<dateISO>` already answered by a materialized
// row — a phantom on one of those dates would be the same occurrence
// listed twice. Detached overrides claim their ORIGINAL date so the
// source occurrence doesn't ghost alongside the relocated edit;
// non-detached rows of a series claim the date they sit on.
function suppressedOccurrences(items, tz) {
  const suppressed = new Set();
  items.forEach((it) => {
    if (!it || !it.agenda_schedule_id) return;
    if (it.detached) {
      if (it.original_start_at) {
        suppressed.add(`${it.agenda_schedule_id}:${epochToDateISO(it.original_start_at, tz)}`);
      }
      return;
    }
    suppressed.add(`${it.agenda_schedule_id}:${epochToDateISO(it.start_at, tz)}`);
  });
  return suppressed;
}

// Phantom occurrences of every schedule `predicate` accepts, expanded
// across [fromISO..toISO] and capped at `perSchedule` per rule.
//
// `itemsForRange` answers "what is on this week" — a range the caller
// is already looking at. Search asks the opposite question, "where in
// time is this thing", with no range in hand, and a series lives here
// as a RULE rather than rows: only the occurrences inside the server's
// 30-hour materialize window have an AgendaItem. A yearly birthday
// therefore has no row for 364 days of the year, so filtering
// `state.items` — which is all the search modal used to do — could
// never find one, while the day view sitting right beside it drew the
// phantom perfectly.
//
// `take: "last"` keeps the tail instead of the head, which is what a
// backwards window wants: the most recent occurrence, not the oldest.
function scheduleOccurrences(predicate, fromISO, toISO, opts) {
  const options     = opts || {};
  const perSchedule = options.perSchedule || 12;
  const fromEnd     = options.take === "last";
  const tz          = state.timezone || guessLocalTimezone();
  const localEpoch  = Tz.localEpochFn(tz);
  const suppressed  = suppressedOccurrences(
    Object.values(state.items).filter((it) => it && it.status !== "cancelled"), tz,
  );

  const out = [];
  Object.values(state.schedules).forEach((sched) => {
    if (!predicate(sched)) return;
    const agenda = state.agendas[sched.agenda_id] || null;
    let dates = Recurrence.expand(sched, fromISO, toISO);
    dates = dates.filter((dateISO) => !suppressed.has(`${sched.id}:${dateISO}`));
    dates = fromEnd ? dates.slice(-perSchedule) : dates.slice(0, perSchedule);
    dates.forEach((dateISO) => {
      out.push(Recurrence.buildPhantom(sched, dateISO, { localEpoch, agenda }));
    });
  });
  return out.sort((a, b) => (a.start_at || 0) - (b.start_at || 0));
}

// Events they've said no to are left out: those are in Invitations (`invitations`).
function itemsForRange(fromISO, toISO) {
  const tz = state.timezone || guessLocalTimezone();
  const epochAt = (iso) => isoToEpochSecondsFloor(iso);
  const epochEnd = (iso) => isoToEpochSecondsCeil(iso);
  const lo = epochAt(fromISO);
  const hi = epochEnd(toISO);

  const materialized = Object.values(state.items).filter((it) => {
    if (!it || it.status === "cancelled") return false;
    const start = it.start_at || 0;
    const end = inclusiveEnd(it);
    return (start <= hi) && (end >= lo);
  });

  const suppressed = suppressedOccurrences(materialized, tz);

  const localEpoch = Tz.localEpochFn(tz);
  const phantoms = [];
  Object.values(state.schedules).forEach((sched) => {
    // Pass the schedule's agenda through so buildPhantom can populate
    // agenda-name / agenda-color / agenda-source in presentation_attrs.
    // Without this the row renders blank (no name, no time, no agenda
    // chrome) because the renderer reads everything via
    // `item.presentation_attrs`.
    const agenda = state.agendas[sched.agenda_id] || null;
    Recurrence.expand(sched, fromISO, toISO).forEach((dateISO) => {
      if (suppressed.has(`${sched.id}:${dateISO}`)) return;
      const ph = Recurrence.buildPhantom(sched, dateISO, { localEpoch, agenda });
      // Re-check the produced phantom actually overlaps the window —
      // an event scheduled for 11pm with a duration_minutes that crosses
      // midnight might extend past `to`, which is fine; one anchored at
      // 4am for a 3am-start logical-day might not match.
      const start = ph.start_at || 0;
      const end = inclusiveEnd(ph);
      if ((start <= hi) && (end >= lo)) phantoms.push(ph);
    });
  });

  const showing = materialized.filter((it) => !isDeclined(it));
  return showing.concat(phantoms).sort((a, b) => (a.start_at || 0) - (b.start_at || 0));
}

function isDeclined(item) { return item?.self_response === "declined"; }

// Events they've been asked to that aren't over: the ones waiting on their
// answer, and the ones they said no to. Soonest first.
function invitations(now) {
  const from = (now || Date.now()) / 1000;
  const coming = Object.values(state.items).filter((it) => (
    it && it.status !== "cancelled" && it.self_response && (it.end_at || it.start_at || 0) >= from
  )).sort((a, b) => (a.start_at || 0) - (b.start_at || 0));
  return {
    waiting:  coming.filter((it) => it.self_response === "needsAction"),
    declined: coming.filter(isDeclined),
  };
}

// An item by id, an occurrence of a repeating event that has no row yet included.
function findItem(id) {
  const key = String(id);
  if (state.items[key]?.presentation_attrs) return state.items[key];
  const phantom = /^p-(\d+|temp:[\w-]+)-(\d{4}-\d{2}-\d{2})$/.exec(key);
  if (!phantom) return state.items[key] || null;
  const sched = state.schedules[phantom[1]];
  if (!sched) return null;
  const tz = state.timezone || guessLocalTimezone();
  // That date may have its own row by now.
  const row = Object.values(state.items).find((it) => (
    it.presentation_attrs && String(it.agenda_schedule_id) === phantom[1] &&
      epochToDateISO(it.original_start_at || it.start_at, tz) === phantom[2]
  ));
  if (row) return row;
  return Recurrence.buildPhantom(sched, phantom[2], {
    localEpoch: Tz.localEpochFn(tz),
    agenda:     state.agendas[sched.agenda_id] || null,
  });
}

function getAgendas()              { return Object.values(state.agendas).sort((a, b) => (a.sort_order || 0) - (b.sort_order || 0)); }
function getAgenda(id)             { return state.agendas[id] || null; }
function getItem(id)               { return state.items[String(id)] || null; }
function getSchedule(id)           { return state.schedules[id] || null; }
function getPreferences()          { return state.preferences; }
function getPeople()               { return state.people || []; }
function getNotificationSetting(agendaId) { return state.notificationSettings[agendaId] || null; }
function getTimezone()             { return state.timezone || guessLocalTimezone(); }
function getDayStartHour()         { return state.dayStartHour || 3; }
function getServerTs()             { return state.serverTs; }
function getWindowFrom()           { return state.windowFrom; }
function getHistoryFrom()          { return state.historyFrom; }
function getCarryOverIds()         { return state.carryOverIds || []; }
function getDayKey()               { return state.dayKey; }
// Returns the live state object. DO NOT mutate the return — the store
// owns it. Use the dedicated `patchItem` / `upsertItem` / `removeItem`
// setters to change state and notify subscribers.
function getState()                { return state; }

function reset() {
  state = emptyState();
  if (typeof window !== "undefined" && window.localStorage) {
    try {
      window.localStorage.removeItem(LS_STORE_KEY);
      window.localStorage.removeItem(LS_LAST_SYNC_TS);
      window.localStorage.removeItem(LS_LAST_SYNC_DAY);
    } catch (err) { /* ignore */ }
  }
  notify("reset");
}

// Day-rollover detection: caller compares stored vs current logical day
// and forces a bootstrap if they differ.
function localDayKey() {
  const tz = getTimezone();
  const now = new Date();
  const parts = new Intl.DateTimeFormat("en-CA", {
    timeZone: tz, year: "numeric", month: "2-digit", day: "2-digit",
  }).formatToParts(now);
  const map = {};
  parts.forEach((p) => { map[p.type] = p.value; });
  return `${map.year}-${map.month}-${map.day}`;
}

function isDayRolledOver() {
  if (!state.dayKey) return false;
  return localDayKey() !== state.dayKey;
}

// Helpers ---------------------------------------------------------------

function indexById(arr) {
  const out = {};
  arr.forEach((r) => { if (r && r.id != null) out[String(r.id)] = r; });
  return out;
}

function indexBy(arr, key) {
  const out = {};
  arr.forEach((r) => { if (r && r[key] != null) out[r[key]] = r; });
  return out;
}

function guessLocalTimezone() {
  try { return Intl.DateTimeFormat().resolvedOptions().timeZone; }
  catch (err) { return "UTC"; }
}

// Wall date 'YYYY-MM-DD' → first second of that day in the store's
// timezone, as epoch seconds. Floor used for range-low side.
function isoToEpochSecondsFloor(iso) {
  return Tz.localEpoch(iso, "00:00", getTimezone());
}

function isoToEpochSecondsCeil(iso) {
  // 23:59:59 of the day in the store's timezone. Used as the upper
  // boundary so an item starting at 11pm of the last day still counts.
  return Tz.localEpoch(iso, "23:59", getTimezone()) + 59;
}

function epochToDateISO(epochSeconds, tz) {
  const dt = new Date(epochSeconds * 1000);
  const parts = new Intl.DateTimeFormat("en-CA", {
    timeZone: tz, year: "numeric", month: "2-digit", day: "2-digit",
  }).formatToParts(dt);
  const map = {};
  parts.forEach((p) => { map[p.type] = p.value; });
  return `${map.year}-${map.month}-${map.day}`;
}

const AgendaStore = {
  // bootstrap/lifecycle
  hydrateFromLocal,
  applyBootstrap,
  applyDelta,
  applyPage,
  reset,
  isDayRolledOver,
  localDayKey,
  // mutations
  upsertItem,
  patchItem,
  removeItem,
  upsertSchedule,
  removeSchedule,
  adoptSchedule,
  setPreferences,
  setPendingCheck,
  // reads
  itemsForRange,
  invitations,
  isDeclined,
  findItem,
  getPeople,
  scheduleOccurrences,
  getAgendas,
  getAgenda,
  getItem,
  getSchedule,
  getPreferences,
  getNotificationSetting,
  getTimezone,
  getDayStartHour,
  getServerTs,
  getWindowFrom,
  getHistoryFrom,
  getCarryOverIds,
  getDayKey,
  getState,
  // subscriptions
  subscribe,
  notify,
  // constants
  LS_STORE_KEY,
  LS_LAST_SYNC_TS,
  LS_LAST_SYNC_DAY,
};

if (typeof module !== "undefined" && module.exports) module.exports = AgendaStore;
if (typeof window !== "undefined") window.AgendaStore = AgendaStore;

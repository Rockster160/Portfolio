// Agenda Search modal controller. Three-phase search:
//   1. Future / near-past — filtered live from AgendaStore's rows.
//   2. Recurring occurrences — expanded from AgendaStore's schedule
//      RULES, which is where a series that hasn't been materialised
//      yet lives (see `recurringHits`).
//   3. Older past — fetched from /agenda_items/search (only items older
//      than the store's materialised window are pulled — everything after
//      is already in memory).
// Rows are built via AgendaItemRenderer so a search hit looks and behaves
// like the same row in the day/week/month views; clicking one hands off
// to __openAgendaDetails which populates the shared details modal.

const { seriesWords, whenWords } = require("./event_words");

(function () {
  if (typeof window === "undefined") return;

  const DEBOUNCE_MS = 180;
  // How far either side of today a recurrence rule is walked for hits,
  // and how many occurrences of one rule are worth carrying: the row
  // collapses to a single representative anyway.
  const FUTURE_DAYS    = 730;
  const PAST_DAYS      = 365;
  const OCCURRENCE_CAP = 12;

  function init() {
    const modal = document.getElementById("agenda-search");
    if (!modal) return;
    // Idempotent — if init runs twice (DOMContentLoaded already fired
    // AND a later ready hook re-invokes us), don't double-bind.
    if (modal.dataset.searchInited === "1") return;
    modal.dataset.searchInited = "1";

    // Scope everything to the modal itself — the inner `.agenda-search`
    // form isn't required as an intermediary anymore. Missing anchors
    // are logged so a silent selector drift is easier to spot in devtools.
    const input      = modal.querySelector("[data-search-input]");
    const statusEl   = modal.querySelector("[data-search-status]");
    const futureSec  = modal.querySelector('[data-search-section="future"]');
    const pastSec    = modal.querySelector('[data-search-section="past"]');
    const futureList = modal.querySelector('[data-search-items="future"]');
    const pastList   = modal.querySelector('[data-search-items="past"]');
    const root       = modal.querySelector(".agenda-search") || modal;
    const searchUrl  = root.getAttribute("data-search-url") || "/agenda_items/search";
    if (!input) {
      console.warn("[agenda-search] input not found — search will not work.");
      return;
    }

    let debounceTimer = null;
    let currentQuery  = "";
    let pastFetchId   = 0;
    let pastState     = "done"; // "loading" and "failed" while older ones are being looked for

    function reset() {
      currentQuery = "";
      pastFetchId += 1; // an answer still on its way is for what was typed before
      pastState = "done";
      groups = new Map();
      renderGroups();
    }

    // One line under the results: nothing found, or how the look for older ones is going.
    function showStatus() {
      const found = groups.size > 0;
      const words = {
        loading: found ? "Looking for older ones…" : "Searching…",
        failed:  found ? "Couldn't look for older ones" : "Nothing found here, and older ones couldn't be looked for",
        done:    found ? "" : "No matches",
      };
      statusEl.textContent = currentQuery ? words[pastState] : "";
      statusEl.classList.toggle("hidden", !statusEl.textContent);
    }

    function onInput() {
      clearTimeout(debounceTimer);
      const q = input.value.trim();
      if (!q) {
        reset();
        return;
      }
      debounceTimer = setTimeout(() => runSearch(q), DEBOUNCE_MS);
    }

    // Compile a user-typed query into a plain-text matcher for the
    // in-memory pass. `is:` and `kind:` tokens narrow by state/type; the
    // remaining words are ANDed as case-insensitive substring matches
    // across name/notes/location. Mirrors the server dispatch so a query
    // that works on the endpoint also works locally.
    //
    // Returns `{ test, words }` rather than a bare function: the words
    // are needed on their own to pre-filter SCHEDULES before expanding
    // them, so a query never walks the recurrence rules it can't match.
    function compileMatcher(q) {
      const tokens = q.split(/\s+/);
      const isFlags = [];
      const kindFlags = [];
      const words = [];
      tokens.forEach((tok) => {
        const m = tok.match(/^(is|kind):(.+)$/i);
        if (!m) { words.push(tok.toLowerCase()); return; }
        const key = m[1].toLowerCase();
        const val = m[2].toLowerCase();
        if (key === "is") isFlags.push(val);
        else kindFlags.push(val.replace(/s$/, ""));
      });

      const test = (item) => {
        if (!item) return false;
        if (item.status === "cancelled") return false;
        for (const kind of kindFlags) {
          if ((item.kind || "").toLowerCase() !== kind) return false;
        }
        for (const flag of isFlags) {
          if (!matchesIsFlag(item, flag)) return false;
        }
        return matchesWords(item, words);
      };
      return { test, words };
    }

    function matchesWords(record, words) {
      if (!words.length) return true;
      const hay = [record.name, record.notes, record.location].filter(Boolean).join(" ").toLowerCase();
      return words.every((w) => hay.includes(w));
    }

    function matchesIsFlag(item, flag) {
      const now = Math.floor(Date.now() / 1000);
      const start = item.start_at || 0;
      const end = item.end_at || start;
      switch (flag) {
        case "upcoming": return item.kind === "event" ? end >= now : start >= now;
        case "past":     return item.kind === "event" ? end <  now : start <  now;
        case "today": {
          const d = new Date(start * 1000);
          const today = new Date();
          return d.getFullYear() === today.getFullYear()
              && d.getMonth() === today.getMonth()
              && d.getDate() === today.getDate();
        }
        case "recurring":  return !!item.agenda_schedule_id;
        case "completed":
        case "complete":   return !!item.completed_at;
        case "incomplete":
        case "pending":    return !item.completed_at;
        case "overdue":    return item.kind !== "event" && !item.completed_at && start < now;
        case "detached":   return !!item.detached;
        case "task":
        case "event":
        case "invocation": return item.kind === flag;
        default:           return true;
      }
    }

    // groups keyed by agenda_schedule_id (recurring) or `item-<id>`
    // (one-off). Recurring series collapse to a single row per event —
    // no more "9 copies of Tech Stand-Up" in the results. Repopulated
    // on every keystroke; the past-fetch merges into the same map.
    let groups = new Map();

    function runSearch(q) {
      currentQuery = q;
      const store = window.AgendaStore;
      const state = store?.getState?.();
      const items = state ? Object.values(state.items || {}) : [];
      const matcher = compileMatcher(q);

      groups = new Map();
      items.filter(matcher.test).filter(visible).forEach(addToGroups);
      recurringHits(matcher).filter(visible).forEach(addToGroups);
      fetchPast(q);
      renderGroups();
    }

    // The occurrences that exist only as a RULE. The store holds a
    // recurring series as an AgendaSchedule plus whatever rows the
    // server has materialized (30 hours' worth), so `state.items` is
    // empty of a yearly birthday for 364 days a year — "Whisper's
    // Birthday" drew fine on its own day in the calendar and could not
    // be found by name from the search box, because the two were
    // reading different things. The day view expands the rule; this
    // now does the same, and everything downstream (grouping keyed on
    // `sched-<id>`, the details modal, "Go to date") already treats a
    // phantom like any other row.
    //
    // Bounded either side of today rather than open-ended: a search is
    // "when is the next one" / "when was the last one", and expanding a
    // daily rule to the end of time to answer that is wasted work.
    function recurringHits(matcher) {
      const store = window.AgendaStore;
      const R     = window.AgendaRecurrence;
      if (!store?.scheduleOccurrences || !R?.addDays) return [];

      const today = store.localDayKey?.() || new Date().toISOString().slice(0, 10);
      const pick  = (sched) => matchesWords(sched, matcher.words);
      const found = [
        ...store.scheduleOccurrences(pick, today, R.addDays(today, FUTURE_DAYS), { perSchedule: OCCURRENCE_CAP }),
        ...store.scheduleOccurrences(pick, R.addDays(today, -PAST_DAYS), today, { perSchedule: OCCURRENCE_CAP, take: "last" }),
      ];
      // The two windows share today, so a rule that lands on it comes
      // back from both — `addToGroups` keys on rule-plus-date and drops
      // the second one.
      return found.filter(matcher.test);
    }

    // The filter panel's hides, applied to search the same way
    // `applyAgendaVisibility` applies them to the calendar. That pass
    // walks rendered `.agenda-item` / `.cal-*` nodes, and a search hit
    // is neither, so search was the one view in the app that ignored
    // them — invisible while a hidden series had no rows to surface,
    // and immediately visible once this file started expanding rules:
    // "Whisper Birthday" on Ours 💕 is a duplicate BirthdaySync found
    // and hid on the user's behalf, and it came back to sit directly
    // under the "Whisper's Birthday" it was hidden for.
    //
    // Identity hides only — the agenda, the series, the one item, the
    // name pattern. `hide_completed` / `hide_tentative` are declutter
    // toggles about STATE, and search has explicit `is:completed` /
    // `is:pending` tokens for that; honoring both would mean a query
    // that contradicts itself and silently returns nothing.
    function visible(item) {
      const prefs = window.AgendaStore?.getPreferences?.() || {};
      const has = (list, value) => (list || []).some((v) => String(v) === String(value));
      const calendar = window.__agendaCalendarKey?.(item.agenda_id) ?? item.agenda_id;
      if (has(window.__agendaHiddenAgendaIds?.() || prefs.hidden_agenda_ids, calendar)) return false;
      if (item.agenda_schedule_id && has(prefs.hidden_schedule_ids, item.agenda_schedule_id)) return false;
      // A phantom's id is `p-<schedule>-<date>`; only a real row can be
      // hidden as a one-off, same guard applyAgendaVisibility uses.
      if (/^\d+$/.test(String(item.id)) && has(prefs.hidden_item_ids, item.id)) return false;
      return !(prefs.hidden_name_patterns || []).some((src) => {
        try { return new RegExp(src, "i").test(item.name || ""); }
        catch (err) { return false; }
      });
    }

    function addToGroups(item) {
      const now = Math.floor(Date.now() / 1000);
      const key = item.agenda_schedule_id ? `sched-${item.agenda_schedule_id}` : `item-${item.id}`;
      let g = groups.get(key);
      if (!g) {
        g = { key, items: [], seen: new Set(), scheduleId: item.agenda_schedule_id || null, futureCount: 0 };
        groups.set(key, g);
      }
      const dedupe = occurrenceKey(item);
      if (g.seen.has(dedupe)) return;
      g.seen.add(dedupe);
      g.items.push(item);
      if (stillOn(item, now)) g.futureCount++;
    }

    // Hasn't finished: one that's happening right now is still the next one.
    function stillOn(item, now = Math.floor(Date.now() / 1000)) {
      return ((item.kind === "event" && item.end_at) || item.start_at || 0) >= now;
    }

    // What makes two hits the SAME occurrence. An id alone doesn't: the
    // store's suppression map only knows about rows the store holds, so
    // an older materialized row arriving from the past fetch would sit
    // beside the phantom this search expanded for the same date and
    // count as two. For a series the identity is the rule plus the day
    // it falls on — a detached override claims its ORIGINAL day, same
    // rule the calendar uses to keep a moved occurrence from ghosting.
    function occurrenceKey(item) {
      if (!item.agenda_schedule_id) return `item-${item.id}`;
      const anchor = (item.detached && item.original_start_at) || item.start_at;
      return `${item.agenda_schedule_id}:${item.occurrence_date || dateISO(anchor)}`;
    }

    function dateISO(epochSeconds) {
      if (!epochSeconds) return "";
      const tz = window.AgendaStore?.getTimezone?.() || undefined;
      const parts = new Intl.DateTimeFormat("en-CA", {
        timeZone: tz, year: "numeric", month: "2-digit", day: "2-digit",
      }).formatToParts(new Date(epochSeconds * 1000));
      const map = {};
      parts.forEach((p) => { map[p.type] = p.value; });
      return `${map.year}-${map.month}-${map.day}`;
    }

    function representative(group) {
      const now = Math.floor(Date.now() / 1000);
      let nextFuture = null;
      let mostRecentPast = null;
      group.items.forEach((it) => {
        const start = it.start_at || 0;
        if (stillOn(it, now)) {
          if (!nextFuture || start < (nextFuture.start_at || 0)) nextFuture = it;
        } else {
          if (!mostRecentPast || start > (mostRecentPast.start_at || 0)) mostRecentPast = it;
        }
      });
      return nextFuture || mostRecentPast;
    }

    function renderGroups() {
      const withFuture = [];
      const pastOnly   = [];
      groups.forEach((g) => {
        (g.futureCount > 0 ? withFuture : pastOnly).push(g);
      });
      withFuture.sort((a, b) => (representative(a)?.start_at || 0) - (representative(b)?.start_at || 0));
      pastOnly.sort((a, b)  => (representative(b)?.start_at || 0) - (representative(a)?.start_at || 0));

      renderSection(futureSec, futureList, withFuture);
      renderSection(pastSec, pastList, pastOnly);
      showStatus();
    }

    function fetchPast(q) {
      const before = window.AgendaStore?.getWindowFrom?.();
      pastState = before ? "loading" : "done";
      if (!before) return;
      const fetchId = ++pastFetchId;
      const url = `${searchUrl}?q=${encodeURIComponent(q)}&before=${encodeURIComponent(before)}`;
      fetch(url, { credentials: "same-origin", headers: { Accept: "application/json" } })
        .then((res) => res.ok ? res.json() : Promise.reject(new Error(`HTTP ${res.status}`)))
        .then((body) => {
          if (fetchId !== pastFetchId || q !== currentQuery) return;
          pastState = "done";
          (body.items || []).filter(visible).forEach(addToGroups);
          renderGroups();
        })
        .catch(() => {
          if (fetchId !== pastFetchId) return;
          pastState = "failed";
          showStatus();
        });
    }

    function renderSection(sec, list, groupList) {
      list.replaceChildren();
      if (!groupList.length) {
        sec.classList.add("hidden");
        return;
      }
      groupList.forEach((g) => {
        const node = buildGroupRow(g);
        if (node) list.appendChild(node);
      });
      sec.classList.remove("hidden");
    }

    // One row per group. Representative = next upcoming occurrence when
    // available, else most-recent past. The last line says how it repeats.
    function buildGroupRow(group) {
      const rep = representative(group);
      if (!rep) return null;
      const attrs = rep.presentation_attrs || {};
      const row = document.createElement("button");
      row.type = "button";
      row.className = "agenda-search-hit";
      // Readonly only when the item genuinely is — `editable` is stamped
      // on every item by the aggregate payload and the search endpoint,
      // same convention month_view.js uses. Hardcoding it here hid the
      // details modal's Edit / Follow up buttons, leaving a hit with
      // "Go to date" as its only affordance.
      if (rep.editable === false) row.setAttribute("data-readonly", "");
      Object.keys(attrs).forEach((k) => {
        const v = attrs[k];
        row.setAttribute(`data-${k}`, v == null ? "" : String(v));
      });
      row.style.setProperty("--agenda-color", attrs["agenda-color"] || "");

      const body = document.createElement("div");
      body.className = "agenda-search-hit-body";

      const when = document.createElement("div");
      when.className = "agenda-search-hit-when";
      when.textContent = whenWords({
        startAt: rep.start_at,
        endAt:   rep.end_at,
        lastDay: rep.all_day && rep.end_at ? rep.end_at - 1 : null,
        allDay:  rep.all_day,
        kind:    rep.kind,
      });
      body.appendChild(when);

      const name = document.createElement("div");
      name.className = "agenda-search-hit-name";
      name.textContent = rep.name || "(untitled)";
      if (rep.completed_at) name.classList.add("completed");
      body.appendChild(name);

      if (rep.location) {
        const loc = document.createElement("div");
        loc.className = "agenda-search-hit-loc";
        loc.textContent = rep.location;
        body.appendChild(loc);
      }

      const repeats = scheduleSummary(rep);
      if (repeats) {
        const sub = document.createElement("div");
        sub.className = "agenda-search-hit-sub";
        sub.textContent = repeats;
        body.appendChild(sub);
      }

      row.appendChild(body);
      return row;
    }

    function scheduleSummary(item) {
      if (!item.agenda_schedule_id) return null;
      const sched = window.AgendaStore?.getSchedule?.(item.agenda_schedule_id);
      return seriesWords(sched);
    }

    // Delegated click: any hit row → hand off to the shared details modal.
    root.addEventListener("click", (e) => {
      const row = e.target.closest("[data-item-id]");
      if (!row) return;
      e.preventDefault();
      const opener = window.__openAgendaDetails;
      if (typeof opener !== "function") return;
      if (typeof window.hideModal === "function") window.hideModal("#agenda-search");
      opener(row);
    });

    input.addEventListener("input", onInput);
    // Enter shows the first one found.
    input.addEventListener("keydown", (e) => {
      if (e.key !== "Enter") return;
      e.preventDefault();
      const first = modal.querySelector(".agenda-search-hit");
      if (first && currentQuery === input.value.trim()) first.click();
      else onInput();
    });

    // Focus the input every time the modal opens so the user can start
    // typing immediately. modals.js triggers "modal.shown" via jQuery
    // after the animation; falling back to a raw event listener keeps
    // this file free of a jQuery dependency.
    if (window.jQuery) {
      window.jQuery(modal).on("modal.shown", () => {
        input.focus();
      });
    }
    modal.addEventListener("modal.shown", () => {
      input.focus();
    });
  }

  // `document.addEventListener("DOMContentLoaded", …)` never fires if the
  // event has already been dispatched — e.g. when this defer'd script
  // finishes evaluation AFTER the document is already interactive. Cover
  // both cases so a slow client / racy load order can't strand the modal
  // with no listeners.
  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", init);
  } else {
    init();
  }
})();

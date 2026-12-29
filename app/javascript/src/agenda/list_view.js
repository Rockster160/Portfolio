// List-view controller — boots AgendaStore on `.agenda-day-page` and
// `.agenda-week-page` shells, subscribes to store changes, and rebuilds
// each section from store items. One layout pass covers both views;
// the only difference is how many day-N sections the ERB renders.
//
// Section markup the ERB hands us (in both views):
//   <section class="agenda-section section-carry hidden" ...>
//     <div class="agenda-items" data-section="carry"></div>
//   </section>
//   <section data-section-day="0" data-date="YYYY-MM-DD">
//     <div class="agenda-items" data-section="day-0"></div>
//   </section>
//   ...etc for day-1, day-2, ... up to day-7 in week view
//
// The renderer (`agenda_item_renderer.js`) clones the item template per
// row; this file owns section grouping, sort, carry-over rule, empty
// state, and granular DOM diff against the previous render.

import { lastDayOf, laterDayWords } from "./event_words";

(function () {
  if (typeof window === "undefined") return;

  // Day and the 7-day list are both panes of the Agenda app's page (agenda/views.js), so both are
  // here, one showing. A hidden one is set up the first time it's shown, and brought to the
  // address each time after.
  document.addEventListener("DOMContentLoaded", () => {
    const roots = Array.from(document.querySelectorAll(".agenda-day-page, .agenda-week-page"));
    if (!roots.length) return;
    if (!window.AgendaStore || !window.AgendaSync || !window.AgendaItemRenderer) return;

    const showing = () => roots.filter((root) => !root.hidden);
    window.AgendaStore.hydrateFromLocal();
    window.AgendaStore.subscribe((reason) => {
      if (reason === "hydrate") return; // painted as each pane is shown
      showing().forEach(render);
    });
    window.AgendaSync.subscribeMonitor();
    window.AgendaSync.installResumeTriggers();
    window.AgendaSync.boot().then(() => showing().forEach(render));
    // No cold-start blocking indicator — empty sections show their "Nothing scheduled" hint
    // while the first sync lands, and any sync in flight shows in `.agenda-pending-badge`.
    window.__refreshAgendaList = () => showing().forEach(render);
    // The 3am rollover in agenda.js (applyDateRoll) snaps the showing pane to the new today.
    window.__agendaJumpToToday = () => showing().forEach(jumpToToday);

    roots.forEach((root) => {
      root.addEventListener("agenda:shown", () => showFromURL(root));
      if (!root.hidden) showFromURL(root);
    });
  });

  function showFromURL(root) {
    if (!root.hasAttribute("data-list-bound")) {
      root.setAttribute("data-list-bound", "");
      installNavInterception(root);
      installDateWatch(root);
      window.AgendaViews?.register(root, { jumpToDate: (epochSec) => jumpToDate(root, epochSec) });
    }
    // The service worker keeps one copy of the page per path, whatever its `?date=`, and a pane
    // shown again holds whatever day it was left on: the address decides the day before the
    // first paint.
    syncDateFromURL(root);
    reconcileToday(root);
    render(root);
  }

  function basePath(root) {
    return root.classList.contains("agenda-day-page") ? "/agenda" : "/agenda/week";
  }

  // Snap to a fresh "today". Only rewrites the address when the view is unpinned: a `?date=`
  // deep link stays where it was put.
  function jumpToToday(root) {
    const today = todayISO();
    const params = new URLSearchParams(window.location.search);
    if (!params.has("date")) {
      const url = new URL(basePath(root), window.location.origin);
      if (window.location.pathname + window.location.search !== url.pathname) {
        history.pushState(null, "", url.href);
      }
    }
    renderForDate(root, today);
  }

  // Shows the day of a freshly made event so it can be seen. Takes epoch seconds.
  function jumpToDate(root, epochSec) {
    if (!epochSec) return;
    const d = new Date(Number(epochSec) * 1000);
    const isoDate = `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
    if (root.dataset.currentDate === isoDate) return;
    history.pushState(null, "", `${basePath(root)}?date=${isoDate}`);
    renderForDate(root, isoDate);
  }

  // If the URL carries a `?date=YYYY-MM-DD` that disagrees with the
  // server-rendered `data-current-date`, walk the shell forward to
  // match. Used at boot to work around the SW's pathname-only shell
  // cache (see comment in init).
  function syncDateFromURL(root) {
    const params = new URLSearchParams(window.location.search);
    const urlDate = params.get("date");
    if (!urlDate || !/^\d{4}-\d{2}-\d{2}$/.test(urlDate)) return;
    if (root.dataset.currentDate === urlDate) return;
    renderForDate(root, urlDate);
  }

  // Same-view nav (prev/next day, "Jump to Today") is pure client-side:
  // update the URL, re-stamp date data attributes on root + sections, then
  // re-render from AgendaStore. Cross-view links (.cal-toggle-btn) hit
  // different shells so we let them navigate normally. Without this, every
  // arrow click was a full page reload — and the PWA service worker's
  // shell cache served the same /agenda HTML regardless of `?date=...`,
  // so the URL changed but the page stayed pinned on today.
  function installNavInterception(root) {
    root.addEventListener("click", (e) => {
      if (e.defaultPrevented) return;
      const link = e.target.closest(
        ".date-nav.prev, .date-nav.next, .agenda-jump-today"
      );
      if (!link) return;
      const href = link.getAttribute("href");
      if (!href || href.startsWith("#")) return;
      let url;
      try { url = new URL(href, window.location.origin); }
      catch (_) { return; }
      // Only same-pathname (same view) qualifies for client-side.
      if (url.pathname !== window.location.pathname) return;
      e.preventDefault();
      const dateISO = url.searchParams.get("date") || todayISO();
      history.pushState(null, "", url.href);
      renderForDate(root, dateISO);
    });
  }

  // Re-stamp every date-bearing attribute on the shell (root + sections +
  // date label + prev/next hrefs + jump-row visibility) so the next
  // `render()` reads them as if the page had been server-rendered for
  // `dateISO`. The shell never gets re-rendered — only the data
  // attributes change, then list_view's normal render pass paints the
  // store-backed sections.
  function renderForDate(root, dateISO) {
    root.dataset.currentDate = dateISO;
    // Refresh the "what is today" stamp too — the carry-over cover check
    // in render() (below) reads root.dataset.today. Without this update
    // a rollover-triggered re-render leaves the carry-over section
    // hidden even when the visible range now covers the new today.
    root.dataset.today = todayISO();

    const isDayView = root.classList.contains("agenda-day-page");
    const title = root.querySelector(".cal-toolbar-title");
    if (title) title.textContent = isDayView ? dayTitle(dateISO) : listTitle(dateISO);

    const path = basePath(root);
    // Day view steps by 1; week view steps by 7 (jumping a whole week at
    // a time matches the visible content — clicking prev/next on a
    // week-list view should not leave 6 of 7 days unchanged on screen).
    const stride = isDayView ? 1 : 7;
    const prevLink = root.querySelector(".date-nav.prev");
    const nextLink = root.querySelector(".date-nav.next");
    if (prevLink) prevLink.setAttribute("href", `${path}?date=${addDays(dateISO, -stride)}`);
    if (nextLink) nextLink.setAttribute("href", `${path}?date=${addDays(dateISO, +stride)}`);

    const today = todayISO();
    updateJumpRow(root, dateISO, today);

    // Each section's day and heading, as AgendasHelper#agenda_section_label draws them: Today
    // and Tomorrow while the view starts today, the day's name otherwise.
    const sectionLabel = (offset) => {
      const d = addDays(dateISO, offset);
      if (d === today) return "Today";
      if (dateISO === today && offset === 1) return "Tomorrow";
      return labelFor(d);
    };

    root.querySelectorAll(".agenda-section[data-section-day]").forEach((section) => {
      const offset = parseInt(section.dataset.sectionDay, 10);
      if (Number.isNaN(offset)) return;
      const sectionDate = addDays(dateISO, offset);
      section.dataset.date = sectionDate;
      const labelEl = section.querySelector(".section-header");
      if (labelEl) {
        labelEl.textContent = sectionLabel(offset);
      }
    });

    render(root);
  }

  // Whether the way back is offered, decided by comparing what the page is
  // SHOWING against what the date actually is. Both halves move underneath a
  // shell that is already on screen — the service worker serves one baked for
  // another day, and the day itself turns over while the app sits in the
  // background — so the question is asked again on every resume rather than
  // only when something here was clicked.
  function updateJumpRow(root, dateISO, today) {
    root.querySelector(".cal-today-btn")?.classList.toggle("is-off-today", dateISO !== today);
  }

  // A view carrying no `?date=` is the UNPINNED one, and it means "today" —
  // whatever today is by the time somebody looks at it. So a stale shell or a
  // rollover is not a missing button, it is the wrong DAY on screen, and
  // walking it forward is the fix; revealing the button would leave the stale
  // day there behind it. A pinned date stays where it was put and only has
  // the button reconciled.
  function reconcileToday(root) {
    const today = todayISO();
    const pinned = new URLSearchParams(window.location.search).has("date");

    if (!pinned && root.dataset.currentDate !== today) {
      renderForDate(root, today);
    } else if (root.dataset.today !== today) {
      // Pinned, but midnight has passed under it: the stamp every label and
      // the carry-over cover read from is a day behind.
      renderForDate(root, root.dataset.currentDate);
    } else {
      updateJumpRow(root, root.dataset.currentDate, today);
    }
  }

  // Coming back to the app is when the answer is most likely to have gone
  // stale, and it arrives as any of three events depending on how it was
  // left: a tab switch, a home-screen resume, or a back/forward cache
  // restore. All three are idempotent, so overlapping ones cost nothing.
  function installDateWatch(root) {
    const check = () => { if (!root.hidden) reconcileToday(root); };
    window.addEventListener("focus", check);
    window.addEventListener("pageshow", check);
    document.addEventListener("visibilitychange", () => {
      if (document.visibilityState === "visible") check();
    });
  }

  // Prefer the shared 3am-aware helper (defined in agenda.js) so a
  // section rendered between midnight and 3am is still labeled with
  // yesterday's date — matches User#perceived_today on the server.
  function todayISO() {
    if (typeof window.__agendaLogicalToday === "function") {
      return window.__agendaLogicalToday();
    }
    const d = new Date();
    const y = d.getFullYear();
    const m = String(d.getMonth() + 1).padStart(2, "0");
    const dd = String(d.getDate()).padStart(2, "0");
    return `${y}-${m}-${dd}`;
  }

  // The same titles AgendasHelper draws: "Mon, Dec 21", with the year once it isn't this one,
  // and the list's first and last day.
  function dayTitle(dateISO) {
    const d = new Date(`${dateISO}T12:00:00`);
    const options = { weekday: "short", month: "short", day: "numeric" };
    if (d.getFullYear() !== new Date().getFullYear()) options.year = "numeric";
    return d.toLocaleDateString(undefined, options);
  }

  function listTitle(dateISO) {
    const first = new Date(`${dateISO}T12:00:00`);
    const last = new Date(`${addDays(dateISO, 7)}T12:00:00`);
    const lastOptions = last.getMonth() === first.getMonth() ? { day: "numeric" } : { month: "short", day: "numeric" };
    return `${first.toLocaleDateString(undefined, { month: "short", day: "numeric" })} – ${last.toLocaleDateString(undefined, lastOptions)}`;
  }

  // A section's heading: "Tuesday, Dec 22", as AgendasHelper#agenda_section_label draws it.
  function labelFor(dateISO) {
    const d = new Date(`${dateISO}T12:00:00`);
    return d.toLocaleDateString(undefined, { weekday: "long", month: "short", day: "numeric" });
  }

  function render(root) {
    const todayISO = root.dataset.today;
    // Materialized items only — used for the carry-over scan, which is a
    // pure "what tasks are LATE but still active" query and only makes
    // sense for real persisted rows.
    const state = window.AgendaStore.getState();
    const materializedItems = Object.values(state.items || {});

    // For day/week sections we want materialized rows AND recurring
    // phantoms (a weekday standup whose Friday/Monday occurrences sit
    // beyond MATERIALIZE_WINDOW still needs to render). `itemsForRange`
    // is the store's authoritative "what's visible across this window"
    // — it expands schedules + suppresses materialized overrides for us.
    // Without this, navigating into next week showed nothing because
    // `state.items` only carries persisted rows; phantoms live in the
    // recurrence expander and never land in state.items.
    const dates = sectionDates(root);
    let sectionItems = dates.length > 0
      ? window.AgendaStore.itemsForRange(dates[0], dates[dates.length - 1])
      : [];

    // "Show Agenda" off → drop every event in that agenda from the
    // section list entirely. No `.agenda-item` DOM is built, so the
    // row leaves no trace (display:none would still leave the node
    // around for screen-reader/focus traversal). Item-level / pattern
    // hides are applied later by `applyAgendaVisibility` and use the
    // gutter-style CSS instead.
    const hiddenAgendaIds = new Set((window.__agendaHiddenAgendaIds?.() || []).map(String));
    if (hiddenAgendaIds.size > 0) {
      sectionItems = sectionItems.filter((it) => !hiddenAgendaIds.has(window.__agendaCalendarKey(it.agenda_id)));
    }

    // Leave-for markers: a drive whose departure crosses back onto an earlier
    // day gets a synthetic "🚙 Leave … for X" row on THAT day. The marker's
    // start_at is the leave epoch, so it buckets and sorts through the same
    // path as a real row — it just rides along in sectionItems.
    const markers = leaveMarkersFor(sectionItems, dates);
    if (markers.length > 0) sectionItems = sectionItems.concat(markers);

    // Carry-over: only painted if visible AND we cover today.
    const carrySection = root.querySelector(".section-carry");
    if (carrySection) {
      const coversToday = dates.includes(todayISO);
      let carryItems = coversToday ? carryOver(materializedItems, todayISO) : [];
      // Same agenda-toggle pre-filter as the day sections.
      if (hiddenAgendaIds.size > 0) {
        carryItems = carryItems.filter((it) => !hiddenAgendaIds.has(window.__agendaCalendarKey(it.agenda_id)));
      }
      paintCarry(carrySection, carryItems);
    }

    // Day sections: each carries a data-date the ERB stamped from the
    // server's view of "what date is this section for". Filter store
    // items per date.
    root.querySelectorAll(".agenda-section[data-section-day]").forEach((section) => {
      const date = section.dataset.date || sectionDateFromOffset(root, section);
      if (!date) return;
      const preview = section.classList.contains("section-tomorrow");
      const dayItems = itemsForDate(sectionItems, date);
      paintDaySection(section, dayItems, { preview, date });
    });
  }

  // Fallback for day view, which has only two sections (today/tomorrow)
  // and doesn't stamp a data-date — derive from the root's current-date.
  function sectionDateFromOffset(root, section) {
    const offset = parseInt(section.dataset.sectionDay, 10);
    if (Number.isNaN(offset)) return null;
    const base = root.dataset.currentDate;
    return base ? addDays(base, offset) : null;
  }

  function sectionDates(root) {
    return Array.from(root.querySelectorAll(".agenda-section[data-section-day]"))
      .map((s) => s.dataset.date || sectionDateFromOffset(root, s))
      .filter(Boolean);
  }

  function paintCarry(section, items) {
    const container = section.querySelector('.agenda-items[data-section="carry"]');
    if (container) diffItems(container, items, {});
    countShown(section);
  }

  // Goes by the rows that show: one hidden by a filter leaves its section as empty as having none.
  function countShown(section) {
    const shown = section.querySelectorAll(".agenda-item:not(.hidden-by-filter)").length;
    if (section.classList.contains("section-carry")) {
      section.classList.toggle("hidden", shown === 0);
      const countEl = section.querySelector(".section-count");
      if (countEl) countEl.textContent = String(shown);
    }
    section.querySelector(".agenda-section-empty")?.classList.toggle("hidden", shown > 0);
  }

  // agenda.js hides and shows rows after they're drawn, and as a filter is changed.
  window.__agendaCountShownRows = () => {
    document.querySelectorAll(".agenda-list-pane .agenda-section").forEach(countShown);
  };

  function paintDaySection(section, items, opts) {
    const container = section.querySelector(".agenda-items[data-section]");
    if (!container) return;
    diffItems(container, items, opts);
    showLaterDays(container, items, opts.date);
    countShown(section);
  }

  // One that began on an earlier day says when it's over, not when it started.
  function showLaterDays(container, items, date) {
    items.forEach((item) => {
      const words = !item.marker && laterDayWords(item, date);
      if (!words) return;
      const row = container.querySelector(`.agenda-item[data-item-id="${cssEscape(String(item.id))}"]`);
      const time = row?.querySelector(".agenda-item-time");
      if (!time) return;
      time.setAttribute("data-format", "words");
      time.setAttribute("data-words", words);
      window.__hydrateAgendaTimeNode?.(time);
    });
  }

  // Granular DOM diff: keep matching rows by mutating fields in place
  // (no flicker, no focus loss, no scroll jump); only build/insert when
  // an item is genuinely new; only remove when it's gone. The renderer's
  // `patchAgendaItem` is responsible for syncing every visible field
  // and data-* attribute against the latest store snapshot.
  function diffItems(container, items, opts) {
    const existing = new Map();
    container.querySelectorAll(".agenda-item[data-item-id]").forEach((el) => {
      existing.set(el.dataset.itemId, el);
    });

    const desiredIds = new Set();
    items.forEach((item) => {
      const id = String(item.id);
      desiredIds.add(id);
      const prev = existing.get(id);
      if (prev) {
        // In-place patch — keeps the node identity, no DOM lifecycle churn.
        window.AgendaItemRenderer.patchAgendaItem(prev, item, { preview: !!opts.preview });
      } else {
        const node = window.AgendaItemRenderer.buildAgendaItem(item, { preview: !!opts.preview });
        if (node) container.appendChild(node);
      }
    });

    existing.forEach((el, id) => {
      if (!desiredIds.has(id)) el.remove();
    });

    // Reorder to match the sorted desired list — uses `insertBefore` /
    // `prepend` which keep node identity intact (move, not rebuild).
    let prev = null;
    items.forEach((item) => {
      const id = String(item.id);
      const el = container.querySelector(`.agenda-item[data-item-id="${cssEscape(id)}"]`);
      if (!el) return;
      if (prev) {
        if (el.previousElementSibling !== prev) prev.after(el);
      } else if (container.firstElementChild !== el) {
        container.prepend(el);
      }
      prev = el;
    });
  }

  // ---------- date filters ----------

  function itemsForDate(items, dateISO) {
    return items.filter((it) => itemVisibleOn(it, dateISO)).sort(sortByStart);
  }

  // One synthetic "leave-for" marker per item whose derived departure lands on
  // an earlier local day than the event AND that earlier day is on screen. The
  // marker factory + leave math live on the renderer so they're unit-tested
  // there; here we only decide which earlier-day departures to surface.
  function leaveMarkersFor(items, dates) {
    const Renderer = window.AgendaItemRenderer;
    if (!Renderer || typeof Renderer.makeLeaveMarker !== "function") return [];

    const visibleDays = new Set(dates);
    const out = [];
    items.forEach((it) => {
      if (!it || it.marker || !it.start_at || it.all_day) return;
      const info = Renderer.deriveLeave(it.presentation_attrs || {});
      if (!info.visible || !info.leaveEpoch) return;

      const startISO = epochToISO(Number(it.start_at));
      const leaveISO = epochToISO(info.leaveEpoch);
      if (leaveISO >= startISO) return;        // same local day — nothing to surface
      if (!visibleDays.has(leaveISO)) return;  // the earlier day isn't on screen

      out.push(Renderer.makeLeaveMarker(it, info.leaveEpoch, leaveISO));
    });
    return out;
  }

  // Mirrors `User#agenda_carry_over_items`: kind:task, start_at <
  // today's local midnight, completed_at NULL OR >= today's midnight.
  function carryOver(items, todayISO) {
    const todayMidnight = midnightEpoch(todayISO);
    return items
      .filter((it) => it.kind === "task")
      .filter((it) => Number(it.start_at) < todayMidnight)
      .filter((it) => !it.completed_at || Number(it.completed_at) >= todayMidnight)
      .sort(sortByStart);
  }

  function itemVisibleOn(item, dateISO) {
    if (!item.start_at) return false;
    if (item.all_day) {
      // end_at follows Google's exclusive-next-day-midnight convention,
      // so a 1-day all-day Bday has end_at = tomorrow's midnight epoch.
      // Walk back one second to get the inclusive last-day epoch, then
      // convert to ISO — without this a Bday would render on both today
      // AND tomorrow's sections.
      const startISO = epochToISO(item.start_at);
      const endEpoch = item.end_at || item.start_at;
      const endISO = epochToISO(Number(endEpoch) - 1);
      return dateISO >= startISO && dateISO <= endISO;
    }
    if (item.marker) return epochToISO(item.start_at) === dateISO;
    return epochToISO(item.start_at) <= dateISO && dateISO <= lastDayOf(item);
  }

  function sortByStart(a, b) {
    return (Number(a.start_at) || 0) - (Number(b.start_at) || 0);
  }

  // ---------- date helpers ----------

  function pad(n) {
    return String(n).padStart(2, "0");
  }

  function midnightEpoch(dateISO) {
    const d = new Date(`${dateISO}T00:00:00`);
    return Math.floor(d.getTime() / 1000);
  }

  function epochToISO(epoch) {
    const d = new Date(Number(epoch) * 1000);
    const y = d.getFullYear();
    const m = String(d.getMonth() + 1).padStart(2, "0");
    const dd = String(d.getDate()).padStart(2, "0");
    return `${y}-${m}-${dd}`;
  }

  function addDays(iso, n) {
    const d = new Date(`${iso}T12:00:00`);
    d.setDate(d.getDate() + n);
    const y = d.getFullYear();
    const m = String(d.getMonth() + 1).padStart(2, "0");
    const dd = String(d.getDate()).padStart(2, "0");
    return `${y}-${m}-${dd}`;
  }

  function cssEscape(str) {
    return (window.CSS && window.CSS.escape) ? window.CSS.escape(str) : String(str).replace(/"/g, '\\"');
  }
})();

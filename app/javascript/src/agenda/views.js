// Day, the 7-day list, Week and Month are panes of one page (agendas/app.html.erb). This switches
// between them in place: the pane the address names is shown and the others are `hidden`, so
// changing view never loads a page and each pane keeps its place for when it's shown again.
//
// A pane's own script handles moving within it (back, forward, Today). This handles moving
// between panes and back/forward through history, then tells the pane with `agenda:shown` so it
// can bring itself to the address and lay itself out: a hidden pane has no size to measure.
//
// The wall's /calendar page is one pane on its own; history still reaches it through here.

(function () {
  if (typeof window === "undefined") return;

  const PATHS = {
    day:   "/agenda",
    list:  "/agenda/week",
    week:  "/agenda/grid",
    month: "/agenda/month",
  };
  const VIEW_FOR_PATH = Object.fromEntries(Object.entries(PATHS).map(([view, path]) => [path, view]));

  function app() { return document.querySelector("[data-agenda-app]"); }

  function panes() {
    return Array.from(document.querySelectorAll(".agenda-pane[data-view], .agenda-page[data-view]"));
  }

  function active() {
    return panes().find((pane) => !pane.hidden) || null;
  }

  function paneFor(view) {
    return panes().find((pane) => pane.dataset.view === view) || null;
  }

  function pad(n) { return String(n).padStart(2, "0"); }

  function todayISO() {
    if (typeof window.__agendaLogicalToday === "function") return window.__agendaLogicalToday();
    const d = new Date();
    return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
  }

  function mondayOf(iso) {
    const d = new Date(`${iso}T12:00:00`);
    d.setDate(d.getDate() - ((d.getDay() + 6) % 7));
    return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
  }

  // The day the showing pane is on, to carry to the next one. Month is on today while it shows
  // this month, and on the 1st of any other.
  function dateOf(pane) {
    const today = todayISO();
    if (!pane) return today;
    if (pane.dataset.view === "month") {
      const month = pane.dataset.visibleMonth || (pane.dataset.currentDate || "").slice(0, 7);
      if (!month || month === today.slice(0, 7)) return today;
      return `${month}-01`;
    }
    if (pane.dataset.view === "week") {
      const date = pane.dataset.currentDate || today;
      return mondayOf(date) === mondayOf(today) ? today : date;
    }
    return pane.dataset.currentDate || today;
  }

  // A view's address for a day. Showing today it carries no date, which is the view that rolls
  // over to the next day on its own.
  function hrefFor(view, date) {
    const today = todayISO();
    if (view === "month") {
      const month = date.slice(0, 7);
      return month === today.slice(0, 7) ? PATHS.month : `${PATHS.month}?month=${month}`;
    }
    if (view === "week") {
      return mondayOf(date) === mondayOf(today) ? PATHS.week : `${PATHS.week}?date=${date}`;
    }
    return date === today ? PATHS[view] : `${PATHS[view]}?date=${date}`;
  }

  // The toolbar actions are drawn once and go with whichever pane is showing.
  function moveActions(pane) {
    const actions = document.querySelector("[data-agenda-actions]");
    const toolbar = pane.querySelector(".cal-toolbar");
    if (actions && toolbar && actions.parentElement !== toolbar) toolbar.appendChild(actions);
  }

  // Each pane's scrolling area. Hidden, it has no scroll position, so it's kept here and put
  // back when the pane shows again.
  const SCROLLERS = ".agenda-list-scroll, .cal-week-grid, .cal-month-grid";

  function keepPlace(pane) {
    pane.querySelectorAll(SCROLLERS).forEach((el) => {
      el.dataset.keptScroll = el.scrollTop;
      el.dataset.keptScrollLeft = el.scrollLeft;
    });
  }

  function restorePlace(pane) {
    pane.querySelectorAll(SCROLLERS).forEach((el) => {
      if (el.dataset.keptScroll === undefined) return;
      el.scrollTop = Number(el.dataset.keptScroll);
      el.scrollLeft = Number(el.dataset.keptScrollLeft);
      delete el.dataset.keptScroll;
      delete el.dataset.keptScrollLeft;
    });
  }

  function show(view) {
    const target = paneFor(view);
    if (!target) return null;
    const leaving = active();
    if (leaving && leaving !== target) keepPlace(leaving);
    panes().forEach((pane) => { pane.hidden = pane !== target; });
    if (leaving !== target) restorePlace(target);
    moveActions(target);
    const first = !target.hasAttribute("data-shown");
    target.setAttribute("data-shown", "");
    target.dispatchEvent(new CustomEvent("agenda:shown", { detail: { first } }));
    return target;
  }

  // Shows the view at `href` and puts it in history. False when the address isn't one of the
  // views, for the caller to load it as a page.
  function go(href) {
    let url;
    try { url = new URL(href, window.location.origin); } catch (_) { return false; }
    if (url.origin !== window.location.origin) return false;
    const view = VIEW_FOR_PATH[url.pathname];
    if (!view || !app() || !paneFor(view)) return false;
    if (url.pathname + url.search !== window.location.pathname + window.location.search) {
      history.pushState(null, "", url.pathname + url.search);
    }
    if (document.querySelector(".modal.shown") && typeof window.hideModal === "function") {
      window.hideModal();
    }
    show(view);
    return true;
  }

  function onClick(event) {
    if (event.defaultPrevented) return;
    if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
    if (event.button !== undefined && event.button !== 0) return;
    const link = event.target.closest("a[href]");
    if (!link || link.target === "_blank") return;

    // Day / Week / Month and the list button carry the showing pane's day across.
    const view = link.dataset.agendaView;
    if (view) {
      event.preventDefault();
      go(hrefFor(view, dateOf(active())));
      return;
    }

    // Back, forward and Today within a pane belong to the pane's own script.
    if (link.closest(".cal-toolbar-nav")) return;

    // Any other link to a view, like "Go to date" on an event.
    if (go(link.href)) event.preventDefault();
  }

  window.AgendaViews = {
    active,
    go,
    hrefFor,

    // Hooks a pane's script answers for it: `jumpToDate(epochSeconds)` after an event is made.
    register(pane, hooks) { pane.agendaHooks = Object.assign(pane.agendaHooks || {}, hooks); },
  };

  // Called after an event is added, to show the day it's on in whatever view is showing.
  window.__agendaJumpToDate = (epochSeconds) => {
    active()?.agendaHooks?.jumpToDate?.(epochSeconds);
  };

  document.addEventListener("DOMContentLoaded", () => {
    const pane = active();
    if (!pane) return;
    pane.setAttribute("data-shown", "");

    // Capturing, so a toggle is handled before the pane's own click handlers see it.
    if (app()) document.addEventListener("click", onClick, true);

    window.addEventListener("popstate", () => {
      const view = app() ? VIEW_FOR_PATH[window.location.pathname] : pane.dataset.view;
      if (view) show(view);
    });
  });
})();

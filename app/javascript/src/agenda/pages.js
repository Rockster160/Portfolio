// The Agenda app's pages open in place. A link or a form to another of its pages swaps the
// screen showing (agenda/screens.js) for that page's, with its title and body classes, and
// pushes the address, so moving around the app never loads a page.
//
// A tap always changes the screen there and then, whatever the connection is doing. A page opened
// before comes back as it last was. Any other shows its bar and a spinner until it arrives, or
// says it couldn't and offers to try again. Pages come from the service worker's copy, then are
// fetched again and replaced if they changed while nobody is in them. The calendar is set aside rather than
// destroyed when another page shows, and comes back as it was, its views switched by
// agenda/views.js. Opened on another page first, the calendar is a load, from the same copy.
//
// Anything that isn't one of the app's pages (signing out, Help, another part of the site) is
// left to the browser.

import { screenShown } from "./screens";

export const CALENDAR_PATHS = ["/agenda", "/agenda/week", "/agenda/grid", "/agenda/month"];
const PAGE_PATH = /^\/agenda\/(manage|account|new|[^/]+\/(edit|people))$/;
const FRESH_HEADER = "X-Agenda-Fresh";

export function isAgendaPage(pathname) {
  return CALENDAR_PATHS.includes(pathname) || PAGE_PATH.test(pathname);
}

(function () {
  if (typeof window === "undefined") return;

  // The calendar while another page shows, with what the page had around it.
  let calendar = null;
  // Each page as it last arrived, by address.
  const arrived = new Map();
  // The address being opened, so one that arrives after another was asked for is left alone.
  let opening = null;

  function screen() { return document.querySelector("[data-agenda-screen]"); }
  function isCalendar(el) { return !!el?.hasAttribute("data-agenda-app"); }

  function parse(html) {
    const doc = new DOMParser().parseFromString(html, "text/html");
    return { doc, next: doc.querySelector("[data-agenda-screen]") };
  }

  // A server message that came with the page, shown as the page would have on load.
  function showFlashes(doc) {
    const banners = doc.querySelectorAll(".flash-banner");
    if (!banners.length) return;
    if (typeof window.dismissFlash === "function") window.dismissFlash();
    banners.forEach((banner) => document.body.appendChild(banner));
    setTimeout(() => window.dismissFlash?.(), 8000);
  }

  // The page's own classes on <html> (layouts/application); the rest, like dark mode, stay.
  function pageClasses(el) {
    return Array.from(el.classList).filter((name) => /^html-(ctr|act)-/.test(name));
  }

  function setPageClasses(names) {
    const root = document.documentElement;
    root.classList.remove(...pageClasses(root));
    root.classList.add(...names);
  }

  function swapTo(next, { title, bodyClass, htmlClasses }) {
    const leaving = screen();
    if (isCalendar(leaving)) {
      calendar = {
        el:          leaving,
        title:       document.title,
        bodyClass:   document.body.className,
        htmlClasses: pageClasses(document.documentElement),
      };
    }
    if (leaving) leaving.replaceWith(next);
    else document.body.appendChild(next);
    document.title = title;
    document.body.className = bodyClass;
    setPageClasses(htmlClasses);
    window.scrollTo(0, 0);
  }

  // A page on its way: the app's bar with the way back, and a spinner or what went wrong.
  function waitingScreen(title) {
    const el = document.createElement("div");
    el.className = "panel-app agenda-waiting";
    el.setAttribute("data-agenda-screen", "");
    el.innerHTML = `
      <div class="panel-page">
        <header class="panel-topbar">
          <a class="panel-icon-btn" href="${CALENDAR_PATHS[0]}" aria-label="Back to the calendar">‹</a>
          <h1></h1>
        </header>
        <div class="agenda-waiting-spinner" role="status" aria-label="Loading"><i class="fa fa-spinner fa-spin"></i></div>
        <div class="agenda-waiting-failed" hidden>
          <p>Couldn't reach the server</p>
          <button type="button" class="panel-btn panel-btn-primary" data-agenda-try-again>Try again</button>
        </div>
      </div>`;
    el.querySelector("h1").textContent = title;
    return el;
  }

  function showWaiting(href, title) {
    const el = waitingScreen(title);
    swapTo(el, {
      title:       title || document.title,
      bodyClass:   isCalendar(screen()) ? "" : document.body.className,
      htmlClasses: pageClasses(document.documentElement),
    });
    el.querySelector("[data-agenda-try-again]").addEventListener("click", () => {
      el.querySelector(".agenda-waiting-spinner").hidden = false;
      el.querySelector(".agenda-waiting-failed").hidden = true;
      load(href);
    });
    return el;
  }

  function showPage(html, href, { push, flashes = true }) {
    const { doc, next } = parse(html);
    // The calendar only ever comes back as itself, never as a second copy.
    if (!next || isCalendar(next)) return false;
    remember(href, html);
    if (push) history.pushState({ agendaPage: true }, "", href);
    swapTo(next, {
      title:       doc.title,
      bodyClass:   doc.body.className,
      htmlClasses: pageClasses(doc.documentElement),
    });
    if (flashes) showFlashes(doc);
    screenShown(next);
    return true;
  }

  // Someone is in the page: typing, or a change still saving (its control greys until the
  // server answers).
  function busy(el) {
    const active = document.activeElement;
    if (active && active !== document.body && el.contains(active) && active.matches("input, textarea, select, [contenteditable]")) {
      return true;
    }
    return !!el.querySelector("input:disabled, select:disabled, button:disabled");
  }

  function remember(href, html) {
    const url = new URL(href, window.location.origin);
    arrived.set(url.pathname + url.search, html);
  }

  // A page straight from the server is already current; one from a copy isn't.
  async function bringCurrent(href, { fromCopy = !!navigator.serviceWorker?.controller } = {}) {
    if (!fromCopy) return;
    const showing = screen();
    let html;
    try {
      const res = await fetch(href, {
        credentials: "same-origin",
        headers:     { Accept: "text/html", [FRESH_HEADER]: "1" },
      });
      if (!res.ok) return;
      html = await res.text();
    } catch (_) {
      return;
    }
    if (screen() !== showing || busy(showing)) return;
    const { next } = parse(html);
    if (!next) return;
    remember(href, html);
    if (next.outerHTML === showing.agendaSource) return;
    const opened = Array.from(showing.querySelectorAll("details[id][open]"), (el) => el.id);
    showing.replaceWith(next);
    screenShown(next);
    // What someone opened stays open. After screenShown, which keeps the markup as it arrived.
    next.querySelectorAll("details[id]").forEach((el) => { el.open = opened.includes(el.id); });
  }

  // Calendars can be added, renamed or removed on the other pages, and the calendar's lists of
  // them are drawn into its markup, so they're drawn again from a fresh copy, each from the one
  // of its kind (`data-agenda-calendars`). Their clicks are handled on the lists themselves, which
  // stay. The calendar is the only screen by now, and some of its lists (the filter's) live
  // outside it while open, so they're looked for in the whole page.
  async function redrawCalendars(pathname) {
    let html;
    try {
      const res = await fetch(pathname, {
        credentials: "same-origin",
        headers:     { Accept: "text/html", [FRESH_HEADER]: "1" },
      });
      if (!res.ok) return;
      html = await res.text();
    } catch (_) {
      return;
    }
    if (!isCalendar(screen())) return;
    const fresh = parse(html).doc;
    document.querySelectorAll("[data-agenda-calendars]").forEach((list) => {
      const kind = list.dataset.agendaCalendars;
      const drawn = fresh.querySelector(`[data-agenda-calendars="${kind}"]`);
      if (drawn && list.innerHTML !== drawn.innerHTML) list.innerHTML = drawn.innerHTML;
    });
    document.dispatchEvent(new CustomEvent("agenda:calendars-redrawn"));
  }

  function backToCalendar(pathname) {
    const leaving = screen();
    if (!calendar || !leaving) return false;
    leaving.replaceWith(calendar.el);
    document.title = calendar.title;
    document.body.className = calendar.bodyClass;
    setPageClasses(calendar.htmlClasses);
    calendar = null;
    redrawCalendars(pathname);
    return true;
  }

  async function open(href, { push, title = "" }) {
    const url = new URL(href, window.location.origin);
    if (CALENDAR_PATHS.includes(url.pathname)) {
      opening = null;
      if (isCalendar(screen())) return false;
      if (!backToCalendar(url.pathname)) {
        window.location.assign(url.href);
        return true;
      }
      // Views switches to the pane the address names and brings it up to date.
      if (push && !window.AgendaViews?.go(url.pathname + url.search)) window.location.assign(url.href);
      return true;
    }

    if (push) history.pushState({ agendaPage: true }, "", url.href);
    opening = url.href;
    const kept = arrived.get(url.pathname + url.search);
    if (kept && showPage(kept, url.href, { push: false, flashes: false })) {
      opening = null;
      bringCurrent(url.href, { fromCopy: true });
      return true;
    }
    showWaiting(url.href, title);
    load(url.href);
    return true;
  }

  async function load(href) {
    const waiting = screen();
    let html;
    try {
      const res = await fetch(href, { credentials: "same-origin", headers: { Accept: "text/html" } });
      html = await res.text();
      if (!res.ok && !html.includes("data-agenda-screen")) throw new Error(`${res.status}`);
    } catch (_) {
      if (screen() !== waiting) return;
      waiting.querySelector(".agenda-waiting-spinner").hidden = true;
      waiting.querySelector(".agenda-waiting-failed").hidden = false;
      return;
    }
    if (opening !== href || screen() !== waiting) return;
    opening = null;
    // Not one of the app's pages after all, such as the sign-in it redirected to.
    if (!showPage(html, href, { push: false })) window.location.assign(href);
    else bringCurrent(href);
  }

  function onClick(event) {
    if (event.defaultPrevented || !screen()) return;
    if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
    if (event.button !== undefined && event.button !== 0) return;
    const link = event.target.closest("a[href]");
    if (!link || link.target || link.hasAttribute("download") || link.dataset.method) return;
    let url;
    try { url = new URL(link.href, window.location.origin); } catch (_) { return; }
    if (url.origin !== window.location.origin || !isAgendaPage(url.pathname)) return;
    // The calendar's own links are its views' and panes' to handle.
    if (CALENDAR_PATHS.includes(url.pathname) && isCalendar(screen())) return;
    event.preventDefault();
    open(url.href, { push: true, title: link.getAttribute("aria-label") || link.textContent.trim() });
  }

  // The button pressed spins and the form can't be sent twice until the answer is in.
  function sending(form, submitter) {
    const button = submitter || form.querySelector("button[type=submit], input[type=submit], button:not([type])");
    form.setAttribute("data-sending", "");
    button?.classList.add("is-loading");
    if (button) button.disabled = true;
    return () => {
      form.removeAttribute("data-sending");
      button?.classList.remove("is-loading");
      if (button) button.disabled = false;
    };
  }

  // A form on one of the app's pages is sent from here, and the page it lands on shown in place:
  // the one it redirects to, or itself again with what was wrong.
  async function onSubmit(event) {
    if (event.defaultPrevented || !screen()) return;
    const form = event.target;
    if (!(form instanceof HTMLFormElement) || !screen().contains(form)) return;
    if (form.target || form.dataset.remote) return;
    if ((form.getAttribute("method") || "get").toLowerCase() !== "post") return;
    let action;
    try { action = new URL(form.action, window.location.origin); } catch (_) { return; }
    if (action.origin !== window.location.origin) return;

    event.preventDefault();
    if (form.hasAttribute("data-sending")) return;
    const body = new FormData(form);
    if (event.submitter?.name) body.append(event.submitter.name, event.submitter.value);
    const done = sending(form, event.submitter);
    let res;
    let html;
    try {
      res = await fetch(action.href, {
        method:      "POST",
        body,
        credentials: "same-origin",
        headers:     { Accept: "text/html" },
      });
      html = await res.text();
    } catch (_) {
      window.addFlashAlert?.("Couldn't reach the server. Try again in a moment.");
      done();
      return;
    }

    const landed = new URL(res.url || action.href);
    if (res.redirected && CALENDAR_PATHS.includes(landed.pathname)) {
      open(landed.href, { push: true });
      return;
    }
    // What was saved can show on any of the pages kept.
    arrived.clear();
    const push = res.redirected && isAgendaPage(landed.pathname) && landed.href !== window.location.href;
    if (showPage(html, landed.href, { push })) return;
    if (res.redirected) window.location.assign(landed.href);
    else window.location.reload();
  }

  window.addEventListener("popstate", () => {
    if (!screen()) return;
    const { pathname, href } = window.location;
    if (CALENDAR_PATHS.includes(pathname)) {
      // agenda/views.js shows the view once the calendar is back.
      if (!isCalendar(screen()) && !backToCalendar(pathname)) window.location.reload();
      return;
    }
    if (PAGE_PATH.test(pathname)) open(href, { push: false });
  });

  document.addEventListener("click", onClick);
  document.addEventListener("submit", onSubmit);

  // A page opened on its own came from the same copy, so it's brought current the same way.
  document.addEventListener("DOMContentLoaded", () => {
    const showing = screen();
    if (showing && !isCalendar(showing)) bringCurrent(window.location.href);
  });
})();

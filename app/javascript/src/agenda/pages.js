// The Agenda app's pages open in place. A link or a form to another of its pages swaps the
// screen showing (agenda/screens.js) for that page's, with its title and body classes, and
// pushes the address, so moving around the app never loads a page.
//
// Pages come from the service worker's copy, so they show at once, then are fetched again and
// replaced if they changed while nobody is in them. The calendar is set aside rather than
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

  function showPage(html, href, { push }) {
    const { doc, next } = parse(html);
    // The calendar only ever comes back as itself, never as a second copy.
    if (!next || isCalendar(next)) return false;
    if (push) history.pushState({ agendaPage: true }, "", href);
    swapTo(next, {
      title:       doc.title,
      bodyClass:   doc.body.className,
      htmlClasses: pageClasses(doc.documentElement),
    });
    showFlashes(doc);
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

  async function bringCurrent(href) {
    if (!navigator.serviceWorker?.controller) return;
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
    if (!next || next.outerHTML === showing.agendaSource) return;
    showing.replaceWith(next);
    screenShown(next);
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

  async function open(href, { push }) {
    const url = new URL(href, window.location.origin);
    if (CALENDAR_PATHS.includes(url.pathname)) {
      if (isCalendar(screen())) return false;
      if (!backToCalendar(url.pathname)) {
        window.location.assign(url.href);
        return true;
      }
      // Views switches to the pane the address names and brings it up to date.
      if (push && !window.AgendaViews?.go(url.pathname + url.search)) window.location.assign(url.href);
      return true;
    }

    let html;
    try {
      const res = await fetch(url.href, { credentials: "same-origin", headers: { Accept: "text/html" } });
      html = await res.text();
      if (!res.ok && !html.includes("data-agenda-screen")) throw new Error(`${res.status}`);
    } catch (_) {
      window.location.assign(url.href);
      return true;
    }
    if (!showPage(html, url.href, { push })) window.location.assign(url.href);
    else bringCurrent(url.href);
    return true;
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
    open(url.href, { push: true });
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
    const body = new FormData(form);
    if (event.submitter?.name) body.append(event.submitter.name, event.submitter.value);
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
      form.querySelectorAll("[disabled]").forEach((el) => { el.disabled = false; });
      return;
    }

    const landed = new URL(res.url || action.href);
    if (res.redirected && CALENDAR_PATHS.includes(landed.pathname)) {
      open(landed.href, { push: true });
      return;
    }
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

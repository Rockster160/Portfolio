// Each of the Agenda app's pages is one screen: the element marked `data-agenda-screen`. A screen
// can arrive with the page, or later, swapped in place by agenda/pages.js, so a page's script
// binds to a screen when it's shown rather than once when the page loads.
//
//   onAgendaScreen("[data-agenda-people]", (el) => { ... })
//
// runs for every element the selector finds in a screen as it's shown, the screen itself included.

const handlers = [];

export function onAgendaScreen(selector, init) {
  handlers.push({ selector, init });
}

export function screenShown(screen) {
  // The markup as it arrived, before any script adds to it, so agenda/pages.js can tell whether
  // a fresher copy is different.
  if (screen.agendaSource === undefined) screen.agendaSource = screen.outerHTML;
  handlers.forEach(({ selector, init }) => {
    const found = Array.from(screen.querySelectorAll(selector));
    if (screen.matches(selector)) found.unshift(screen);
    found.forEach((el) => {
      try {
        init(el);
      } catch (error) {
        console.error("[agenda] a screen's script failed", error);
      }
    });
  });
}

if (typeof document !== "undefined") {
  document.addEventListener("DOMContentLoaded", () => {
    const screen = document.querySelector("[data-agenda-screen]");
    if (screen) screenShown(screen);
  });
}

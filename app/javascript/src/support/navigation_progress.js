// A line across the top from the moment a link or form is off to another page
// until that page replaces this one, so a tap always shows it landed however
// slow the connection. Anything a page handles itself has already stopped the
// event by the time it gets here, and shows its own.

let bar = null;
let timeout = null;

// Long enough for a slow page, and past that nothing is coming.
const GIVE_UP_MS = 30000;

export function showNavigationProgress() {
  clearTimeout(timeout);
  timeout = setTimeout(hideNavigationProgress, GIVE_UP_MS);
  if (bar) return;
  bar = document.createElement("div");
  bar.className = "navigation-progress";
  bar.setAttribute("role", "progressbar");
  bar.setAttribute("aria-label", "Loading");
  document.body.append(bar);
}

export function hideNavigationProgress() {
  clearTimeout(timeout);
  bar?.remove();
  bar = null;
}

function leavesThePage(link, event) {
  if (event.defaultPrevented || event.button !== 0) return false;
  if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return false;
  if ((link.target && link.target !== "_self") || link.hasAttribute("download")) return false;
  // rails-ujs sends these itself, without leaving.
  if (link.dataset.remote || link.dataset.method) return false;
  const url = new URL(link.href, window.location.href);
  if (!/^https?:$/.test(url.protocol)) return false;
  return url.pathname + url.search !== window.location.pathname + window.location.search || !url.hash;
}

// On the window, after every handler of the page's own.
window.addEventListener("click", (event) => {
  const link = event.target.closest?.("a[href]");
  if (link?.getAttribute("href") && leavesThePage(link, event)) showNavigationProgress();
});
window.addEventListener("submit", (event) => {
  const form = event.target;
  if (event.defaultPrevented || form.dataset?.remote || (form.target && form.target !== "_self")) return;
  showNavigationProgress();
});
// Back to a page the browser kept, bar and all.
window.addEventListener("pageshow", hideNavigationProgress);

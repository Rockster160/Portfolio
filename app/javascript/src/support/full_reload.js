// "Reload everything": this device's kept pages and data thrown away and fetched again, for a page
// that's stuck on something old. `[data-full-reload="agenda"]` or `"familiar"` on a button.
//
// Nothing is thrown away until the server has answered with the real page, so pressing it with no
// connection costs nothing. Changes and messages still waiting to send are never part of it. The
// service worker stays registered, since a browser's notifications belong to its registration.

import { setSignedOut, signIn } from "./signed_out";

const WAIT_MS = 12_000;

function forget(matches) {
  Object.keys(localStorage).filter(matches).forEach((key) => localStorage.removeItem(key));
}

// What Familiar keeps of the server's: threads, the list of them, and a hearth's chores. Not what's
// waiting to send, nor this device's own settings.
const FAMILIAR_KEPT = ["familiar:messages:", "familiar:conversations:", "familiar.hearth.items."];

const APPS = {
  agenda: {
    page:   () => "/agenda",
    marker: '<meta name="agenda-shell" content="ok">',
    caches: "agenda-",
    scope:  "/agenda",
    // Changes held only in this page would go with it.
    held:   () => !!window.AgendaMutationQueue?.inMemory() && window.AgendaMutationQueue.loadQueue().length > 0,
    clear:  () => {
      window.AgendaStore?.reset();
      forget((key) => key === "agendaPreferencesCache:v1");
    },
  },
  familiar: {
    page:   () => window.location.pathname + window.location.search,
    marker: '<meta name="familiar-shell" content="ok">',
    caches: "familiar-",
    scope:  "/",
    held:   () => false,
    clear:  () => forget((key) => (
      FAMILIAR_KEPT.some((prefix) => key.startsWith(prefix))
    )),
  },
};

// Past the service worker's kept copy, which knows this address only without it.
function busted(path) {
  const url = new URL(path, window.location.origin);
  url.searchParams.set("_bust", Date.now().toString(36));
  return url.toString();
}

// "ok", "signed_out" or "unreachable".
export async function serverHas(url, marker, fetchFn = fetch) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), WAIT_MS);
  try {
    const res = await fetchFn(url, {
      credentials: "same-origin",
      cache:       "no-store",
      headers:     { Accept: "text/html" },
      signal:      controller.signal,
    });
    if (res.status === 401 || (res.redirected && new URL(res.url).pathname === "/login")) return "signed_out";
    if (!res.ok) return "unreachable";
    return (await res.text()).includes(marker) ? "ok" : "unreachable";
  } catch (_) {
    return "unreachable";
  } finally {
    clearTimeout(timer);
  }
}

// Answers why it didn't reload, or nothing when it is.
export async function fullReload(name) {
  const app = APPS[name];
  if (app.held()) return "held";

  const page = app.page();
  const answer = await serverHas(busted(page), app.marker);
  if (answer !== "ok") return answer;

  try {
    const kept = await window.caches.keys();
    await Promise.all(kept.filter((key) => key.startsWith(app.caches)).map((key) => window.caches.delete(key)));
    const registration = await navigator.serviceWorker?.getRegistration(app.scope);
    // A slow check for a newer worker finishes on the next page.
    await Promise.race([registration?.update(), new Promise((resolve) => setTimeout(resolve, 3000))]);
  } catch (_) { /* no worker, so no kept pages */ }
  app.clear();
  window.location.replace(name === "familiar" ? busted(page) : page);
  return null;
}

const WHY = {
  held:        "A change is still waiting to save. Try again once it has.",
  unreachable: "Couldn't reach the server, so nothing was reloaded",
};

async function press(button) {
  button.disabled = true;
  button.classList.add("is-loading");
  const why = await fullReload(button.dataset.fullReload);
  // On its way: the button stays as it is until the page is gone.
  if (!why) return;

  button.disabled = false;
  button.classList.remove("is-loading");
  if (why === "signed_out") {
    setSignedOut(true);
    signIn();
    return;
  }
  const note = button.closest("[data-full-reload-row]")?.querySelector("[data-full-reload-note]");
  if (note) note.textContent = WHY[why];
  else window.addFlashAlert?.(WHY[why]);
}

if (typeof document !== "undefined" && document.addEventListener) {
  document.addEventListener("click", (event) => {
    const button = event.target.closest?.("[data-full-reload]");
    if (button && !button.disabled) press(button);
  });
}

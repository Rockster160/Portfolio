// Whose calendar this device is holding.
//
// The cached calendar and the changes waiting to be sent live in storage, which outlasts being
// signed out. Every sync answer says who is signed in. When that's someone else, the cached
// calendar goes, and the first person's waiting changes stay behind under their id
// (mutation_queue.js shows and sends only the current person's) until they sign in again.

const USER_KEY   = "agenda:user:v1";
// Set by a page that saw nobody, or someone else, signed in: the cached calendar isn't drawn
// until a sync has said who this is.
const UNSURE_KEY = "agenda:user_unsure:v1";
const PREFS_KEY  = "agendaPreferencesCache:v1";
const CLIPBOARD_KEY = "agendaCalClipboard:v1";

function read(key) {
  try { return localStorage.getItem(key) || null; }
  catch (_) { return null; }
}

function write(key, value) {
  try {
    if (value == null) localStorage.removeItem(key);
    else localStorage.setItem(key, String(value));
  } catch (err) { console.error("[agenda account] not stored", err); }
}

let holder = read(USER_KEY);
let confirmed = false;

function current() { return holder; }
function isConfirmed() { return confirmed; }
function unsure() { return !confirmed && !!read(UNSURE_KEY); }

// Whether something kept with `userId` belongs to whoever this page is showing. What was kept
// before ids were has none.
function owns(userId) {
  return userId == null || holder == null || String(userId) === holder;
}

// Takes the id a sync answered with. True when it's someone other than who this device was
// holding, once everything of theirs is out of the way.
function become(userId) {
  if (userId == null) return false;
  const next = String(userId);
  confirmed = true;
  write(UNSURE_KEY, null);
  if (holder === next) return false;

  const changed = holder != null;
  if (changed) {
    window.AgendaMutationQueue?.setAside(holder);
    window.AgendaStore?.reset();
    write(PREFS_KEY, null);
    try { sessionStorage.removeItem(CLIPBOARD_KEY); }
    catch (_) { /* storage disabled */ }
  }
  holder = next;
  write(USER_KEY, next);
  return changed;
}

// Everything on the page, the calendars in its markup included, was the last person's.
async function startOver() {
  try {
    const kept = await caches.keys();
    await Promise.all(kept.filter((key) => key.startsWith("agenda-")).map((key) => caches.delete(key)));
    navigator.serviceWorker?.controller?.postMessage({ action: "refresh_shells" });
  } catch (_) { /* no worker, so no kept pages */ }
  window.location.reload();
}

// A page outside the Agenda always comes from the server, so its own word on who is signed in is
// current. The Agenda's pages can be copies kept from before.
function fromPage() {
  if (typeof document === "undefined" || !window.location) return undefined;
  if (/^\/(agenda|calendar)/.test(window.location.pathname)) return undefined;
  return document.querySelector('meta[name="signed-in-user"]')?.content;
}

const AgendaAccount = { current, isConfirmed, unsure, owns, become, startOver, fromPage, USER_KEY };

if (typeof module !== "undefined" && module.exports) module.exports = AgendaAccount;
if (typeof window !== "undefined" && typeof document !== "undefined") {
  window.AgendaAccount = AgendaAccount;

  const seen = fromPage();
  if (holder && seen !== undefined && seen !== holder) write(UNSURE_KEY, "1");

  window.addEventListener("storage", (e) => {
    if (e.key === USER_KEY && holder && e.newValue && e.newValue !== holder) window.location.reload();
  });
  // Someone else can sign in from another tab only while this one is out of sight.
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "hidden") confirmed = false;
  });
}

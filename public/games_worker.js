// Game Tracker service worker. Offline-first shell cache for /games only -
// mutations never go through the SW; the page's localStorage queue
// (offline_queue.js) owns retries. Adapted from timers_worker.js.

const CACHE = "games-v9";

importScripts("/signed_out_worker.js");
const signedOut = SignedOutPages.using(CACHE, "/games/__signed_out");

// Only the two STATIC shells - /games/plays/:id is dynamic (live while
// active, read-only once finished) and must never be served stale from a
// cache; it just falls through to the network like any other page.
function isShellRequest(url) {
  if (url.origin !== location.origin) return false;
  if (url.search) return false;
  return url.pathname === "/games" || url.pathname === "/games/new";
}

function isPrecachableAsset(url) {
  if (url.origin !== location.origin) return false;
  if (url.search) return false;
  if (url.pathname.startsWith("/assets/")) return true;
  if (url.pathname.endsWith(".webmanifest")) return true;
  return false;
}

// Keeps a page if the server gives it, and notes it if nobody is signed in.
async function keepShell(cache, path) {
  try {
    const page = await fetch(path, {
      credentials: "same-origin",
      redirect:    "manual",
      cache:       "no-store",
      headers:     { Accept: "text/html" },
    });
    if (await signedOut.heard(page)) return;
    if (page.ok) await cache.put(path, page);
  } catch (e) { /* offline: the next visit keeps it */ }
}

self.addEventListener("install", (evt) => {
  evt.waitUntil(
    caches.open(CACHE).then((cache) => Promise.all(["/games", "/games/new"].map((path) => keepShell(cache, path)))),
  );
  self.skipWaiting();
});

self.addEventListener("activate", (evt) => {
  evt.waitUntil((async () => {
    const keys = await caches.keys();
    await Promise.all(
      keys.filter((k) => k.startsWith("games-") && k !== CACHE).map((k) => caches.delete(k)),
    );
    await self.clients.claim();
    await signedOut.reopenPages();
  })());
});

self.addEventListener("fetch", (evt) => {
  const req = evt.request;
  if (req.method !== "GET") return;

  const url = new URL(req.url);
  if (url.origin !== location.origin) return;

  if (isShellRequest(url)) {
    evt.respondWith(networkFirstShell(req, url));
    return;
  }

  if (isPrecachableAsset(url)) {
    evt.respondWith(cacheFirst(req));
  }
});

async function networkFirstShell(req, url) {
  const cache = await caches.open(CACHE);
  try {
    const fresh = await fetch(req, { cache: "no-store" });
    if (await signedOut.heard(fresh)) return SignedOutPages.signInPage(url);
    if (fresh && fresh.ok && !fresh.redirected) {
      cache.put(url.pathname, fresh.clone());
      return fresh;
    }
  } catch (e) { /* offline - fall through to cache */ }
  const cached = await cache.match(url.pathname);
  return cached || new Response("offline", { status: 503 });
}

async function cacheFirst(req) {
  const cache = await caches.open(CACHE);
  const cached = await cache.match(req);
  if (cached) return cached;

  const fresh = await fetch(req).catch(() => null);
  if (fresh && fresh.ok) cache.put(req, fresh.clone());
  return fresh || new Response("offline", { status: 503 });
}

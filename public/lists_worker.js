// Lists offline worker: lets /lists and /lists/<id> open with no signal.
//
//   * A lists page → the copy kept from its last visit straight away, while the
//     network fetches a fresh one for next time (stale-while-revalidate). With
//     no copy of that page, any kept lists page is served instead; the page's
//     own script then draws the asked-for list from the device's copy
//     (app/javascript/src/lists/shell.js).
//   * Built assets → cache-first. A page is only kept once every asset it
//     names is kept too, so a kept page never opens without its script.
//   * Everything else, every POST and every JSON request → the network, untouched.
//     The lists data lives in the page's own store, not here.
//
// The version in the registration URL (ListsHelper#lists_worker_path) moves
// with every asset build, which installs a new worker and drops the old copies.

const VERSION = new URL(self.location.href).searchParams.get("v") || "0";
const CACHE = "lists-" + VERSION;
const SHELL = /^\/lists(\/\d+)?$/;
const MARKER = '<meta name="lists-shell" content="ok">';

self.addEventListener("install", () => {
  self.skipWaiting();
});

self.addEventListener("activate", (event) => {
  event.waitUntil(
    caches
      .keys()
      .then((names) =>
        Promise.all(
          names
            .filter((name) => name.startsWith("lists-") && name !== CACHE)
            .map((name) => caches.delete(name)),
        ),
      )
      .then(() => self.clients.claim()),
  );
});

function shellPath(url) {
  if (url.origin !== self.location.origin) return null;
  if (url.search && url.search !== "?source=pwa") return null;
  const path = url.pathname.replace(/\/+$/, "") || "/";
  return SHELL.test(path) ? path : null;
}

function isAsset(url) {
  return url.origin === self.location.origin && url.pathname.startsWith("/assets/");
}

function assetUrls(html) {
  const found = new Set();
  const pattern = /(?:src|href)="(\/assets\/[^"]+)"/g;
  let match;
  while ((match = pattern.exec(html)) !== null) found.add(match[1]);
  return Array.from(found);
}

// Keeps a page only when it is really a lists page and every asset it names
// is kept as well.
async function keepShell(path, response) {
  if (!response || !response.ok || response.redirected) return;
  const html = await response.clone().text();
  if (html.indexOf(MARKER) === -1) return;

  const cache = await caches.open(CACHE);
  const assets = assetUrls(html);
  const results = await Promise.all(
    assets.map(async (asset) => {
      if (await cache.match(asset)) return true;
      try {
        const resp = await fetch(asset, { credentials: "same-origin" });
        if (!resp.ok) return false;
        await cache.put(asset, resp);
        return true;
      } catch (_e) {
        return false;
      }
    }),
  );
  if (results.every(Boolean)) await cache.put(path, response);
}

async function anyShell(cache) {
  const index = await cache.match("/lists");
  if (index) return index;
  const keys = await cache.keys();
  for (const request of keys) {
    const path = new URL(request.url).pathname;
    if (SHELL.test(path)) return cache.match(request);
  }
  return null;
}

async function serveShell(event, path) {
  const cache = await caches.open(CACHE);
  const kept = await cache.match(path);
  const network = fetch(event.request)
    .then(async (response) => {
      await keepShell(path, response.clone());
      return response;
    })
    .catch(() => null);

  if (kept) {
    event.waitUntil(network);
    return kept;
  }
  const fresh = await network;
  if (fresh) return fresh;
  return (await anyShell(cache)) || Response.error();
}

async function serveAsset(request) {
  const cache = await caches.open(CACHE);
  const kept = await cache.match(request);
  if (kept) return kept;

  const response = await fetch(request);
  if (response.ok) cache.put(request, response.clone());
  return response;
}

self.addEventListener("fetch", (event) => {
  const request = event.request;
  if (request.method !== "GET") return;

  const url = new URL(request.url);
  if (request.mode === "navigate") {
    const path = shellPath(url);
    if (path) event.respondWith(serveShell(event, path));
    return;
  }
  if (isAsset(url)) event.respondWith(serveAsset(request));
});

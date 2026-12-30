// Lists offline worker: lets /lists and /lists/<id> open with no signal.
//
//   * A lists page -> the copy kept from its last visit straight away, while the
//     network fetches a fresh one for next time (stale-while-revalidate). With
//     no copy of that page, any kept lists page is served instead; the page's
//     own script then draws the asked-for list from the device's copy
//     (app/javascript/src/lists/shell.js).
//   * Built assets -> cache-first. A page is only kept once every asset it
//     names is kept too, so a kept page never opens without its script.
//   * Everything else, every POST and every JSON request -> the network, untouched.
//     The lists data lives in the page's own store, not here.
//
// The version in the registration URL (ListsHelper#lists_worker_path) moves
// with every asset build, which installs a new worker. The new one carries the
// old one's kept pages across before the old cache goes, so a deploy never
// leaves a phone with nothing to open offline.

const VERSION = new URL(self.location.href).searchParams.get("v") || "0";
const CACHE = "lists-" + VERSION;
importScripts("/signed_out_worker.js");
const signedOut = SignedOutPages.using(CACHE, "/lists/__signed_out");
const SHELL = /^\/lists(\/\d+)?$/;
const MARKER = '<meta name="lists-shell" content="ok">';

self.addEventListener("install", (event) => {
  event.waitUntil(carryForward());
  self.skipWaiting();
});

// Copies every kept page, and the assets it names, out of the older caches into
// this version's, then asks the server for the index so the new build is kept
// too. The older copies stay usable until a fresh visit replaces them.
async function carryForward() {
  const cache = await caches.open(CACHE);
  for (const name of await caches.keys()) {
    if (!name.startsWith("lists-") || name === CACHE) continue;
    const old = await caches.open(name);
    for (const request of await old.keys()) {
      if (await cache.match(request)) continue;
      const response = await old.match(request);
      if (response) await cache.put(request, response);
    }
  }
  try {
    const index = await fetch("/lists", { credentials: "same-origin", redirect: "manual" });
    await signedOut.heard(index);
    await keepShell("/lists", index);
  } catch (_e) {}
  await pruneBundles(cache);
}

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
      .then(() => self.clients.claim())
      .then(() => signedOut.reopenPages()),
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
  if (!results.every(Boolean)) return;
  await cache.put(path, response);
  await pruneBundles(cache);
}

// Built bundles carry their digest in the name, so every build adds new ones
// and leaves the old behind. A JS or CSS bundle no kept page names is gone for
// good. Images and fonts stay: styles load those, and a page's markup doesn't
// list them.
async function pruneBundles(cache) {
  const named = new Set();
  const bundles = [];
  for (const request of await cache.keys()) {
    const url = new URL(request.url);
    if (SHELL.test(url.pathname)) {
      const response = await cache.match(request);
      if (response) assetUrls(await response.text()).forEach((asset) => named.add(asset));
    } else if (url.pathname.startsWith("/assets/") && /\.(js|css)$/.test(url.pathname)) {
      bundles.push({ request, path: url.pathname });
    }
  }
  await Promise.all(
    bundles.filter(({ path }) => !named.has(path)).map(({ request }) => cache.delete(request)),
  );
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

// How long a page with no kept copy waits on the server. A connection that hangs
// rather than failing - wifi with no internet, a server that never answers -
// otherwise leaves the screen blank for as long as the browser cares to wait.
const SHELL_WAIT_MS = 10000;

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

// Nothing kept and no server: a page that says so and keeps trying, rather than
// the browser's own error page.
const UNREACHABLE_HTML = `<!doctype html>
<html><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Reconnecting</title>
<style>
  body { margin: 0; min-height: 100vh; display: grid; place-items: center;
    font: 16px system-ui, sans-serif; color: #64748B; }
</style></head>
<body><p>Can't reach the server. Trying again…</p>
<script>
  const retry = () => { if (navigator.onLine !== false) location.reload(); };
  setInterval(retry, 5000);
  addEventListener("online", retry);
</script></body></html>`;

function unreachablePage() {
  return new Response(UNREACHABLE_HTML, {
    status:  503,
    headers: { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store" },
  });
}

// A server error (a proxy's 502 while the app is down) is no better than no
// answer, so a kept page stands in for it too.
async function serveShell(event, path) {
  const cache = await caches.open(CACHE);
  const kept = await cache.match(path);
  const network = fetch(event.request)
    .then(async (response) => {
      await signedOut.heard(response);
      await keepShell(path, response.clone());
      return response;
    })
    .catch(() => null);
  event.waitUntil(network);

  const instead = await signedOut.insteadOf(new URL(event.request.url), network);
  if (instead) return instead;
  if (kept) return kept;
  const fresh = await Promise.race([network, sleep(SHELL_WAIT_MS).then(() => null)]);
  if (await signedOut.heard(fresh)) return SignedOutPages.signInPage(new URL(event.request.url));
  if (fresh && fresh.status < 500) return fresh;
  return (await anyShell(cache)) || fresh || unreachablePage();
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

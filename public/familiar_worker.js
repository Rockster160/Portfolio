// Familiar service worker.
//
// Strategy (adapted from chores_worker.js):
//   * App shell HTML (the chat, the kiosk, each hearth) -> the kept copy at
//     once while a background fetch replaces it for next load. A reload's
//     navigation waits for the server's page instead, falling back on the kept
//     copy. Nothing kept -> the server's page, or a page that keeps trying.
//   * Static assets (built JS/CSS, manifest, icons) -> cache-first.
//   * POST /familiar/messages -> never served by SW. The page script has its
//     own localStorage outbound queue and retries on `online` / focus.
//   * Other GETs -> network-first, with the kept JSON standing in for a failed,
//     erroring or slow network.
//
// A kept shell is only ever replaced by a complete new one, and an update to
// this worker carries every kept copy across, so nothing a screen does online
// can leave it with nothing to open offline.
//
// Cache name is versioned, but the copies carry across when it moves (see
// carryForwardOldCaches), so moving it isn't needed to ship a new shell.

const CACHE = "familiar-v26";
const isShellCache = (key) => key.startsWith("familiar-");

// Every page that is a Familiar shell in its own right. `/kiosk` is the wall
// tablet: the same controller and the same markup, so it carries the shell
// marker too, but a distinct URL — which is what lets it be installed to a
// home screen separately and cached so it boots through a dropped connection.
// `/hearth` is the chore hearth on the same terms.
//
// These are the ones PREWARMED, so they have to be literal paths. A hearth is
// reached as `/hearth/<conversation id>`, which is a family rather than a path
// and can't be fetched ahead of time — see shellPathFor, which recognises one
// so it caches itself the first time it is opened. That is when a tablet is
// being set up, which is exactly when it is online.
//
// `/hearth` with no id is NOT here: it is the hearth INDEX page, a normal server
// page with no SPA shell marker, not the app shell. Treating it as a shell made
// every revalidation of it fail the marker check and flash "sync failed".
const SHELL_PATHS = ["/", "/kiosk"];

// A hearth addressed by thread. Anchored at both ends: `/hearthstone` is not a
// hearth, and neither is `/hearth/4/anything`.
const HEARTH_THREAD_RE = /^\/hearth\/\d+$/;

// Other wall screens kept the same way as a hearth: once opened, never
// prewarmed, since only the tablet that shows one needs it.
const OPENED_SHELL_PATHS = ["/kitchen"];

// Cheap structural validation: the real Familiar shell always carries
// `<meta name="familiar-shell" content="ok">` (rendered from show.html.erb).
// A 200 OK that isn't actually our shell — a wrong-controller render,
// an error page, an auth interstitial — won't have it. We refuse to
// write the response into cache when the marker is missing, preserving
// the previous (working) shell.
const SHELL_MARKER = '<meta name="familiar-shell" content="ok">';
function isValidShellBody(html) {
  return typeof html === "string" && html.indexOf(SHELL_MARKER) !== -1;
}

// Extract the deploy version stamped in every server-rendered shell:
//   <meta name="familiar-version" content="<COMMIT_SHA>">
// Two versions that DIFFER = a real deploy landed and this cached page
// is now outdated. Two versions that MATCH = server render is the same
// build, even if the surrounding HTML differs (bootstrap JSON, timestamps).
const VERSION_RE = /<meta\s+name=["']familiar-version["']\s+content=["']([^"']+)["']/i;
function extractShellVersion(html) {
  if (typeof html !== "string") return null;
  const m = html.match(VERSION_RE);
  return m ? m[1] : null;
}

// Same-origin, precachable assets: built bundles, our own icons/manifest.
// Anything else (cross-origin, API endpoints, opaque resources) is
// intentionally skipped.
function isPrecachableAssetURL(url) {
  if (url.origin !== location.origin) return false;
  if (url.pathname.startsWith("/assets/")) return true;
  if (url.pathname.startsWith("/byte_favicon/")) return true;
  if (url.pathname.endsWith(".webmanifest")) return true;
  return false;
}

// Every same-origin asset a shell's markup names, as absolute URLs.
function assetUrlsIn(shellHtml, baseUrl) {
  const urls = new Set();
  const re = /\b(?:src|href)=["']([^"']+)["']/g;
  let m;
  while ((m = re.exec(shellHtml)) !== null) {
    let u;
    try {
      u = new URL(m[1], baseUrl);
    } catch (e) {
      continue;
    }
    if (isPrecachableAssetURL(u)) urls.add(u.toString());
  }
  return urls;
}

// A slow tablet on a busy network drops the odd request, and one missing asset
// is enough to keep a shell from being kept. A few tries a moment apart cover
// that. A 4xx won't fix itself, so it isn't retried.
const ASSET_TRIES = 3;
const ASSET_RETRY_MS = 1500;
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

async function fetchAsset(u) {
  for (let attempt = 1; attempt <= ASSET_TRIES; attempt++) {
    try {
      const r = await fetch(u, { credentials: "same-origin", cache: "no-store" });
      if (r && r.ok) return r;
      if (r && r.status < 500) return null;
    } catch (e) {}
    if (attempt < ASSET_TRIES) await sleep(ASSET_RETRY_MS);
  }
  return null;
}

// Warms every asset a shell names into the cache. ATOMIC: true only if EVERY
// one is there. The caller keeps a shell only when this holds, so a kept shell
// never opens to a script that isn't there - a deploy racing a slow CDN or an
// asset that 404s would otherwise leave a black page on the next boot.
async function warmShellAssets(cache, shellHtml, baseUrl) {
  const results = await Promise.all(
    Array.from(assetUrlsIn(shellHtml, baseUrl)).map(async (u) => {
      try {
        if (await cache.match(u)) return true;
        const r = await fetchAsset(u);
        if (!r) return false;
        await cache.put(u, r);
        return true;
      } catch (e) {
        return false;
      }
    }),
  );
  return results.every(Boolean);
}

// Kept once the server sends this device to sign in, until a shell comes back again. A shell opens
// from its kept copy, so without it a signed-out Familiar would go on opening with nothing to say
// so and nothing it sends landing.
const SIGNED_OUT = "/__signed_out";

async function isSignedOut(cache) {
  return !!(await cache.match(SIGNED_OUT));
}

// Fetches one shell from the server and keeps it, with every asset it names.
// Answers the fresh page, or null when the server didn't give the real shell.
//
// The kept copy is only replaced once the new one is complete. A refresh that
// fails part way leaves the last working copy, and its assets, where they were,
// so a screen that took a deploy on a bad connection still opens offline on the
// build before.
async function refreshShell(path, requestUrl = path) {
  const cache = await caches.open(CACHE);
  try {
    // The version kept before, so a new deploy (shell_updated) can be told from
    // the same build fetched again (shell_synced). The bootstrap JSON differs on
    // every request, so the HTML itself can't say.
    const prior = await cache.match(path);
    const priorVersion = prior ? extractShellVersion(await prior.text()) : null;

    const r = await fetch(requestUrl, {
      credentials: "same-origin",
      redirect:    "manual",
      cache:       "no-store",
      headers:     { Accept: "text/html" },
    });
    if (r && (r.type === "opaqueredirect" || r.status === 401)) {
      await cache.put(SIGNED_OUT, new Response("1"));
      await broadcastToClients({ kind: "signed_out" });
    }
    if (!r || !r.ok || r.type === "opaqueredirect") throw new Error("not the shell");
    const html = await r.text();
    if (!isValidShellBody(html)) throw new Error("not the shell");
    const page = () => new Response(html, { status: r.status, headers: r.headers });
    await cache.delete(SIGNED_OUT);

    if (!(await warmShellAssets(cache, html, new URL(path, location.origin).toString()))) {
      await broadcastToClients({ kind: "shell_sync_failed", path });
      return page();
    }
    await cache.put(path, page());
    await pruneBundles(cache);

    const newVersion = extractShellVersion(html);
    if (priorVersion && newVersion && priorVersion !== newVersion) {
      await broadcastToClients({ kind: "shell_updated", path, version: newVersion });
    } else {
      await broadcastToClients({ kind: "shell_synced", path });
    }
    return page();
  } catch (e) {
    await broadcastToClients({ kind: "shell_sync_failed", path });
    return null;
  }
}

function isShellPathname(pathname) {
  return (
    SHELL_PATHS.includes(pathname) ||
    OPENED_SHELL_PATHS.includes(pathname) ||
    HEARTH_THREAD_RE.test(pathname)
  );
}

// The shells this device keeps: the prewarmed ones plus every hearth it has
// opened, which can only be known from the cache.
async function keptShellPaths() {
  const cache = await caches.open(CACHE);
  const kept = (await cache.keys())
    .map((req) => new URL(req.url))
    .filter((u) => !u.search && isShellPathname(u.pathname))
    .map((u) => u.pathname);
  return Array.from(new Set([...SHELL_PATHS, ...kept]));
}

// Background shell refresh - fired on install and on message-channel requests
// from the page script.
async function refreshAllShells() {
  await Promise.all((await keptShellPaths()).map((p) => refreshShell(p)));
}

// Built bundles carry their digest in the name, so every deploy adds new ones
// and leaves the old behind. A JS or CSS bundle that no kept shell names is
// gone for good. Images and fonts stay: pages load those from script and
// styles, which a shell's markup doesn't list.
async function pruneBundles(cache) {
  const named = new Set();
  const bundles = [];
  for (const req of await cache.keys()) {
    const u = new URL(req.url);
    if (!u.search && isShellPathname(u.pathname)) {
      const res = await cache.match(req);
      if (res) assetUrlsIn(await res.text(), u.toString()).forEach((a) => named.add(a));
    } else if (u.pathname.startsWith("/assets/") && /\.(js|css)$/.test(u.pathname)) {
      bundles.push(req);
    }
  }
  await Promise.all(bundles.filter((req) => !named.has(req.url)).map((req) => cache.delete(req)));
}

// A worker whose CACHE name moved starts with an empty cache, and activating it
// deletes the old ones. Everything kept there - every hearth this screen has
// opened, the data its pages fall back on - comes across first, so no update
// leaves a screen with nothing to open offline.
async function carryForwardOldCaches() {
  const cache = await caches.open(CACHE);
  for (const name of await caches.keys()) {
    if (name === CACHE || !isShellCache(name)) continue;
    const old = await caches.open(name);
    for (const req of await old.keys()) {
      if (await cache.match(req)) continue;
      const res = await old.match(req);
      if (res) await cache.put(req, res);
    }
  }
  await pruneBundles(cache);
}

// Hard verification the current cache is complete: every shell path AND
// every referenced asset must be present. Page script uses this before
// showing a "safe to reload" indicator.
async function verifyShellReady() {
  const cache = await caches.open(CACHE);
  for (const p of SHELL_PATHS) {
    const shellResp = await cache.match(p);
    if (!shellResp) return { ok: false, reason: `missing shell ${p}` };
    const html = await shellResp.clone().text();
    const re = /\b(?:src|href)=["']([^"']+)["']/g;
    let m;
    while ((m = re.exec(html)) !== null) {
      let u;
      try {
        u = new URL(m[1], new URL(p, location.origin));
      } catch (e) {
        continue;
      }
      if (!isPrecachableAssetURL(u)) continue;
      const hit = await cache.match(u.toString());
      if (!hit) return { ok: false, reason: `missing asset ${u.pathname}` };
    }
  }
  return { ok: true };
}

// Nothing cached and no server (mid-deploy, or the wifi dropped): rather than
// the browser's own error page, which a wall screen sits on until somebody
// reloads it, a page that says so and keeps trying until the server answers.
const UNREACHABLE_HTML = `<!doctype html>
<html><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="color-scheme" content="dark">
<title>Reconnecting</title>
<style>
  body { margin: 0; min-height: 100vh; display: grid; place-items: center;
    background: #0B1220; color: #94A3B8; font: 16px system-ui, sans-serif; }
</style></head>
<body><p>Can't reach the server. Trying again…</p>
<script>
  const retry = () => { if (navigator.onLine !== false) location.reload(); };
  setInterval(retry, 5000);
  addEventListener("online", retry);
</script></body></html>`;

function unreachablePage() {
  return new Response(UNREACHABLE_HTML, {
    status: 503,
    headers: { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store" },
  });
}

async function anyCachedShell() {
  const cache = await caches.open(CACHE);
  for (const p of SHELL_PATHS) {
    const hit = await cache.match(p);
    if (hit) return hit;
  }
  for (const p of SHELL_PATHS) {
    const old = await matchFromOldCaches(p);
    if (old) return old;
  }
  return null;
}

async function matchFromOldCaches(reqOrPath) {
  const keys = await caches.keys();
  for (const k of keys) {
    if (k === CACHE || !isShellCache(k)) continue;
    const c = await caches.open(k);
    const hit = await c.match(reqOrPath);
    if (hit) return hit;
  }
  return null;
}

async function broadcastToClients(payload) {
  const clients = await self.clients.matchAll({ includeUncontrolled: true });
  clients.forEach((c) => c.postMessage(payload));
}

// -------- Push notifications --------

self.addEventListener("push", (evt) => {
  let data = {};
  try {
    data = evt.data ? evt.data.json() : {};
  } catch (e) {
    return;
  }

  if (data.dismiss && data.tag) {
    evt.waitUntil(
      self.registration.getNotifications({ tag: data.tag }).then((notes) => {
        notes.forEach((n) => n.close());
      }),
    );
    return;
  }

  data.icon = data.icon || "/byte_favicon/byte-detail.png";
  data.badge = data.badge || "/byte_favicon/byte-detail.png";

  evt.waitUntil((async () => {
    // One foreground check, used for both decisions below.
    //
    // Broader match: no `type` filter (iOS standalone PWA sometimes
    // isn't matched as "window"), no `includeUncontrolled` gating
    // (installed PWA sessions can slip past the controller check on
    // the first push after install). `focused` covers the case where
    // iOS hasn't updated visibilityState yet during the push handoff.
    const clients = await self.clients.matchAll({ includeUncontrolled: true });
    const inForeground = clients.some((c) =>
      c.visibilityState === "visible" || c.focused === true
    );

    // The badge belongs to whichever side can actually see the thread.
    //
    // This used to run unconditionally, ahead of the foreground check, so a
    // push that correctly skipped its banner because the app was open still
    // stamped the icon — with a server count that includes the conversation
    // being read right then. The page can't undo it either: it repaints the
    // badge from the tracker for OTHER conversations, which by construction
    // knows nothing about the one on screen. So the number stuck, describing
    // messages the person was looking at.
    //
    // With the app open, the page owns the badge (paintAppBadge in unread.js);
    // closed, this is the only thing that can set it, which is the whole
    // reason the count rides on the push.
    const badgeCount = parseInt(data.data?.count || 0);

    if (!inForeground && navigator.setAppBadge) {
      if (badgeCount > 0) navigator.setAppBadge(badgeCount);
      else navigator.clearAppBadge();
    }

    // The read signal, and the other half of clearing a badge.
    //
    // `MessageNotifier.notify_read` sends this silently — no title, no body — when
    // the unread total falls to zero, so a phone in a pocket drops the number
    // for something already read at the desk. It unset the number and left the
    // notifications themselves in the tray, where iOS goes on counting them.
    //
    // Foreground is not a condition here. The page clears its own tray (see
    // `paintAppBadge`), but a device that is merely NOT THE ONE READING is
    // exactly the device this push exists for.
    if (badgeCount === 0 && !data.title && !data.body) {
      const shown = await self.registration.getNotifications();
      shown.forEach((n) => n.close());
    }

    // Anything that arrives here gets shown.
    //
    // This used to return early when the PWA was open, to avoid double-alerting
    // over the in-app WebSocket render. But a push handler that shows nothing
    // breaks the `userVisibleOnly` promise the subscription was created under,
    // and WebKit answers that by revoking the SUBSCRIPTION — not the push. So
    // the layer that existed to spare you a duplicate banner was quietly
    // costing you every notification after it.
    //
    // The decision belongs on the server, where it already lives: MessageNotifier
    // checks per-device presence and drops the subscriptions actually looking
    // at the thread (`absent_subs`), so a push arriving here means no screen of
    // yours was reading. Suppressing it a second time only makes the promise a
    // lie.
    if (data.title || data.body) {
      await self.registration.showNotification(data.title || "Familiar", data);
    }
  })());
});

self.addEventListener("notificationclick", (evt) => {
  evt.notification.close();
  const targetUrl = evt.notification.data?.url || "/";

  evt.waitUntil(
    (async () => {
      const all = await self.clients.matchAll({ type: "window", includeUncontrolled: true });
      for (const c of all) {
        if (c.url.includes("familiar") && "focus" in c) return c.focus();
      }
      if (self.clients.openWindow) await self.clients.openWindow(targetUrl);
    })(),
  );
});

// -------- Message channel (coordination with page script) --------

self.addEventListener("message", (evt) => {
  if (evt.data?.action === "refresh_shells") {
    evt.waitUntil(refreshAllShells());
  }
  if (evt.data?.action === "skip_waiting") {
    self.skipWaiting();
  }
  if (evt.data?.action === "get_version") {
    evt.waitUntil(broadcastToClients({ kind: "sw_version", cache: CACHE }));
  }
  if (evt.data?.action === "verify_ready") {
    const port = evt.ports?.[0];
    evt.waitUntil(
      (async () => {
        let result;
        try {
          result = await verifyShellReady();
          if (!result.ok) {
            await refreshAllShells();
            result = await verifyShellReady();
          }
        } catch (e) {
          result = { ok: false, reason: `verify threw: ${e?.message || e}` };
        }
        port?.postMessage(result);
      })(),
    );
  }
});

// -------- Lifecycle --------

self.addEventListener("install", (evt) => {
  evt.waitUntil(
    (async () => {
      await carryForwardOldCaches();
      await refreshAllShells();
    })(),
  );
  self.skipWaiting();
});

self.addEventListener("activate", (evt) => {
  evt.waitUntil(
    (async () => {
      const newCache = await caches.open(CACHE);
      let hasShell = false;
      for (const p of SHELL_PATHS) {
        if (await newCache.match(p)) { hasShell = true; break; }
      }
      if (hasShell) {
        const keys = await caches.keys();
        await Promise.all(
          keys.filter((k) => isShellCache(k) && k !== CACHE).map((k) => caches.delete(k)),
        );
      }
      await self.clients.claim();
      // A page already open from before can't tell it's signed out, so it's opened again, which
      // goes to sign in.
      if (await isSignedOut(newCache)) {
        const pages = await self.clients.matchAll({ type: "window" });
        await Promise.all(pages.map((page) => page.navigate(page.url).catch(() => null)));
      }
    })(),
  );
});

// -------- Fetch handler --------

// Params the page reads for itself once it's up, so the one cached shell serves
// them all. `conversation_id` is in the address whenever a thread is open (the
// page writes it there), so without it every reload of the chat went to the
// network, and a weak signal left a blank page in place of the offline copy.
const SHELL_PASSTHROUGH_PARAMS = new Set([
  "conversation_id",
  "source",
  "utm_source",
  "utm_medium",
  "utm_campaign",
]);

// The reload's cache-buster (hardReload in familiar/index.js). It names the same
// shell, but the navigation it arrives by wants the server's page.
const RELOAD_PARAM = "_bust";

// How long a page waits on the server before the worker answers without it. A
// connection that hangs rather than failing - wifi with no internet, a server
// that never answers - otherwise leaves the screen blank for as long as the
// browser cares to wait.
//   * a shell with no kept copy: then the page that keeps trying
//   * a reload's navigation, with a kept copy to fall back on
//   * data, with a kept answer to fall back on
const SHELL_WAIT_MS = 10000;
const DATA_WAIT_MS = 5000;

function within(promise, ms) {
  return Promise.race([promise, sleep(ms).then(() => null)]);
}

// The path a shell request is kept under, or null when the request isn't for
// a shell.
function shellPathFor(url) {
  if (!isShellPathname(url.pathname)) return null;
  for (const k of url.searchParams.keys()) {
    if (!SHELL_PASSTHROUGH_PARAMS.has(k) && k !== RELOAD_PARAM) return null;
  }
  return url.pathname;
}

// A shell opens from the kept copy at once while the server's is fetched for
// next time. A reload waits for the server's page instead, since taking a
// deploy is what it's for, and opens the kept copy only when that doesn't come.
// Nothing kept: the server's page, or a page that keeps trying.
//
// Never another shell in place of the one asked for: a hearth that opened as
// the chat would sit on the wall as the wrong page until somebody noticed.
async function serveShell(evt, url, path) {
  const cache = await caches.open(CACHE);
  const kept = (await cache.match(path)) || (await matchFromOldCaches(path));
  const fresh = refreshShell(path, url.toString());
  evt.waitUntil(fresh);

  // The server's own answer, which goes on to the sign-in page and back here after.
  if (evt.request.mode === "navigate" && (await isSignedOut(cache))) {
    const page = await within(fresh, SHELL_WAIT_MS);
    if (page) return page;
    if (await isSignedOut(cache)) {
      const answer = await within(fetch(evt.request).catch(() => null), SHELL_WAIT_MS);
      if (answer && answer.status < 500) return answer;
    }
  }
  if (kept && !url.searchParams.has(RELOAD_PARAM)) return kept;
  return (await within(fresh, SHELL_WAIT_MS)) || kept || unreachablePage();
}

// Everything else: the network's answer, keeping JSON so a page opened offline
// still has the last one. The kept answer stands in when the network fails,
// answers with a server error (a proxy's 502 while the app is down), or takes
// longer than DATA_WAIT_MS.
async function serveData(evt, req) {
  const cache = await caches.open(CACHE);
  const network = fetch(req)
    .then(async (res) => {
      if (res && res.ok && req.headers.get("Accept")?.includes("application/json")) {
        await cache.put(req, res.clone());
      }
      return res;
    })
    .catch(() => null);
  evt.waitUntil(network);

  const kept = await cache.match(req);
  const res = kept ? await within(network, DATA_WAIT_MS) : await network;
  if (res && res.status < 500) return res;
  if (kept) return kept;
  if (res) return res;
  if (req.mode === "navigate") {
    const anyShell = await anyCachedShell();
    if (anyShell) return anyShell;
  }
  return new Response("offline", { status: 503 });
}

function isStaticAsset(url) {
  return (
    url.pathname.startsWith("/assets/") ||
    url.pathname.startsWith("/byte_favicon/") ||
    url.pathname.endsWith(".webmanifest")
  );
}

self.addEventListener("fetch", (evt) => {
  const req = evt.request;
  if (req.method !== "GET") return;

  const url = new URL(req.url);
  if (url.origin !== location.origin) return;

  const shellPath = shellPathFor(url);
  if (shellPath) {
    // The reload's preflight (reload_preflight.js) asks whether the SERVER has
    // the shell, so it must never be answered from the kept copy.
    if (url.searchParams.has(RELOAD_PARAM) && req.mode !== "navigate") return;
    evt.respondWith(serveShell(evt, url, shellPath));
    return;
  }

  if (isStaticAsset(url)) {
    evt.respondWith(
      (async () => {
        const cache = await caches.open(CACHE);
        const hit = await cache.match(req);
        if (hit) return hit;
        const fallback = await matchFromOldCaches(req);
        const fresh = await fetch(req).catch(() => null);
        if (fresh && fresh.ok) {
          cache.put(req, fresh.clone());
          return fresh;
        }
        return fallback || fresh || new Response("offline", { status: 503 });
      })(),
    );
    return;
  }

  evt.respondWith(serveData(evt, req));
});

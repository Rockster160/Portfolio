// Drives the real familiar service worker's `push` and `fetch` handlers and
// prints what each did, as JSON for familiar_worker_spec.rb.
//
// familiar_worker.js is a classic worker script, so each case evaluates it in a
// fresh VM with a stubbed worker global rather than importing it: the handler
// under test is the one that ships, and no case can see another's state.
import { readFileSync } from "node:fs";
import { createContext, runInContext } from "node:vm";

const source = readFileSync(new URL("../../public/familiar_worker.js", import.meta.url), "utf8");

// Loads the worker into its own sandbox. `clients` are the open windows,
// `cache` answers `caches.open`, `network` stands in for `fetch`, and `acted`
// records what it did to the app-icon badge and the OS notification.
function loadWorker({ clients = [], cache = { match: async () => null, put: async () => {} }, network }) {
  const listeners = {};
  const acted = { badgeSet: null, badgeCleared: false, notified: null };
  const sandbox = {
    self: {
      addEventListener: (name, fn) => {
        listeners[name] = fn;
      },
      skipWaiting: () => {},
      clients: { matchAll: async () => clients },
      registration: {
        showNotification: async (title, data) => {
          acted.notified = { title, body: data?.body || null };
        },
        getNotifications: async () => [],
      },
    },
    navigator: {
      setAppBadge: (n) => {
        acted.badgeSet = n;
      },
      clearAppBadge: () => {
        acted.badgeCleared = true;
      },
    },
    location: { origin: "https://familiar.ardesian.com" },
    caches: { open: async () => cache, keys: async () => [] },
    fetch: network,
    clients: { claim: () => {} },
    Response,
    URL,
    console,
  };
  sandbox.globalThis = sandbox;
  createContext(sandbox);
  runInContext(source, sandbox);
  return { listeners, acted };
}

// One push against a given set of open windows.
async function push({ payload, clients }) {
  const { listeners, acted } = loadWorker({ clients, network: async () => ({ ok: false }) });
  const waits = [];
  listeners.push({ data: { json: () => payload }, waitUntil: (p) => waits.push(p) });
  await Promise.all(waits);
  return acted;
}

// One page load, giving up after `patience` ms if the worker never answers.
async function load({ request, cache, network, patience = 500 }) {
  const { listeners } = loadWorker({ cache, network });
  let answered = null;
  listeners.fetch({ request, respondWith: (p) => { answered = p; }, waitUntil: () => {} });
  let giveUp;
  const res = await Promise.race([
    answered,
    new Promise((resolve) => { giveUp = setTimeout(() => resolve(null), patience); }),
  ]);
  clearTimeout(giveUp);
  if (!res) return { answered: false };

  const body = await res.text();
  return {
    answered: true,
    status:   res.status,
    type:     res.headers.get("Content-Type"),
    body,
  };
}

const OPEN = [{ visibilityState: "visible", focused: true }];
const BACKGROUNDED = [{ visibilityState: "hidden", focused: false }];
const message = { title: "Kettle's done", body: "", data: { count: 6 } };

const shell = "<html><meta name=\"familiar-shell\" content=\"ok\"><body>cached shell</body></html>";
const shellCache = {
  match: async (key) => (key === "/" ? new Response(shell, { headers: { "Content-Type": "text/html" } }) : null),
  put: async () => {},
};

console.log(JSON.stringify({
  push: {
    app_open:          await push({ payload: message, clients: OPEN }),
    app_backgrounded:  await push({ payload: message, clients: BACKGROUNDED }),
    app_closed:        await push({ payload: message, clients: [] }),
    cleared_when_zero: await push({ payload: { title: "x", data: { count: 0 } }, clients: [] }),
    no_count:          await push({ payload: { title: "x" }, clients: [] }),
  },
  thread_offline: await load({
    request: {
      method:  "GET",
      url:     "https://familiar.ardesian.com/?conversation_id=12",
      mode:    "navigate",
      headers: new Headers(),
    },
    cache:   shellCache,
    network: () => new Promise(() => {}),
  }),
  hearth_unreachable: await load({
    request: { method: "GET", url: "https://familiar.ardesian.com/hearth/61" },
    network: async () => { throw new TypeError("Failed to fetch"); },
  }),
}));

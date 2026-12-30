// Enough of a browser to run a real service worker script through installs,
// page loads, deploys and outages, for the *_worker_runner.js files.
//
// Each worker is a classic script, so it's evaluated in a fresh VM with a
// stubbed worker global rather than imported: the handlers under test are the
// ones that ship. The cache storage and the network outlive a worker, the way a
// browser's do, so a test can install one worker over another and then go
// offline.
import { readFileSync } from "node:fs";
import { createContext, runInContext } from "node:vm";

export const ORIGIN = "https://familiar.ardesian.com";

const absolute = (input) => new URL(typeof input === "string" ? input : input.url, ORIGIN).toString();

class FakeCache {
  constructor() {
    this.entries = new Map();
  }

  async match(input) {
    const kept = this.entries.get(absolute(input));
    return kept ? new Response(kept.body, { status: kept.status, headers: kept.headers }) : undefined;
  }

  async put(input, response) {
    const body = await response.text();
    this.entries.set(absolute(input), {
      body,
      status:  response.status,
      headers: Array.from(response.headers.entries()),
    });
  }

  async keys() {
    return Array.from(this.entries.keys()).map((url) => ({ url }));
  }

  async delete(input) {
    return this.entries.delete(absolute(input));
  }

  // What's kept, by path, for a test to read.
  paths() {
    return Array.from(this.entries.keys()).map((url) => new URL(url).pathname).sort();
  }
}

export class FakeCacheStorage {
  constructor() {
    this.named = new Map();
  }

  async open(name) {
    if (!this.named.has(name)) this.named.set(name, new FakeCache());
    return this.named.get(name);
  }

  async keys() {
    return Array.from(this.named.keys());
  }

  async delete(name) {
    return this.named.delete(name);
  }
}

// The server as the worker reaches it through `fetch`. `mode` is the state of
// the connection: "online" answers from `pages` (path -> body, or a status for
// a broken one), "offline" fails the way a dropped connection does, "down" is a
// proxy answering 502 for an app that isn't running, and "hang" never answers.
export function fakeNetwork(pages = {}) {
  const network = {
    mode:     "online",
    pages,
    requests: [],
    fetch:    async (input) => {
      const url = new URL(absolute(input));
      network.requests.push(url.pathname + url.search);
      if (network.mode === "offline") throw new TypeError("Failed to fetch");
      if (network.mode === "hang") return new Promise(() => {});
      if (network.mode === "down") return new Response("<h1>502 Bad Gateway</h1>", { status: 502 });

      const page = network.pages[url.pathname];
      if (page === undefined) return new Response("not found", { status: 404 });
      if (typeof page === "number") return new Response("broken", { status: page });
      const type = url.pathname.endsWith(".json") ? "application/json" : "text/html";
      return new Response(page, { status: 200, headers: { "Content-Type": type } });
    },
  };
  return network;
}

// A page load or a fetch from a page. `navigate` is a typed address or a reload;
// anything else is a page's own request.
export function request(path, { navigate = false, json = false } = {}) {
  return {
    method:  "GET",
    url:     ORIGIN + path,
    mode:    navigate ? "navigate" : "cors",
    headers: new Headers(json ? { Accept: "application/json" } : {}),
  };
}

// Loads a worker script. `waits` shortens its named timing constants so a
// test about a hanging connection doesn't hang itself; each must exist. `text` is
// the script itself, for one the server draws rather than a file in public.
export function loadWorker(file, { caches, network, scriptUrl, text, clients = [], waits = {} }) {
  let source = text || readFileSync(new URL(`../../public/${file}`, import.meta.url), "utf8");
  for (const [name, ms] of Object.entries(waits)) {
    const pattern = new RegExp(`const ${name} = [0-9_]+;`);
    if (!pattern.test(source)) throw new Error(`${file} has no ${name}`);
    source = source.replace(pattern, `const ${name} = ${ms};`);
  }

  const listeners = {};
  const acted = { badgeSet: null, badgeCleared: false, notified: null, broadcasts: [] };
  acted.reopened = [];
  const windows = clients.map((c) => ({
    ...c,
    postMessage: (m) => acted.broadcasts.push(m),
    navigate:    async (url) => acted.reopened.push(url),
  }));
  const location = new URL(scriptUrl || `${ORIGIN}/${file}`);
  const sandbox = {
    self: {
      location,
      addEventListener: (name, fn) => {
        listeners[name] = fn;
      },
      skipWaiting: () => {},
      clients: { matchAll: async () => windows, claim: async () => {} },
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
    location,
    caches,
    fetch: network.fetch,
    Response,
    Headers,
    URL,
    setTimeout,
    clearTimeout,
    console,
  };
  sandbox.globalThis = sandbox;
  sandbox.importScripts = (path) => {
    runInContext(readFileSync(new URL(`../../public${path}`, import.meta.url), "utf8"), sandbox);
  };
  createContext(sandbox);
  runInContext(source, sandbox);

  const lifecycle = async (name) => {
    const waitsOn = [];
    await listeners[name]?.({ waitUntil: (p) => waitsOn.push(p) });
    await Promise.all(waitsOn);
  };

  return {
    listeners,
    acted,
    install:  () => lifecycle("install"),
    activate: () => lifecycle("activate"),

    // One request, giving up after `patience` ms if the worker never answers.
    // `handled` is false when the worker left it to the browser.
    async load(req, { patience = 1000 } = {}) {
      let answered = null;
      const background = [];
      listeners.fetch({
        request:     req,
        respondWith: (p) => {
          answered = p;
        },
        waitUntil: (p) => background.push(p),
      });
      if (!answered) return { handled: false };

      let giveUp;
      const res = await Promise.race([
        answered,
        new Promise((resolve) => {
          giveUp = setTimeout(() => resolve(null), patience);
        }),
      ]);
      clearTimeout(giveUp);
      // Lets a stale-while-revalidate refresh finish before the next step.
      await Promise.race([Promise.all(background), new Promise((r) => setTimeout(r, patience))]);
      if (!res) return { handled: true, answered: false };

      return {
        handled:  true,
        answered: true,
        status:   res.status,
        type:     res.headers.get("Content-Type"),
        body:     await res.text(),
      };
    },
  };
}

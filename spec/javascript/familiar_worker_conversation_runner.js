// Drives the real familiar service worker's `fetch` handler for the chat with a
// thread in its address while the network never answers, and reports what it
// answered, as JSON for familiar_worker_conversation_spec.rb.
import { readFileSync } from "node:fs";
import { createContext, runInContext } from "node:vm";

const source = readFileSync(new URL("../../public/familiar_worker.js", import.meta.url), "utf8");
const listeners = {};
const shell = "<html><meta name=\"familiar-shell\" content=\"ok\"><body>cached shell</body></html>";
const cache = {
  match: async (key) => (key === "/" ? new Response(shell, { headers: { "Content-Type": "text/html" } }) : null),
  put: async () => {},
};
const sandbox = {
  self: {
    addEventListener: (name, fn) => {
      listeners[name] = fn;
    },
    skipWaiting: () => {},
    clients: { matchAll: async () => [] },
    registration: {},
  },
  navigator: {},
  location: { origin: "https://familiar.ardesian.com" },
  caches: { open: async () => cache, keys: async () => [] },
  fetch: () => new Promise(() => {}),
  clients: { claim: () => {} },
  Response,
  URL,
  console,
};
sandbox.globalThis = sandbox;
createContext(sandbox);
runInContext(source, sandbox);

let answered = null;
listeners.fetch({
  request: { method: "GET", url: "https://familiar.ardesian.com/?conversation_id=12", mode: "navigate", headers: new Headers() },
  respondWith: (p) => {
    answered = p;
  },
  waitUntil: () => {},
});
const res = await Promise.race([
  answered,
  new Promise((resolve) => setTimeout(() => resolve(null), 500)),
]);
process.stdout.write(JSON.stringify({ answered: !!res, body: res ? await res.text() : null }));

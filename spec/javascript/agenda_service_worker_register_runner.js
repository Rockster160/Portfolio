// Loads the agenda page's service worker registration with a worker whose
// update check fails, as it does when the network drops or a deploy is mid-swap,
// and prints any rejection nobody caught, as JSON for
// agenda_service_worker_register_spec.rb.
const unhandled = [];
process.on("unhandledRejection", (reason) => unhandled.push(String(reason?.message || reason)));

const listeners = {};
let updates = 0;
const registration = {
  update: () => {
    updates += 1;
    return Promise.reject(new TypeError("Script https://ardesian.com/agenda_sw.js load failed"));
  },
};

Object.defineProperty(globalThis, "navigator", {
  value:        {
    serviceWorker: {
      controller:       null,
      addEventListener: () => {},
      register:         () => Promise.resolve(registration),
    },
  },
  configurable: true,
  writable:     true,
});
globalThis.document = { querySelectorAll: () => [] };
globalThis.window = {
  location:         { pathname: "/agenda" },
  localStorage:     null,
  addEventListener: (name, fn) => {
    listeners[name] = fn;
  },
};

await import("../../app/javascript/src/agenda/service_worker_register.js");
listeners.load?.();
await new Promise((resolve) => setTimeout(resolve, 20));

console.log(JSON.stringify({ updates, unhandled }));

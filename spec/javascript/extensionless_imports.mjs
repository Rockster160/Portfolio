// The app's modules are written for esbuild, which resolves `./chore_search` to
// `./chore_search.js` (or a folder's index.js). Node's own ESM resolver does not,
// so a runner importing a real module dies on the first extensionless import in
// its chain. Loaded with `node --import` by spec/support/js_runner.rb.
//
// The two modules that open a socket the moment they are imported - the
// ActionCable consumer and the dashboard Monitor on top of it - are swapped for
// ones that subscribe to nothing: no runner has a server, a window or a head.
import { register } from "node:module";
import { isMainThread } from "node:worker_threads";

const SILENT_CONSUMER = `data:text/javascript,${encodeURIComponent(`
  export default {
    connection: { reopen() {} },
    subscriptions: { create: () => ({ perform() {}, unsubscribe() {} }) },
  };
`)}`;

const SILENT_MONITOR = `data:text/javascript,${encodeURIComponent(`
  export class Monitor {
    static subscribe() { return { send() {}, resync() {} }; }
    static notifyCells() {}
  }
`)}`;

export async function resolve(specifier, context, next) {
  if (/channels\/consumer(\.js)?$/.test(specifier)) return { url: SILENT_CONSUMER, shortCircuit: true };
  if (/dashboard\/cells\/monitor(\.js)?$/.test(specifier)) return { url: SILENT_MONITOR, shortCircuit: true };

  try {
    return await next(specifier, context);
  } catch (error) {
    if (error.code !== "ERR_MODULE_NOT_FOUND" || !/^\.{1,2}\//.test(specifier)) throw error;

    try {
      return await next(`${specifier}.js`, context);
    } catch {
      return next(`${specifier}/index.js`, context);
    }
  }
}

if (isMainThread) register(import.meta.url);

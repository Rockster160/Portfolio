// What each worker that keeps pages does once the sign-in lapses, for signed_out_worker_spec.rb:
// the page loads a stuck phone makes, through the worker that ships.
import { FakeCacheStorage, ORIGIN, fakeNetwork, loadWorker, request } from "./worker_sandbox.js";

const APPS = {
  chores: { path: "/chores/today", shells: ["/chores", "/chores/today", "/chores/balance", "/chores/history"] },
  lists:  { path: "/lists", shells: ["/lists"], query: "?v=1" },
  timers: { path: "/timers", shells: ["/timers"] },
  games:  { path: "/games", shells: ["/games", "/games/new"] },
};

const open = (path) => request(path, { navigate: true });

async function lapse(name, { path, shells, query = "" }) {
  const pages = (body) => Object.fromEntries(
    shells.map((shell) => [shell, `<meta name="${name}-shell" content="ok"><p>${body}</p>`]),
  );
  const signedIn = (yes) => ({ "/signed_in": JSON.stringify({ signed_in: yes }) });
  const refusing = (yes) => ({ ...Object.fromEntries(shells.map((shell) => [shell, 401])), ...signedIn(yes) });

  const caches = new FakeCacheStorage();
  const network = fakeNetwork({ ...pages("kept"), ...signedIn(true) });
  const clients = [{ url: ORIGIN + path }];
  const load = () => loadWorker(`${name}_worker.js`, {
    caches, network, clients, scriptUrl: `${ORIGIN}/${name}_worker.js${query}`,
  });
  const worker = load();
  await worker.install();
  await worker.activate();
  const out = { fine_reopened: worker.acted.reopened.length };

  // Refused, but signed in: a page that's gone, say. Nothing to sign in for.
  network.pages = refusing(true);
  out.gone = (await worker.load(open(path))).body;

  network.pages = refusing(false);
  await worker.load(open(path));
  out.told = worker.acted.broadcasts.some((m) => m.kind === "signed_out");
  out.lapsed = (await worker.load(open(path))).body;

  // The next version of the worker takes over from a page too old to know what it's told.
  const next = load();
  await next.install();
  await next.activate();
  out.reopened = next.acted.reopened;

  network.mode = "offline";
  out.offline = (await next.load(open(path))).body;
  network.mode = "online";
  network.pages = { ...pages("back"), ...signedIn(true) };
  out.back = (await next.load(open(path))).body;
  return out;
}

const out = {};
for (const [name, app] of Object.entries(APPS)) out[name] = await lapse(name, app);
console.log(JSON.stringify(out));

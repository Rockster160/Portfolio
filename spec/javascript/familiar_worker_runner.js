// Drives the real familiar service worker through pushes, page loads, deploys
// and outages, and prints what each did, as JSON for familiar_worker_spec.rb.
import { FakeCacheStorage, fakeNetwork, loadWorker, request } from "./worker_sandbox.js";

const WAITS = { SHELL_WAIT_MS: 60, DATA_WAIT_MS: 60, ASSET_RETRY_MS: 1 };
const OPEN = [{ visibilityState: "visible", focused: true }];
const BACKGROUNDED = [{ visibilityState: "hidden", focused: false }];

const shell = (version, title) =>
  "<html><head><meta name=\"familiar-shell\" content=\"ok\">" +
  `<meta name="familiar-version" content="${version}">` +
  `<script src="/assets/application-${version}.js"></script></head><body>${title}</body></html>`;

function site(version) {
  return {
    "/":                                shell(version, "the chat"),
    "/kiosk":                           shell(version, "the kiosk"),
    "/hearth/61":                       shell(version, "the kitchen hearth"),
    "/kitchen":                         shell(version, "the kitchen tablet"),
    [`/assets/application-${version}.js`]: "// built",
    "/familiar/timers":                 "{\"timers\":[\"pasta\"]}",
  };
}

function worker(caches, network, clients = OPEN) {
  return loadWorker("familiar_worker.js", { caches, network, clients, waits: WAITS });
}

// A wall tablet that has opened its hearth once, on `version`.
async function hearthTablet(version) {
  const caches = new FakeCacheStorage();
  const network = fakeNetwork(site(version));
  const w = worker(caches, network);
  await w.install();
  await w.activate();
  await w.load(request("/hearth/61", { navigate: true }));
  return { caches, network, w };
}

const keptPaths = async (caches) => {
  const paths = [];
  for (const name of await caches.keys()) paths.push(...(await caches.open(name)).paths());
  return paths;
};

async function push({ payload, clients }) {
  const w = worker(new FakeCacheStorage(), fakeNetwork(), clients);
  const waits = [];
  w.listeners.push({ data: { json: () => payload }, waitUntil: (p) => waits.push(p) });
  await Promise.all(waits);
  return { badgeSet: w.acted.badgeSet, badgeCleared: w.acted.badgeCleared, notified: w.acted.notified };
}

const message = { title: "Kettle's done", body: "", data: { count: 6 } };
const out = {
  push: {
    app_open:          await push({ payload: message, clients: OPEN }),
    app_backgrounded:  await push({ payload: message, clients: BACKGROUNDED }),
    app_closed:        await push({ payload: message, clients: [] }),
    cleared_when_zero: await push({ payload: { title: "x", data: { count: 0 } }, clients: [] }),
    no_count:          await push({ payload: { title: "x" }, clients: [] }),
  },
};

// The chat keeps its thread in the address; a hanging connection still opens it.
{
  const caches = new FakeCacheStorage();
  const network = fakeNetwork(site("v1"));
  const w = worker(caches, network);
  await w.load(request("/", { navigate: true }));
  network.mode = "hang";
  out.thread_offline = await w.load(request("/?conversation_id=12", { navigate: true }), { patience: 30 });
}

// Nothing kept and no connection.
{
  const network = fakeNetwork(site("v1"));
  network.mode = "offline";
  out.hearth_unreachable = await worker(new FakeCacheStorage(), network).load(
    request("/hearth/61", { navigate: true }),
  );
}

// A deploy reload, then the internet goes.
{
  const { caches, network, w } = await hearthTablet("v1");
  network.pages = site("v2");
  out.deploy_reload = await w.load(request("/hearth/61?_bust=k1", { navigate: true }));
  network.mode = "offline";
  out.deploy_then_offline = await w.load(request("/hearth/61", { navigate: true }));
  out.deploy_kept = await keptPaths(caches);
}

// A deploy reload whose new script doesn't come through.
{
  const { caches, network, w } = await hearthTablet("v1");
  network.pages = { ...site("v2"), "/assets/application-v2.js": 500 };
  out.bad_reload = await w.load(request("/hearth/61?_bust=k2", { navigate: true }));
  network.mode = "offline";
  out.bad_reload_then_offline = await w.load(request("/hearth/61", { navigate: true }));
  out.bad_reload_kept = await keptPaths(caches);
}

// A deploy reload while the app is down behind the proxy.
{
  const { network, w } = await hearthTablet("v1");
  network.mode = "down";
  out.reload_server_down = await w.load(request("/hearth/61?_bust=k3", { navigate: true }));
}

// The reload's preflight asks whether the server has the page.
{
  const { w } = await hearthTablet("v1");
  out.preflight = await w.load(request("/hearth/61?_bust=k4"));
}

// A worker update while the tablet is offline, with the hearth kept by the old one.
{
  const caches = new FakeCacheStorage();
  const old = await caches.open("familiar-v1");
  await old.put("/", new Response(shell("v1", "the chat")));
  await old.put("/hearth/61", new Response(shell("v1", "the kitchen hearth")));
  await old.put("/assets/application-v1.js", new Response("// built"));
  const network = fakeNetwork(site("v1"));
  network.mode = "offline";
  const w = worker(caches, network);
  await w.install();
  await w.activate();
  out.update_caches = await caches.keys();
  out.update_then_offline = await w.load(request("/hearth/61", { navigate: true }));
}

// A hearth this screen never opened, on a screen that has opened the chat.
{
  const caches = new FakeCacheStorage();
  const network = fakeNetwork(site("v1"));
  const w = worker(caches, network);
  await w.load(request("/", { navigate: true }));
  network.mode = "offline";
  out.unopened_hearth = await w.load(request("/hearth/61", { navigate: true }));
}

// Nothing kept and a connection that never answers.
{
  const network = fakeNetwork(site("v1"));
  network.mode = "hang";
  out.hanging_unkept = await worker(new FakeCacheStorage(), network).load(
    request("/hearth/61", { navigate: true }),
    { patience: 500 },
  );
}

// A page's data, kept from the last good answer.
{
  const { network, w } = await hearthTablet("v1");
  const timers = () => request("/familiar/timers?hearth_id=61", { json: true });
  await w.load(timers());
  network.mode = "down";
  out.data_server_down = await w.load(timers());
  network.mode = "hang";
  out.data_hanging = await w.load(timers(), { patience: 500 });
}

// The kitchen tablet, opened once and then with the internet gone.
{
  const caches = new FakeCacheStorage();
  const network = fakeNetwork(site("v1"));
  const w = worker(caches, network);
  await w.install();
  await w.activate();
  out.kitchen_prewarmed = (await caches.open((await caches.keys())[0])).paths().includes("/kitchen");
  await w.load(request("/kitchen", { navigate: true }));
  network.mode = "offline";
  out.kitchen_offline = await w.load(request("/kitchen", { navigate: true }));
}

// The sign-in lapses with the chat kept, then comes back.
{
  const caches = new FakeCacheStorage();
  const network = fakeNetwork(site("v1"));
  const open = () => request("/", { navigate: true });
  const w = worker(caches, network, [{ url: "https://familiar.ardesian.com/" }]);
  await w.load(open());
  network.pages = { ...site("v1"), "/": 401 };
  out.lapsed_first = await w.load(open());
  out.lapsed_told = w.acted.broadcasts.some((m) => m.kind === "signed_out");
  out.lapsed_next = await w.load(open());
  await w.activate();
  out.lapsed_reopened = w.acted.reopened;
  network.mode = "offline";
  out.lapsed_offline = await w.load(open());
  network.mode = "online";
  network.pages = site("v2");
  out.signed_back_in = await w.load(open());
  network.mode = "offline";
  out.signed_back_in_offline = await w.load(open());
}

console.log(JSON.stringify(out));

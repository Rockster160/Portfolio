// Drives the real lists service worker through deploys and outages, and prints
// what each page load got, as JSON for lists_worker_spec.rb.
import { FakeCacheStorage, ORIGIN, fakeNetwork, loadWorker, request } from "./worker_sandbox.js";

const WAITS = { SHELL_WAIT_MS: 60 };

const page = (version, title) =>
  "<html><head><meta name=\"lists-shell\" content=\"ok\">" +
  `<script src="/assets/application-${version}.js"></script></head><body>${title}</body></html>`;

function site(version) {
  return {
    "/lists":                              page(version, `all lists ${version}`),
    "/lists/5":                            page(version, `groceries ${version}`),
    [`/assets/application-${version}.js`]: "// built",
  };
}

// Each build registers the worker under its own version (ListsHelper#lists_worker_path).
function worker(caches, network, version) {
  return loadWorker("lists_worker.js", {
    caches,
    network,
    scriptUrl: `${ORIGIN}/lists_worker.js?v=${version}`,
    waits:     WAITS,
  });
}

async function phoneOn(version, paths) {
  const caches = new FakeCacheStorage();
  const network = fakeNetwork(site(version));
  const w = worker(caches, network, version);
  await w.install();
  await w.activate();
  for (const path of paths) await w.load(request(path, { navigate: true }));
  return { caches, network, w };
}

const out = {};

// A deploy installs the next build's worker, then the phone goes offline.
{
  const { caches, network } = await phoneOn("v1", ["/lists", "/lists/5"]);
  network.pages = site("v2");
  const next = worker(caches, network, "v2");
  await next.install();
  await next.activate();
  network.mode = "offline";
  out.deploy_caches = await caches.keys();
  out.deploy_list = await next.load(request("/lists/5", { navigate: true }));
  out.deploy_index = await next.load(request("/lists", { navigate: true }));
  out.deploy_kept = (await caches.open("lists-v2")).paths();
}

// A list never opened on this phone, while the app is down behind the proxy.
{
  const { network, w } = await phoneOn("v1", ["/lists"]);
  network.mode = "down";
  out.unopened_server_down = await w.load(request("/lists/9", { navigate: true }));
}

// Nothing kept and a connection that never answers.
{
  const network = fakeNetwork(site("v1"));
  network.mode = "hang";
  out.hanging_unkept = await worker(new FakeCacheStorage(), network, "v1").load(
    request("/lists/5", { navigate: true }),
    { patience: 500 },
  );
}

console.log(JSON.stringify(out));

import { getPage, putPage, allPages, deletePage } from "./store";
import { flushSoon, migrateLegacy, mirror, pending, onChange } from "./changes_queue";
import { inHearthApp } from "../support/hearth_app";

// The lists pages as one app: moving between the index and a list happens in
// place, drawn first from the copy this device keeps (store.js), then brought
// current by the list's live connection. Nothing waits on the network to show
// a list, and with no signal the last copy shows with its age.
//
// Only the plain pages take part. A kiosk, a self-clearing list or a page with
// spell buttons sets its behavior in the query, so it stays a page of its own
// (ListsHelper#lists_shell?), with no `lists-shell` marker.
//
// The Lists app drives this page through `window.ListsShell`: `visit` when a
// widget or long-press item opens a list while the app is already up, and
// `resume` when the app comes back to the front.

const MAIN = "[data-shell-path]";
const LIST_PATH = /^\/lists\/(\d+)$/;
const INDEX_PATH = /^\/lists$/;
// The menu's lists plus this many from the top of the person's own order are
// kept current even before they're first opened.
const PREFETCH = 8;
const SYNC_THROTTLE_MS = 5000;

let enabled = false;
let syncedAt = null;
let live = "idle";
let lastSync = 0;
let ageTimer = null;
let indexRefresh = null;

function main() {
  return document.querySelector(MAIN);
}

function cleanPath(path) {
  return (path || "").replace(/\/+$/, "") || "/";
}

function isShellPath(path) {
  return LIST_PATH.test(path) || INDEX_PATH.test(path);
}

function listIdOf(el) {
  return el && el.classList.contains("list-container") ? el.dataset.listId : null;
}

function tellApp(name, args) {
  const bridge = window.webkit?.messageHandlers?.lists;
  if (!bridge) return;
  try {
    Promise.resolve(bridge.postMessage({ name: name, args: args || {} })).catch(() => {});
  } catch (_e) {
    // Not in the app, or the app is older than this message.
  }
}

function csrfToken() {
  return document.querySelector("meta[name=csrf-token]")?.getAttribute("content") || "";
}

function postJSON(url, body) {
  return fetch(url, {
    method: "POST",
    credentials: "same-origin",
    headers: {
      "Content-Type": "application/json",
      Accept: "application/json",
      "X-CSRF-Token": csrfToken(),
      "X-Requested-With": "XMLHttpRequest",
    },
    body: JSON.stringify(body),
  }).then((resp) => {
    if (!resp.ok) throw new Error("status " + resp.status);
    return resp.json();
  });
}

// The page as the server drew it: no rows still waiting to be sent, no marks
// for them, nothing half-typed, nothing jQuery UI hung on it.
function cleanHtml(el) {
  const copy = el.cloneNode(true);
  copy.querySelectorAll(".item-placeholder").forEach((row) => row.remove());
  copy.querySelectorAll(".item-pending").forEach((row) => row.classList.remove("item-pending"));
  copy.querySelectorAll(".important-list-items").forEach((box) => (box.innerHTML = ""));
  copy.querySelectorAll(".__root-top-anchor, .__root-bottom-anchor, .__after-section-anchor, .__section-top-anchor")
    .forEach((anchor) => anchor.remove());
  copy.querySelectorAll(".ui-sortable, .ui-sortable-handle").forEach((node) => {
    node.classList.remove("ui-sortable", "ui-sortable-handle");
  });
  copy.querySelectorAll("input.new-list-item, .lists input.filterable").forEach((input) => {
    input.setAttribute("value", "");
  });
  copy.querySelectorAll(".list-item-container.hidden").forEach((row) => row.classList.remove("hidden"));
  const status = copy.querySelector(".list-sync-status");
  if (status) {
    status.textContent = "";
    status.classList.add("quiet");
  }
  return copy.outerHTML;
}

function keep(el, version) {
  if (!enabled || !el) return Promise.resolve();
  const path = el.dataset.shellPath;
  if (!isShellPath(path)) return Promise.resolve();

  const listId = listIdOf(el);
  return putPage({
    path: path,
    html: cleanHtml(el),
    title: el.dataset.title || document.title,
    version: Number(version || el.dataset.listVersion || 0),
    synced_at: syncedAt || Date.now(),
    list_id: listId ? Number(listId) : null,
  });
}

function ago(at) {
  const seconds = Math.max(0, (Date.now() - at) / 1000);
  if (seconds < 60) return "just now";
  if (seconds < 3600) return Math.floor(seconds / 60) + "m ago";
  if (seconds < 86400) return Math.floor(seconds / 3600) + "h ago";
  return Math.floor(seconds / 86400) + "d ago";
}

function offline() {
  return live === "offline" || navigator.onLine === false;
}

// Quiet when the page is current. Otherwise one short line: syncing, or
// offline with how old the copy on screen is, and how many changes are still
// waiting to be sent.
function renderStatus() {
  const el = document.querySelector(".list-sync-status");
  if (!el) return;

  const listId = listIdOf(main());
  const waiting = listId ? pending(listId).length : pending().length;
  const parts = [];
  if (offline()) {
    parts.push(syncedAt ? "Offline · " + ago(syncedAt) : "Offline");
  } else if (live === "syncing") {
    parts.push("Syncing");
  }
  if (waiting > 0) parts.push(waiting + " waiting");

  el.textContent = parts.join(" · ");
  // A page kept offline may still carry "hidden", which would drop the line.
  el.classList.remove("hidden");
  el.classList.toggle("quiet", parts.length === 0);
  el.classList.toggle("offline", offline());

  clearInterval(ageTimer);
  if (offline() && syncedAt) {
    // Only while the age is on screen, so "2m ago" doesn't sit there for an hour.
    ageTimer = setInterval(renderStatus, 30 * 1000);
  }
}

function setLive(state) {
  live = state;
  renderStatus();
}

function setBodyAction(action) {
  const body = document.body;
  body.classList.remove("act-index", "act-show");
  body.classList.add("act-" + action);
}

function mount(el) {
  if (!el) return;
  const listId = listIdOf(el);

  if (el.dataset.title) document.title = el.dataset.title;
  if (listId) {
    setBodyAction("show");
    window.ListsPage?.mountList();
    setLive(window.ListsLive?.isConnected(listId) ? "live" : "syncing");
    window.ListsLive?.connect(listId);
    tellApp("opened", {
      list_id: Number(listId),
      name:    el.dataset.listName || el.dataset.title,
      path:    el.dataset.shellPath,
    });
  } else if (el.classList.contains("lists-index-container")) {
    setBodyAction("index");
    window.ListsLive?.disconnect();
    window.ListsPage?.mountIndex();
    renderStatus();
    tellApp("opened", { path: el.dataset.shellPath });
  }
}

function swap(html, path, push) {
  const current = main();
  const wrap = document.createElement("div");
  wrap.innerHTML = html.trim();
  // Anything else (a "no access" page, a sign-in page) is not drawn in place.
  const next = wrap.querySelector(MAIN);
  if (!current || !next) return null;

  current.replaceWith(next);
  if (push) {
    history.pushState({ lists: true }, "", path);
  } else {
    history.replaceState({ lists: true }, "", path);
  }
  window.scrollTo(0, 0);
  return next;
}

function missingPage(path) {
  return (
    '<div class="skinny-container" data-shell-path="' + path + '" data-title="Lists">' +
    '<div class="btn-container"><a href="/lists" class="btn">&larr; All Lists</a></div>' +
    '<div class="list-sync-status offline">Not saved offline</div>' +
    "</div>"
  );
}

function fetchFragment(path) {
  return fetch(path + "?shell=1", {
    credentials: "same-origin",
    headers: { Accept: "text/html", "X-Requested-With": "XMLHttpRequest" },
  }).then((resp) => {
    // A redirect (signed out, a list that isn't theirs) is a real page, not
    // something to draw in place.
    if (!resp.ok || resp.redirected) throw new Error("status " + resp.status);
    return resp.text();
  });
}

// `focus` puts the cursor in a list's new-item field once it's showing, for
// the app opening a list ready to type the next item.
export function visit(rawPath, opts) {
  const options = opts || {};
  const shown = show(rawPath, options);
  return options.focus ? shown.then(focusField) : shown;
}

function focusField() {
  document.querySelector(".new-list-item")?.focus();
}

function show(rawPath, options) {
  const path = cleanPath(rawPath);
  if (!enabled || !isShellPath(path)) {
    window.location.href = rawPath;
    return Promise.resolve();
  }

  const current = main();
  if (current && current.dataset.shellPath === path && !options.boot) {
    resume();
    return Promise.resolve();
  }

  const leaving = live === "live" && current ? keep(current) : Promise.resolve();
  const push = options.push !== false;

  return leaving
    .then(() => getPage(path))
    .then((record) => {
      if (record) {
        const el = swap(record.html, path, push);
        if (!el) {
          deletePage(path);
          window.location.href = path;
          return;
        }
        syncedAt = record.synced_at || null;
        live = "syncing";
        mount(el);
        if (INDEX_PATH.test(path)) refreshIndex();
        return;
      }

      setLive("syncing");
      return fetchFragment(path)
        .then((html) => {
          syncedAt = Date.now();
          const el = swap(html, path, push);
          if (!el) {
            window.location.href = path;
            return;
          }
          mount(el);
          keep(el);
          if (INDEX_PATH.test(path)) setLive("live");
        })
        .catch(() => {
          if (navigator.onLine !== false && !options.boot) {
            window.location.href = path;
            return;
          }
          live = "offline";
          syncedAt = null;
          mount(swap(missingPage(path), path, push));
          renderStatus();
        });
    });
}

// The index has no live connection; it's fetched again whenever it's shown,
// and swapped in only if nobody is searching or dragging it.
function refreshIndex() {
  if (indexRefresh) return indexRefresh;

  setLive("syncing");
  indexRefresh = fetchFragment("/lists")
    .then((html) => {
      const current = main();
      if (!current || current.dataset.shellPath !== "/lists") return;
      const search = current.querySelector(".lists input.filterable");
      if ((search && search.value) || window.__listDragging) return;

      const el = swap(html, "/lists", false);
      if (!el) return setLive("offline");
      syncedAt = Date.now();
      mount(el);
      keep(el);
      setLive("live");
    })
    .catch(() => setLive("offline"))
    .finally(() => {
      indexRefresh = null;
    });
  return indexRefresh;
}

// Brings every copy this device holds up to date in one request, and fetches
// the lists most likely to be opened next, so switching to one is already
// current. Copies of lists the person can no longer see are dropped.
export function sync(force) {
  if (!enabled) return Promise.resolve();
  if (!force && Date.now() - lastSync < SYNC_THROTTLE_MS) return Promise.resolve();
  lastSync = Date.now();

  let held = {};
  let records = [];
  return allPages()
    .then((rows) => {
      records = rows || [];
      records.forEach((row) => {
        if (row.list_id) held[row.list_id] = row.version || 0;
      });
      return postJSON("/lists/sync", { held: held });
    })
    .then((json) => {
      keepPages(json.pages);
      const visible = new Set((json.lists || []).map((summary) => summary.id));
      records.forEach((row) => {
        if (row.list_id && !visible.has(row.list_id)) deletePage(row.path);
      });

      const menu = (json.lists || [])
        .filter((summary) => summary.menu_position !== null && summary.menu_position !== undefined)
        .map((summary) => summary.id);
      const top = (json.lists || []).slice(0, PREFETCH).map((summary) => summary.id);
      const want = Array.from(new Set(menu.concat(top))).filter((id) => !(id in held));
      if (want.length === 0) return null;
      return postJSON("/lists/sync", { held: held, want: want }).then((more) => keepPages(more.pages));
    })
    .catch(() => {
      // No signal: the copies stay as they are until the next try.
    });
}

function keepPages(pages) {
  const openId = listIdOf(main());
  const now = Date.now();
  Object.keys(pages || {}).forEach((id) => {
    // The open list is kept from its own live snapshots, which are newer.
    if (String(id) === String(openId) && live === "live") return;
    const page = pages[id];
    putPage({
      path: "/lists/" + id,
      html: page.html,
      title: page.title,
      version: page.version,
      synced_at: now,
      list_id: Number(id),
    });
  });
}

export function resume() {
  flushSoon();
  mirror();
  sync();
  const el = main();
  if (el && el.dataset.shellPath === "/lists") refreshIndex();
  renderStatus();
}

// Inside the Hearth app the app keeps the offline copy itself.
function registerWorker() {
  const url = document.querySelector('meta[name="lists-worker"]')?.getAttribute("content");
  if (!url || !("serviceWorker" in navigator) || inHearthApp()) return;
  navigator.serviceWorker.register(url, { scope: "/lists", updateViaCache: "none" }).catch(() => {});
}

function onLinkClick(evt) {
  if (!enabled || evt.defaultPrevented || evt.button !== 0) return;
  if (evt.metaKey || evt.ctrlKey || evt.shiftKey || evt.altKey) return;

  const link = evt.target.closest("a[href]");
  if (!link || (link.target && link.target !== "_self") || link.hasAttribute("download")) return;
  if (link.hasAttribute("data-method") || link.hasAttribute("data-remote")) return;

  const url = new URL(link.getAttribute("href"), window.location.href);
  if (url.origin !== window.location.origin || url.search || url.hash) return;
  const path = cleanPath(url.pathname);
  if (!isShellPath(path)) return;

  evt.preventDefault();
  visit(path, { push: true });
}

document.addEventListener("lists:live", (evt) => {
  const state = evt.detail?.state;
  if (state === "offline") setLive("offline");
  else if (state === "connecting" || state === "connected") setLive("syncing");
});

document.addEventListener("lists:snapshot", (evt) => {
  const el = main();
  if (!el || String(listIdOf(el)) !== String(evt.detail?.listId)) return;

  syncedAt = Date.now();
  if (evt.detail?.version) el.dataset.listVersion = evt.detail.version;
  keep(el, evt.detail?.version);
  window.ListsPage?.overlayQueue();
  setLive("live");
});

onChange(() => renderStatus());

window.addEventListener("online", () => resume());
window.addEventListener("offline", () => renderStatus());
document.addEventListener("visibilitychange", () => {
  if (document.visibilityState === "visible") resume();
});

function boot() {
  const el = main();
  if (!el) return;

  migrateLegacy();
  enabled = !!document.querySelector('meta[name="lists-shell"]');

  if (enabled) {
    registerWorker();
    document.addEventListener("click", onLinkClick);
    window.addEventListener("popstate", () => {
      const path = cleanPath(window.location.pathname);
      if (isShellPath(path)) visit(path, { push: false });
    });

    // With no signal the offline worker answers with whichever list page it
    // kept, which may not be the one asked for. Draw the right one from this
    // device's copy instead.
    const asked = cleanPath(window.location.pathname);
    if (isShellPath(asked) && el.dataset.shellPath !== asked) {
      visit(asked, { push: false, boot: true });
      flushSoon();
      mirror();
      sync(true);
      return;
    }
    history.replaceState({ lists: true }, "", window.location.href);
  }

  // A page the server drew may still have come from the offline worker's
  // copy, so it counts as current only once the list's own snapshot arrives.
  // In the app, a list opens ready to type: the app lets this focus bring up
  // the keyboard, which `autofocus` alone may not.
  if (window.ListsNative && listIdOf(el)) focusField();

  getPage(el.dataset.shellPath).then((record) => {
    syncedAt = record?.synced_at || null;
    mount(el);
    if (enabled && INDEX_PATH.test(el.dataset.shellPath)) refreshIndex();
  });

  flushSoon();
  mirror();
  sync(true);
}

window.ListsShell = { visit, resume, sync, focus: focusField };

// jQuery's ready, not DOMContentLoaded: list.js sets up the page in its own
// ready handler, which has to have run first.
$(boot);

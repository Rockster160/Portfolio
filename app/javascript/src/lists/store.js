// The copy of each lists page this device keeps, so a list opens from the
// phone before the server has answered, and with no signal at all.
//
// One record per page path: { path, html, title, version, synced_at, list_id }.
// `html` is the page's container as the server last drew it, never with
// changes still waiting to be sent laid over it; those come from the queue and
// are laid on again whenever a copy is drawn.
//
// IndexedDB, because a few hundred lists outgrow localStorage. A browser
// without it (or one refusing it in a private window) falls back to
// localStorage, and failing that keeps nothing, which only costs the speed.

const DB_NAME = "lists-shell";
const STORE = "pages";
const FALLBACK_PREFIX = "lists.page.";

let dbPromise = null;

function openDb() {
  if (dbPromise) return dbPromise;

  dbPromise = new Promise((resolve) => {
    if (!window.indexedDB) return resolve(null);

    let request;
    try {
      request = window.indexedDB.open(DB_NAME, 1);
    } catch (_e) {
      return resolve(null);
    }
    request.onupgradeneeded = () => {
      request.result.createObjectStore(STORE, { keyPath: "path" });
    };
    request.onsuccess = () => resolve(request.result);
    request.onerror = () => resolve(null);
    request.onblocked = () => resolve(null);
  });
  return dbPromise;
}

function run(mode, work) {
  return openDb().then((db) => {
    if (!db) return null;

    return new Promise((resolve) => {
      let tx;
      try {
        tx = db.transaction(STORE, mode);
      } catch (_e) {
        return resolve(null);
      }
      const request = work(tx.objectStore(STORE));
      tx.oncomplete = () => resolve(request ? request.result : null);
      tx.onerror = () => resolve(null);
      tx.onabort = () => resolve(null);
    });
  });
}

function fallbackGet(path) {
  try {
    return JSON.parse(localStorage.getItem(FALLBACK_PREFIX + path));
  } catch (_e) {
    return null;
  }
}

function fallbackPut(record) {
  try {
    localStorage.setItem(FALLBACK_PREFIX + record.path, JSON.stringify(record));
  } catch (_e) {
    // Full or refused: the page still works, it just isn't kept.
  }
}

function fallbackAll() {
  const out = [];
  for (let i = 0; i < localStorage.length; i++) {
    const key = localStorage.key(i);
    if (!key || !key.startsWith(FALLBACK_PREFIX)) continue;
    const record = fallbackGet(key.slice(FALLBACK_PREFIX.length));
    if (record) out.push(record);
  }
  return out;
}

export function getPage(path) {
  return openDb().then((db) => {
    if (!db) return fallbackGet(path);
    return run("readonly", (store) => store.get(path));
  });
}

export function putPage(record) {
  if (!record || !record.path || typeof record.html !== "string") {
    return Promise.resolve(null);
  }
  return openDb().then((db) => {
    if (!db) return fallbackPut(record);
    return run("readwrite", (store) => store.put(record));
  });
}

export function allPages() {
  return openDb().then((db) => {
    if (!db) return fallbackAll();
    return run("readonly", (store) => store.getAll()).then((rows) => rows || []);
  });
}

export function deletePage(path) {
  return openDb().then((db) => {
    if (!db) {
      localStorage.removeItem(FALLBACK_PREFIX + path);
      return null;
    }
    return run("readwrite", (store) => store.delete(path));
  });
}

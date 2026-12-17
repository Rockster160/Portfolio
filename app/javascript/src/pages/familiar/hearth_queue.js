// A hearth's presses, written down BEFORE they're sent, the way the Chores
// page's offline queue works: a tap is kept with the moment it happened, so a
// hearth with no connection still takes presses, a reload, a dead tab or a
// power cut doesn't lose them, and they go out in order once the server can be
// reached. Each entry carries what the press should look like (see
// chore_hearth.js#withQueued), so the screen shows it until the server answers.
//
// Kept through durableStorage(): inside the Hearth app every write is on disk
// before the press counts as made, so one made a second before the battery died
// is sent at the next boot.
//
// A press is sent until it lands. A 5xx (or being signed out) keeps it and tries
// again with a growing wait, and the rest still go out behind it. No connection
// at all stops the pass where it is, so the presses after it wait and land in
// the order they were pressed. Nothing expires: a press waits as long as the
// outage lasts.
//
// Every request carries `client_pressed_at`, the device's clock at the press
// (hearth_app.js#deviceClock), and `client_sent_clock`, the same as it goes
// out, so the server can place a press made on a clock it can't trust
// (HearthSync.pressed_at). Each also carries a `client_mutation_id`, so one
// replayed after its answer was lost happens once.
//
// A press the server turns down outright (the chore archived, nothing left to
// undo) stays in the queue marked failed, with the server's reason, until it is
// dismissed: it is never dropped without anyone seeing it.
import { deviceClock, durableStorage } from "../../support/hearth_app";

const RETRY_FIRST_MS = 2000;
const RETRY_MAX_MS = 60000;

function newId() {
  if (globalThis.crypto?.randomUUID) return `q-${globalThis.crypto.randomUUID()}`;
  return `q-${Date.now()}-${Math.random().toString(36).slice(2, 12)}`;
}

// `send(entry)` resolves to { ok: true, data } when the server took it,
// { ok: false, retry: true } to keep it for later, or { ok: false, reason } when
// the server refused it. A throw means the server couldn't be reached.
// `onDone(entry, data, landed)` runs for each one that's finished: landed with
// the server's answer, or refused with `landed` false. `onChange()` runs after
// anything about the queue moved. `clock()` stamps each press (deviceClock).
export function createHearthQueue({
  key,
  send,
  onDone = () => {},
  onChange = () => {},
  storage = durableStorage(),
  now = () => Date.now(),
  clock = deviceClock,
  online = () => globalThis.navigator?.onLine !== false,
  setTimer = (fn, ms) => setTimeout(fn, ms),
}) {
  // Storage can be missing or refuse writes (private mode); the queue still
  // works for the life of the page then.
  let memory = [];
  let running = null;
  let again = false;
  let retryTimer = null;
  let retryDelay = RETRY_FIRST_MS;
  let sending = null;

  function load() {
    if (!storage) return memory.slice();
    try {
      const list = JSON.parse(storage.getItem(key) || "[]");
      return Array.isArray(list) ? list : [];
    } catch (_) {
      return memory.slice();
    }
  }

  function save(list) {
    memory = list.slice();
    try {
      storage?.setItem(key, JSON.stringify(list));
    } catch (_) {}
  }

  function drop(qid) {
    save(load().filter((e) => e.qid !== qid));
  }

  function markFailed(qid, reason) {
    save(load().map((e) => (e.qid === qid ? { ...e, failed: true, loud: true, reason: reason || null } : e)));
  }

  // The requests as they go out, each saying when it went (see the top).
  function outgoing(entry) {
    const sent = clock();
    return {
      ...entry,
      requests: entry.requests.map((req) => ({ ...req, body: { ...(req.body || {}), client_sent_clock: sent } })),
    };
  }

  function markLoud(qid) {
    const list = load();
    let changed = false;
    list.forEach((e) => {
      if ((qid == null || e.qid === qid) && !e.loud) {
        e.loud = true;
        changed = true;
      }
    });
    if (changed) save(list);
  }

  function scheduleRetry() {
    if (retryTimer) return;
    retryTimer = setTimer(() => {
      retryTimer = null;
      flush();
    }, retryDelay);
    retryDelay = Math.min(retryDelay * 2, RETRY_MAX_MS);
  }

  async function flushOnce() {
    const snapshot = load().filter((e) => !e.failed);
    if (!snapshot.length) return;
    if (!online()) {
      markLoud(null);
      onChange();
      return;
    }

    let waiting = false;
    for (const entry of snapshot) {
      // Undone, or dropped elsewhere, since the snapshot was taken.
      if (!load().some((e) => e.qid === entry.qid)) continue;

      sending = entry.qid;
      onChange();
      let outcome;
      try {
        outcome = await send(outgoing(entry));
      } catch (_) {
        // Unreachable: this one and everything after it wait.
        sending = null;
        markLoud(entry.qid);
        onChange();
        scheduleRetry();
        return;
      }
      sending = null;

      if (outcome?.ok) {
        retryDelay = RETRY_FIRST_MS;
        drop(entry.qid);
        onDone(entry, outcome.data ?? null, true);
        continue;
      }
      if (!outcome?.retry) {
        markFailed(entry.qid, outcome?.reason);
        onDone(entry, null, false);
        continue;
      }

      // Kept for another go; the rest still go out.
      markLoud(entry.qid);
      waiting = true;
    }
    if (waiting) scheduleRetry();
    onChange();
  }

  // Single-flight: a press during a flush asks for one more pass after it, and
  // every caller's promise settles once the queue has had all of them.
  function flush() {
    if (running) {
      again = true;
      return running;
    }
    running = (async () => {
      try {
        do {
          again = false;
          await flushOnce();
        } while (again);
      } finally {
        running = null;
      }
    })();
    return running;
  }

  // Each request as it's written down: when it was pressed, and an id the server
  // dedupes on, unless the caller already gave it one.
  function stamped(requests, pressed, qid) {
    return (requests || []).map((req, i) => ({
      ...req,
      body: {
        client_mutation_id: requests.length > 1 ? `${qid}-${i}` : qid,
        ...(req.body || {}),
        client_pressed_at: pressed,
      },
    }));
  }

  return {
    // The presses still to be sent, which the screen shows as made.
    entries: () => load().filter((e) => !e.failed),
    // Everything kept, failed ones included, oldest first: what the queue badge
    // counts and lists.
    all: load,
    // Written down first, then sent. Resolves once it (and anything queued with
    // it) has been tried.
    enqueue(entry) {
      const qid = entry.qid || newId();
      const pressed = clock();
      const full = {
        ...entry,
        qid,
        queued_at: entry.queued_at || new Date(now()).toISOString(),
        pressed_clock: pressed,
        requests: stamped(entry.requests, pressed, qid),
        // Pressed with no connection: worth saying so from the start.
        loud: !!entry.loud || !online(),
      };
      save([...load(), full]);
      onChange();
      return flush();
    },
    // Taken back before it was sent (an undo of a press still waiting), or a
    // failed one dismissed. False when it's on its way right now and has to be
    // undone on the server.
    remove(qid) {
      if (sending === qid) return false;
      if (!load().some((e) => e.qid === qid)) return false;
      drop(qid);
      onChange();
      return true;
    },
    flush,
  };
}

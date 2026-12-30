// localStorage-backed mutation queue for ONE play at a time. Unlike Timers
// (many endpoints, arbitrary requests queued verbatim) every Games mutation
// lands in the same place - `POST /games/plays/:client_uuid/sync` - so
// what's queued here is the raw roll/score/void/play-patch, and flushing
// coalesces everything pending into one batch. A tap writes to the local
// store AND this queue synchronously, before any network call - that's what
// makes it survive a dead connection.
import { uuid } from "./util";

const QUEUE_KEY = "games:offline_queue:v1";
const STORE_KEY = "games:store:v1";
// A request that hangs would hold up everything queued behind it.
const SEND_TIMEOUT_MS = 15000;

function readQueue() {
  try {
    return JSON.parse(localStorage.getItem(QUEUE_KEY) || "[]");
  } catch (e) {
    return [];
  }
}

function writeQueue(q) {
  localStorage.setItem(QUEUE_KEY, JSON.stringify(q));
}

export function enqueue(entry) {
  const q = readQueue();
  q.push({ ...entry, id: uuid(), queued_at: Date.now() });
  writeQueue(q);
}

// Changes to one play the server hasn't confirmed yet.
export function pendingCount(playUuid) {
  return readQueue().filter((e) => e.play_client_uuid === playUuid).length;
}

// The rule changes this phone has made to a play and not yet synced, merged
// in the order they were made.
export function pendingSettings(playUuid) {
  return readQueue().filter((entry) => entry.kind === "play" && entry.play_client_uuid === playUuid)
    .reduce((settings, entry) => ({ ...settings, ...(entry.payload.settings || {}) }), {});
}

// Entries that have been waiting longer than a normal flush takes. Every
// tap is queued and synced ~half a second later, so counting ALL of them
// would flash a "to sync" badge after every single tap.
export function stuckCount(olderThanMs = 4000) {
  const cutoff = Date.now() - olderThanMs;
  return readQueue().filter((e) => (e.queued_at || 0) < cutoff).length;
}

// Batches every queued item under its play's client_uuid into one sync call
// per play. Starting and ending a play are real navigations/form posts (see
// games/new.html.erb, games/finish.html.erb) - only rolls, scores, voids,
// and in-play patches (turn index, player edits) ever land in this queue.
//
// One flush runs at a time, and it keeps going until the queue is empty or a
// send fails. A caller arriving mid-flush gets the same promise, so awaiting it
// covers what was queued while the earlier request was out.
let flushing = null;
export function flushQueue({ csrfToken }) {
  flushing = flushing || drain(csrfToken).finally(() => { flushing = null; });
  return flushing;
}

async function drain(csrfToken) {
  let flushed = 0;
  let batch = takeBatch();
  while (batch.length > 0) {
    const sent = await sendBatch(batch, csrfToken);
    // Read again rather than writing back what was read before the request:
    // taps made while it was out are in the queue now, and still unsent.
    writeQueue(readQueue().filter((entry) => !sent.has(entry.id)));
    flushed += sent.size;
    if (sent.size < batch.length) break;
    batch = takeBatch();
  }
  return { flushed, remaining: readQueue().length };
}

// Everything queued, each entry with the id it's removed by once sent.
function takeBatch() {
  const q = readQueue();
  if (q.every((entry) => entry.id)) return q;

  const identified = q.map((entry) => (entry.id ? entry : { ...entry, id: uuid() }));
  writeQueue(identified);
  return identified;
}

// A page signed out behind its back is refused for its old token before anything looks at who sent
// it. The same status means a change the server won't ever take.
async function isStaleToken(res) {
  if (res.status !== 422) return false;
  return (await res.json().catch(() => null))?.error === "stale_csrf";
}

// Resolves to the ids of the entries that are done with.
async function sendBatch(q, csrfToken) {
  const byPlay = new Map();
  q.forEach((entry) => {
    const bucket = byPlay.get(entry.play_client_uuid) || { play: null, rolls: [], scores: [], voids: [] };
    if (entry.kind === "play") bucket.play = { ...(bucket.play || {}), ...entry.payload };
    if (entry.kind === "roll") bucket.rolls.push(entry.payload);
    if (entry.kind === "score") bucket.scores.push(entry.payload);
    if (entry.kind === "void") bucket.voids.push(entry.payload);
    byPlay.set(entry.play_client_uuid, bucket);
  });

  const headers = { "Content-Type": "application/json", "Accept": "application/json", "X-CSRF-Token": csrfToken };
  const failedPlayUuids = new Set();
  for (const [playUuid, bucket] of byPlay) {
    try {
      const res = await fetch(`/games/plays/${playUuid}/sync`, {
        method: "POST", credentials: "same-origin", headers, signal: AbortSignal.timeout(SEND_TIMEOUT_MS),
        body: JSON.stringify({ play: bucket.play, rolls: bucket.rolls, scores: bucket.scores, voids: bucket.voids }),
      });
      const signedOut = res.redirected || res.status === 401 || res.status === 403 || (await isStaleToken(res));
      if (signedOut || res.status >= 500) failedPlayUuids.add(playUuid);
    } catch (e) {
      failedPlayUuids.add(playUuid);
    }
  }

  return new Set(q.filter((entry) => !failedPlayUuids.has(entry.play_client_uuid)).map((entry) => entry.id));
}

export function saveStoreSnapshot(store) {
  try {
    localStorage.setItem(STORE_KEY, JSON.stringify({ active_play: store.activePlay }));
  } catch (e) { /* quota - ignore */ }
}

export function loadStoreSnapshot() {
  try {
    return JSON.parse(localStorage.getItem(STORE_KEY) || "null");
  } catch (e) {
    return null;
  }
}

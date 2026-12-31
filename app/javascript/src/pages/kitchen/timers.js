// The kitchen's timers. Every one the kitchen starts is kept on the device,
// whoever it belongs to, so the tiles count down and ring with no server at all.
//
// A timer's `owner` is "device" for one that stays on this tablet, or a
// household member's id for one that's also theirs in the Familiar. For those,
// every tap goes through a queue (familiar/hearth_queue.js) written down before
// it's sent, with the moment it happened, so a tap made offline reaches the
// server once it can, as of when it was made. The queue keeps sending in order,
// so a tap on a timer whose start hasn't landed yet waits behind it; the
// server's id is filled in when the start lands.
import { createHearthQueue } from "../familiar/hearth_queue";
import { durableStorage, deviceClock, appInfo } from "../../support/hearth_app";
import { paused, resumed, withRemaining } from "./logic";

const TIMERS_KEY = "kitchen.timers";
const QUEUE_KEY = "kitchen.queue";
const IDS_KEY = "kitchen.timer_ids";
const DEVICE_KEY = "hearth.device_id";
// Server timers this tablet took from a Familiar and then stopped, so a board
// fetched before the stop landed doesn't bring them back.
const DISMISSED_KEY = "kitchen.adopt_dismissed";
const DISMISSED_KEEP = 50;

function newKey() {
  if (globalThis.crypto?.randomUUID) return `kt-${globalThis.crypto.randomUUID()}`;
  return `kt-${Date.now()}-${Math.random().toString(36).slice(2, 12)}`;
}

// This tablet, as the server knows it: the app's device name, or an id kept in
// this browser.
export function deviceId(storage) {
  const named = appInfo()?.device_name;
  if (named) return named;
  let id = storage.getItem(DEVICE_KEY);
  if (!id) {
    id = newKey().replace("kt-", "device-");
    storage.setItem(DEVICE_KEY, id);
  }
  return id;
}

function csrfToken() {
  return document.querySelector("meta[name='csrf-token']")?.content || "";
}

// A kept copy of the page carries the CSRF token it was rendered with, which
// the server has long forgotten by the time an offline press is sent.
async function freshCsrf() {
  try {
    const res = await fetch("/familiar/csrf", {
      credentials: "same-origin",
      headers:     { Accept: "application/json" },
    });
    if (!res.ok) return false;
    const token = (await res.json())?.token;
    if (!token) return false;
    document.querySelector("meta[name='csrf-token']")?.setAttribute("content", token);
    return true;
  } catch (_) {
    return false;
  }
}

export function createKitchenTimers({ timersUrl, me, onChange = () => {} }) {
  const storage = durableStorage();
  const device = deviceId(storage);
  let timers = load();
  // The server's id for each synced timer, by key, kept apart from the timers
  // themselves: a stop can be waiting on its start after the tile is gone.
  let ids = readIds();

  function readIds() {
    try {
      return JSON.parse(storage.getItem(IDS_KEY) || "{}") || {};
    } catch (_) {
      return {};
    }
  }

  function rememberId(key, id) {
    ids = { ...ids, [key]: id };
    storage.setItem(IDS_KEY, JSON.stringify(ids));
  }

  function forgetId(key) {
    if (!(key in ids)) return;
    const { [key]: _gone, ...rest } = ids;
    ids = rest;
    storage.setItem(IDS_KEY, JSON.stringify(ids));
  }

  function load() {
    try {
      const list = JSON.parse(storage.getItem(TIMERS_KEY) || "[]");
      return Array.isArray(list) ? list : [];
    } catch (_) {
      return [];
    }
  }

  function save() {
    storage.setItem(TIMERS_KEY, JSON.stringify(timers));
    onChange();
  }

  function find(key) {
    return timers.find((timer) => timer.key === key);
  }

  function replace(timer) {
    timers = timers.map((other) => (other.key === timer.key ? timer : other));
    save();
  }

  // ---- sending ------------------------------------------------------------

  // A request names its timer by key; the server's id is looked up as it goes,
  // since a tap can be queued before the start that creates it has landed.
  function urlFor(request) {
    if (!request.action) return request.url;
    const id = ids[request.key] || find(request.key)?.server_id;
    if (!id) return null;
    return request.action === "destroy" ? `${timersUrl}/${id}` : `${timersUrl}/${id}/${request.action}`;
  }

  async function sendOne(request, retried = false) {
    const url = urlFor(request);
    // Its start hasn't landed: wait behind it.
    if (!url) return { ok: false, retry: true };

    const res = await fetch(url, {
      method:      request.method,
      credentials: "same-origin",
      headers:     {
        "Accept":       "application/json",
        "Content-Type": "application/json",
        "X-CSRF-Token": csrfToken(),
      },
      body: request.body ? JSON.stringify(request.body) : undefined,
    });
    if (res.ok) return { ok: true, data: res.status === 204 ? null : await res.json().catch(() => null) };
    if (res.status === 422 && !retried && (await freshCsrf())) return sendOne(request, true);
    // Gone already: cancelled from a phone, say. Nothing left to do.
    if (res.status === 404 && request.method === "DELETE") return { ok: true, data: null };
    if (res.status >= 500 || [401, 403, 408, 429].includes(res.status)) return { ok: false, retry: true };
    const answer = await res.json().catch(() => null);
    return { ok: false, reason: answer?.error || answer?.errors?.join(", ") || `Refused (${res.status})` };
  }

  async function send(entry) {
    let data = null;
    for (const request of entry.requests) {
      const outcome = await sendOne(request);
      if (!outcome.ok) return outcome;
      data = outcome.data;
    }
    return { ok: true, data };
  }

  function onDone(entry, data, landed) {
    if (entry.kind === "start" && landed && data?.id) rememberId(entry.key, data.id);
    if (entry.kind === "destroy") forgetId(entry.key);
    const timer = find(entry.key);
    if (!timer) return;
    if (entry.kind === "start") {
      // Refused outright: it carries on as this tablet's own, and its other
      // taps have nothing to land on.
      if (!landed) {
        replace({ ...timer, owner: "device", server_id: null });
        queue.entries().filter((other) => other.key === timer.key && other.qid !== entry.qid).forEach(
          (other) => queue.remove(other.qid),
        );
        return;
      }
      if (data?.id) replace({ ...timer, server_id: data.id });
    }
  }

  const queue = createHearthQueue({ key: QUEUE_KEY, send, onDone, onChange, storage });

  // The queue stamps each request with when it was pressed and an id the
  // server dedupes on. The timer's own key and the press time as `at` are what
  // the timers API reads.
  function enqueue(kind, timer, requests) {
    const at = deviceClock().at;
    const bodies = requests.map((request) => ({
      ...request,
      body: { ...(request.body || {}), client_id: timer.key, at, device },
    }));
    queue.enqueue({ kind, key: timer.key, label: `${labelFor(kind)} ${timer.name}`, requests: bodies });
  }

  function labelFor(kind) {
    return {
      start:     "Start",
      pause:     "Pause",
      resume:    "Resume",
      remaining: "Change",
      destroy:   "Stop",
    }[kind] || kind;
  }

  const synced = (timer) => timer.owner !== "device";

  // Everything the queue holds, refused ones included: what the badge lists.
  const everything = () => (queue.all ? queue.all() : queue.entries());

  // ---- taps -----------------------------------------------------------------

  // `owner` is "device" or a household member's id. `from` is the pad circle
  // that started it, when that circle steps aside while it runs.
  function start({ name, seconds, temperature = null, owner = "device", from = null }) {
    const now = Date.now();
    const timer = {
      key:         newKey(),
      name,
      temperature,
      owner,
      from,
      server_id:   null,
      duration_ms: seconds * 1000,
      started_at:  new Date(now).toISOString(),
      end_at:      new Date(now + seconds * 1000).toISOString(),
      paused_at:   null,
    };
    timers = timers.concat([timer]);
    save();
    if (synced(timer)) {
      const body = { seconds, name, started_at: timer.started_at };
      if (temperature) body.temperature = temperature;
      if (String(owner) !== String(me)) body.for_user_id = owner;
      enqueue("start", timer, [{ method: "POST", url: timersUrl, body }]);
    }
    return timer;
  }

  function pause(key) {
    const timer = find(key);
    if (!timer) return;
    replace(paused(timer, Date.now()));
    if (synced(timer)) enqueue("pause", timer, [{ method: "POST", action: "pause", key }]);
  }

  function resume(key) {
    const timer = find(key);
    if (!timer) return;
    replace(resumed(timer, Date.now()));
    if (synced(timer)) enqueue("resume", timer, [{ method: "POST", action: "resume", key }]);
  }

  // Changes the time left, `ms` from now.
  function setRemaining(key, ms) {
    const timer = find(key);
    if (!timer) return;
    const changed = withRemaining(timer, ms, Date.now());
    replace(changed);
    if (!synced(timer)) return;
    const seconds = Math.round((changed.paused_at ? changed.paused_remaining_ms : ms) / 1000);
    enqueue("remaining", timer, [
      { method: "POST", action: "remaining", key, body: { seconds: Math.max(1, seconds) } },
    ]);
  }

  // Back to its full length, from now.
  function restart(key) {
    const timer = find(key);
    if (!timer) return;
    const running = resumed(timer, Date.now());
    replace({ ...running, end_at: new Date(Date.now() + timer.duration_ms).toISOString() });
    if (!synced(timer)) return;
    const requests = [];
    if (timer.paused_at) requests.push({ method: "POST", action: "resume", key });
    requests.push({
      method: "POST",
      action: "remaining",
      key,
      body:   { seconds: Math.round(timer.duration_ms / 1000) },
    });
    enqueue("remaining", timer, requests);
  }

  // Cancelled, or a ringing one acknowledged.
  function stop(key) {
    const timer = find(key);
    if (!timer) return;
    if (timer.adopted && timer.server_id) dismiss(timer.server_id);
    timers = timers.filter((other) => other.key !== key);
    save();
    if (!synced(timer)) return;
    // Never sent: taking the start back is the whole of it.
    const waiting = queue.entries().filter((entry) => entry.key === key);
    const start = waiting.find((entry) => entry.kind === "start");
    if (start && waiting.every((entry) => queue.remove(entry.qid))) return;
    enqueue("destroy", timer, [{ method: "DELETE", action: "destroy", key }]);
  }

  function dismissed() {
    try {
      const list = JSON.parse(storage.getItem(DISMISSED_KEY) || "[]");
      return Array.isArray(list) ? list : [];
    } catch (_) {
      return [];
    }
  }

  function dismiss(serverId) {
    const list = dismissed().filter((id) => id !== serverId).concat([serverId]);
    storage.setItem(DISMISSED_KEY, JSON.stringify(list.slice(-DISMISSED_KEEP)));
  }

  // Timers a Familiar started for the kitchen ("a pasta timer on the
  // kitchen"). Each one the tablet doesn't have yet joins as its owner's, as if
  // started here and already landed: nothing is sent, and its taps go to the
  // server's id like any other.
  function adopt(serverTimers) {
    const have = new Set(timers.map((timer) => timer.server_id).filter(Boolean).map(String));
    Object.values(ids).forEach((id) => have.add(String(id)));
    const gone = new Set(dismissed().map(String));
    const fresh = (serverTimers || []).filter((server) => {
      return server?.id != null && !have.has(String(server.id)) && !gone.has(String(server.id));
    });
    if (!fresh.length) return;
    fresh.forEach((server) => {
      const key = newKey();
      timers = timers.concat([{
        key,
        name:                server.name,
        temperature:         server.temperature || null,
        owner:               server.owner,
        server_id:           server.id,
        adopted:             true,
        duration_ms:         server.duration_ms,
        started_at:          server.started_at,
        end_at:              server.end_at,
        paused_at:           server.paused_at || null,
        paused_remaining_ms: server.paused_remaining_ms ?? null,
      }]);
      rememberId(key, server.id);
    });
    save();
  }

  // Takes a waiting tap off the queue by hand. Taking back a start keeps the
  // timer on this tablet, as its own, along with every tap waiting behind it.
  function forget(qid) {
    const entry = everything().find((other) => other.qid === qid);
    if (!entry || !queue.remove(qid)) return false;
    if (entry.kind !== "start") return true;
    const timer = find(entry.key);
    queue.entries().filter((other) => other.key === entry.key).forEach((other) => {
      queue.remove(other.qid);
    });
    if (timer) replace({ ...timer, owner: "device", server_id: null });
    return true;
  }

  // What the server says about the timers that are this person's own, so one
  // cancelled or changed from a phone follows here. Timers with taps still
  // waiting to go keep the tablet's version until those land.
  function reconcile(serverTimers) {
    const waiting = new Set(queue.entries().map((entry) => entry.key));
    const byId = new Map((serverTimers || []).map((timer) => [timer.id, timer]));
    let changed = false;
    timers = timers.flatMap((timer) => {
      if (!timer.server_id || waiting.has(timer.key) || String(timer.owner) !== String(me)) {
        return [timer];
      }
      const server = byId.get(timer.server_id);
      if (!server || server.archived_at || server.confirmed_at) {
        changed = true;
        return [];
      }
      const next = {
        ...timer,
        end_at:              server.end_at || timer.end_at,
        paused_at:           server.paused_at || null,
        paused_remaining_ms: server.paused_remaining_ms ?? null,
      };
      if (JSON.stringify(next) !== JSON.stringify(timer)) changed = true;
      return [next];
    });
    if (changed) save();
  }

  async function refresh() {
    if (!timers.some((timer) => timer.server_id && String(timer.owner) === String(me))) return;
    try {
      const res = await fetch(timersUrl, { credentials: "same-origin", headers: { Accept: "application/json" } });
      if (!res.ok) return;
      reconcile((await res.json())?.timers);
    } catch (_) {}
  }

  return {
    all:     () => timers.slice(),
    queue,
    waiting: everything,
    start,
    pause,
    resume,
    setRemaining,
    restart,
    stop,
    forget,
    refresh,
    reconcile,
    adopt,
    flush:   () => queue.flush(),
  };
}

// Familiar's countdown timer chips — the vertical stack pinned top-left under the
// nav. Server-authoritative: the Timer model fires via Sidekiq and broadcasts,
// so this is purely presentation + reconciliation. It:
//   * hydrates the live list on load / reconnect (GET /familiar/timers)
//   * applies :timers MonitorChannel broadcasts (create/pause/resume/fire/archive)
//   * ticks every 250ms to update the remaining-time readout off end_at
//   * tap a chip → pause/resume, or cancel if it's the one ringing; a
//     rotation that is still counting opens its answers instead (see
//     openRotationMenu). Its × → cancel.
//   * every tap is written to a durable queue (hearth_queue.js) before it is
//     sent, shown at once, and sent with the moment it happened - so a wall
//     screen with no connection still pauses, resumes and cancels, and the
//     server applies each tap as of when it was made.
//   * the list is kept on the device, so a screen opened offline still counts.
//   * the screen that started a timer acts for it when it ends: its Home
//     Assistant calls, a chained timer shown on the spot, and the end reported
//     to the server, which runs what only it can, once (TimersController#ended).
//
//     The × replaced a SWIPE, which depended on pointer capture: when that
//     did not take, the chip was left sitting wherever it had been dragged
//     with the timer still running - it looked cancelled and nothing had been
//     sent.
//   * on a timer reaching end_at WHILE open → rings the grub alarm + face loop
//     until a tap anywhere acknowledges. The ring is driven off end_at, not off
//     the server's fire, which arrives seconds later (see isDue).
//   * a timer already past end_at when the app OPENS counts as acknowledged —
//     we silence it instead of blaring (the away case got a push).

import { startAlarm, stopAlarm, alarmRunning, isFamiliarMuted } from "./alarm";
import { onChipTap } from "./chip_taps";
import { createHearthQueue } from "./hearth_queue";
import { appInfo, durableStorage, hassCall } from "../../support/hearth_app";

// The end of a timer this screen acts for is only acted on while it's fresh: a
// screen switched on an hour after a timer ended doesn't turn the lights off.
const ACT_ON_ENDS_WITHIN_MS = 10 * 60 * 1000;
// Ends already acted on, by `<id>:<end ms>`; the newest this many are kept.
const ENDED_KEPT = 50;

// Which screen this is: the Hearth app's device name, or an id this browser
// keeps. A timer started here carries it (`acting_device`), and this screen
// acts for it when it ends.
export function screenDeviceId() {
  const named = appInfo()?.device_name;
  if (named) return named;
  try {
    let id = window.localStorage.getItem("hearth.device_id");
    if (!id) {
      id = `browser-${Math.random().toString(36).slice(2, 12)}`;
      window.localStorage.setItem("hearth.device_id", id);
    }
    return id;
  } catch (_) {
    return null;
  }
}

// What a tap still waiting to be sent does to its timer, so the screen shows
// it at once and keeps showing it across a reload. Null means the timer goes.
const PREDICT = {
  pause: (t, at) => {
    if (t.paused_at || !t.end_at) return t;
    return {
      ...t,
      paused_at:           at,
      paused_remaining_ms: Math.max(0, Date.parse(t.end_at) - Date.parse(at)),
      started_at:          null,
      end_at:              null,
    };
  },
  resume: (t, at) => {
    if (!t.paused_at) return t;
    return {
      ...t,
      paused_at:           null,
      started_at:          at,
      end_at:              new Date(Date.parse(at) + (t.paused_remaining_ms || 0)).toISOString(),
      paused_remaining_ms: null,
    };
  },
  cancel: () => null,
  confirm: (t) => (t.fired_at || (t.end_at && Date.parse(t.end_at) <= Date.now()) ? null : t),
};

async function apiCall(url, method, body = null) {
  const csrfMeta = document.querySelector('meta[name="csrf-token"]');
  const csrf = csrfMeta ? csrfMeta.getAttribute("content") : "";
  const headers = { "Accept": "application/json", "X-CSRF-Token": csrf };
  if (body) headers["Content-Type"] = "application/json";
  const res = await fetch(url, {
    method,
    credentials: "same-origin",
    headers,
    body: body ? JSON.stringify(body) : undefined,
  });
  if (!res.ok) throw new Error(`HTTP ${res.status}`);
  return res.json().catch(() => ({}));
}

function fmt(ms) {
  const total = Math.max(0, Math.round(ms / 1000));
  const h = Math.floor(total / 3600);
  const m = Math.floor((total % 3600) / 60);
  const s = total % 60;
  const pad = (n) => String(n).padStart(2, "0");
  return h > 0 ? `${h}:${pad(m)}:${pad(s)}` : `${m}:${pad(s)}`;
}

// The hearth banner's readout, in the Whisper countdown style: whole minutes
// (rounded UP) for as long as more than a minute is left, then a seconds count
// in the final minute. The point is a wall-tablet reading from across the room
// — "14m" rather than "13:47" ticking too fast to read — dropping to ":45s"
// only when the end is close. Clamped at zero so it never counts negative.
function fmtBanner(ms) {
  const secs = Math.max(0, ms / 1000);
  if (secs > 0 && secs <= 60) return `:${Math.ceil(secs)}s`;
  return `${Math.ceil(secs / 60)}m`;
}

// The progress ring is a 45-radius circle in a 100×100 viewBox, same geometry
// as Whisper's duration rings; the stroke recedes as time elapses.
const BANNER_CIRCUMFERENCE = 2 * Math.PI * 45;

// Server-authoritative remaining for a serialized countdown.
function remainingMs(t) {
  if (t.paused_at) return t.paused_remaining_ms ?? 0;
  if (t.end_at) return Math.max(0, Date.parse(t.end_at) - Date.now());
  return t.duration_ms ?? 0;
}

// How far through its length a countdown is, 0 to 1: full once it has rung,
// held where it stopped while paused.
function elapsedFraction(t) {
  const remMs = remainingMs(t);
  const totalMs = t.duration_ms || remMs || 1;
  return Math.min(Math.max((totalMs - remMs) / totalMs, 0), 1);
}

function isFired(t) {
  return !!t.fired_at && !t.confirmed_at;
}
function isPaused(t) {
  return !!t.paused_at;
}

// A WAIT is Familiar holding the middle of a sequence — "play the nap sound in 5
// minutes" — rather than a countdown the person set and is watching. The chip
// is the only sign the delay is real, so it shows and it ticks; what it must
// not do is ring, or sit at 0:00 waiting to be dismissed. The server archives
// it the moment the step it was holding runs, so it leaves on its own.
//
// Otherwise the wait behind a sound blares like a kitchen timer and gets
// tapped away seconds later, when nothing was being asked at all — the sound
// was already playing.
function isWait(t) {
  return !!t.wait;
}

// The countdown reaching zero IS the moment — so that's what rings, rather
// than the server's word for it.
//
// Firing is a Sidekiq job scheduled for end_at, and Sidekiq polls its scheduled
// set on an interval (~5s by default), so `fired_at` lands somewhere in the
// several seconds AFTER the alarm was due. Waiting for it put an audible gap
// between asking for an alarm and hearing one - the chip and the fire land
// several seconds apart, and the room is silent for all of it.
//
// end_at is already here — it arrives on the `created` broadcast and the ticker
// below is reading it 4 times a second to paint the readout. Nothing has to be
// fetched or waited for.
function isDue(t) {
  if (isFired(t)) return true;
  if (t.confirmed_at || isPaused(t) || !t.started_at || !t.end_at) return false;
  return Date.parse(t.end_at) <= Date.now();
}

// `hearthId` is set on a hearth's wall, which shows only the timers placed on it
// (`onHearthFn` says which); the chat and the kiosk leave both null and show all
// of the person's own.
export function initFamiliarTimers({
  container, hero, isFamiliarActiveFn, enabled = true, banner = null, hearthId = null, onHearthFn = null,
}) {
  if (!container) return null;

  // A wall surface (hearth / kiosk) can turn its timer alerts off, and off means
  // GONE here — no chips, no ring, no face takeover, and the per-user :timers
  // stream ignored — not merely silenced. The chat is always enabled; it is the
  // home of the timers.
  let active = enabled !== false;

  const timers = new Map(); // id → serialized timer
  let pageId = null;
  let tickHandle = 0;
  // The timer the hearth banner is currently drawn for, so a tick updates its
  // ring and readout in place and only a change of lead rebuilds the markup.
  let bannerId = null;
  let ackArmed = false;
  let ackHandler = null;
  let dueCount = 0;
  // Ids we've stopped ringing for locally, still waiting on the server's fire
  // before they can be confirmed. See drainSilenced.
  const silenced = new Set();
  // Ids with a DELETE in flight, and ids whose DELETE came back failed. See
  // cancelTimer — the × is a REQUEST to cancel, not the cancellation.
  const cancelling = new Set();
  const cancelFailed = new Set();

  const isFamiliarActive = () => (isFamiliarActiveFn ? isFamiliarActiveFn() : true);

  // ---- kept on the device -------------------------------------------------

  const scope = hearthId == null ? "chat" : `hearth.${hearthId}`;
  const store = durableStorage();
  const KEPT_KEY = `familiar.timers.kept.${scope}`;
  const SILENCED_KEY = `familiar.timers.silenced.${scope}`;
  const ENDED_KEY = `familiar.timers.ended.${scope}`;
  const device = screenDeviceId();

  function readJson(key, fallback) {
    try {
      const value = JSON.parse(store.getItem(key) || "null");
      return value ?? fallback;
    } catch (_) {
      return fallback;
    }
  }

  function writeJson(key, value) {
    try {
      store.setItem(key, JSON.stringify(value));
    } catch (_) {}
  }

  const endedKeys = readJson(ENDED_KEY, []);
  readJson(SILENCED_KEY, []).forEach((id) => silenced.add(id));

  function keep() {
    writeJson(KEPT_KEY, Array.from(timers.values()));
    writeJson(SILENCED_KEY, Array.from(silenced));
  }

  // ---- taps, queued ---------------------------------------------------------

  const tapQueue = createHearthQueue({
    key: `familiar.timers.queue.${scope}`,
    send: sendTap,
    onDone: (entry, data, ok) => {
      if (ok && data?.id != null) upsert(data);
      if (ok) return;
      // Turned down (the timer already gone, say): the server's list is the
      // truth, and a refused tap has nothing left to show.
      tapQueue.remove(entry.qid);
      if (entry.timer_id != null) flashFailed(entry.timer_id);
      api?.hydrate();
    },
    onChange: () => {},
  });

  async function sendTap(entry) {
    let data = null;
    for (const req of entry.requests) {
      const csrf = document.querySelector('meta[name="csrf-token"]')?.getAttribute("content") || "";
      const res = await fetch(req.url, {
        method:      req.method,
        credentials: "same-origin",
        redirect:    "manual",
        headers:     { Accept: "application/json", "Content-Type": "application/json", "X-CSRF-Token": csrf },
        body:        req.body ? JSON.stringify(req.body) : undefined,
      });
      if (res.ok) {
        const text = await res.text();
        data = text ? JSON.parse(text) : null;
        continue;
      }
      const later =
        res.type === "opaqueredirect" || res.status === 0 || res.status === 401 ||
        res.status === 403 || res.status === 429 || res.status >= 500;
      return { ok: false, retry: later, reason: later ? null : `Turned down (${res.status})` };
    }
    return { ok: true, data };
  }

  // A tap, shown now and sent when it can be. Resolves once it has been tried.
  function tap(kind, id, url, method, body = {}) {
    const at = new Date().toISOString();
    const current = timers.get(id);
    if (current && PREDICT[kind]) {
      const shown = PREDICT[kind](current, at);
      if (shown) timers.set(id, shown);
      else timers.delete(id);
      render();
      syncAlarm();
    }
    return tapQueue.enqueue({ kind, timer_id: id, at, requests: [{ url, method, body }] });
  }

  // A timer as the server last described it, with every tap still waiting to
  // be sent laid over it in order. Null when one of them takes it away.
  function withWaiting(t) {
    let shown = t;
    tapQueue.entries().forEach((entry) => {
      if (!shown || entry.timer_id !== t.id || !PREDICT[entry.kind]) return;
      shown = PREDICT[entry.kind](shown, entry.at);
    });
    return shown;
  }

  function flashFailed(id) {
    cancelFailed.add(id);
    render();
    window.setTimeout(() => {
      if (!cancelFailed.delete(id)) return;

      render();
    }, 2000);
  }

  // ---- acting for a timer this screen started ------------------------------

  // When a timer this screen started reaches zero, this screen does its part
  // there and then, connection or not: the Home Assistant calls it ends with,
  // and any timer it chains to shown starting. The end goes to the server too,
  // which runs the rest - a push, a spell, the chain itself - unless its own
  // fire got there first (TimersController#ended). Each end is acted on once.
  function actOnEnds() {
    timers.forEach((t) => {
      if (!device || t.acting_device !== device || !t.end_at || t.paused_at) return;
      const endMs = Date.parse(t.end_at);
      if (endMs > Date.now() || Date.now() - endMs > ACT_ON_ENDS_WITHIN_MS) return;
      const key = `${t.id}:${endMs}`;
      if (endedKeys.includes(key)) return;

      endedKeys.push(key);
      writeJson(ENDED_KEY, endedKeys.slice(-ENDED_KEPT));
      (t.end_actions || []).forEach((action) => {
        if (action.type === "hass") hassCall(action.domain, action.service, action.data || {});
        if (action.type === "chain" && (action.op || "start") === "start") startChained(action, t);
      });
      tapQueue.enqueue({
        kind:     "ended",
        timer_id: t.id,
        at:       t.end_at,
        requests: [{ url: `/familiar/timers/${t.id}/ended`, method: "POST", body: { end_at: t.end_at } }],
      });
    });
  }

  // The timer a chain starts, shown counting from the moment the first ended.
  // The server starts it for real when the end reaches it.
  function startChained(action, ended) {
    const target = Array.from(timers.values()).find((t) =>
      (action.target_timer_id != null && String(t.id) === String(action.target_timer_id)) ||
      (action.target_timer_name && String(t.name).toLowerCase() === String(action.target_timer_name).toLowerCase()));
    if (!target || !target.duration_ms) return;

    timers.set(target.id, {
      ...target,
      started_at:   ended.end_at,
      end_at:       new Date(Date.parse(ended.end_at) + target.duration_ms).toISOString(),
      paused_at:    null,
      fired_at:     null,
      confirmed_at: null,
    });
    render();
  }

  // ---- rendering ----------------------------------------------------------

  function ordered() {
    // Due first (they need attention), then soonest-to-expire.
    return Array.from(timers.values()).sort((a, b) => {
      const fa = isDue(a) ? 0 : 1;
      const fb = isDue(b) ? 0 : 1;
      if (fa !== fb) return fa - fb;
      return remainingMs(a) - remainingMs(b);
    });
  }

  function render() {
    if (!active) {
      container.hidden = true;
      container.innerHTML = "";
      hideBanner();
      return;
    }
    const list = ordered();
    // On a hearth the banner owns every timer: the lead blown up to the ring, the
    // rest as a coarse mini row beneath it (renderBanner). The corner chip stack
    // is unused there. Everywhere else the banner is absent and every timer is a
    // corner chip.
    renderBanner(list);
    const chipList = banner ? [] : list;
    container.hidden = chipList.length === 0 || !isFamiliarActive();
    container.innerHTML = "";

    chipList.forEach((t) => {
      // A wait that has reached zero is finished, not ringing — it never wears
      // the fired face, and it is about to be archived out from under itself.
      const ringing = isDue(t) && !isWait(t);
      const chip = document.createElement("div");
      chip.className = "familiar-timer-chip";
      chip.dataset.timerId = t.id;
      chip.dataset.state = ringing ? "fired" : isPaused(t) ? "paused" : "running";
      // Dimmed and untouchable while the DELETE is out, so the tap reads as
      // "going" rather than "gone"; flashed if the server never took it.
      if (cancelling.has(t.id)) chip.dataset.pending = "cancel";
      if (cancelFailed.has(t.id)) chip.dataset.pending = "cancel-failed";
      if (t.color) chip.style.setProperty("--timer-accent", t.color);

      const icon = document.createElement("span");
      icon.className = "familiar-timer-icon";
      icon.textContent = ringing ? "⏰" : isPaused(t) ? "⏸" : "⏲";
      chip.appendChild(icon);

      const readout = document.createElement("span");
      readout.className = "familiar-timer-readout";
      readout.dataset.readout = t.id;
      readout.textContent = ringing ? "0:00" : fmt(remainingMs(t));
      chip.appendChild(readout);

      if (t.name) {
        const name = document.createElement("span");
        name.className = "familiar-timer-name";
        name.textContent = t.name;
        chip.appendChild(name);
      }

      const bar = document.createElement("span");
      bar.className = "familiar-timer-bar";
      bar.dataset.bar = t.id;
      setBar(bar, ringing ? 1 : elapsedFraction(t));
      chip.appendChild(bar);

      // A chip mid-cancel takes no taps: a second × would fire a second DELETE,
      // and a tap on the body would pause a timer that is on its way out. A
      // wait that has run out is in the same position — the archive is already
      // on its way — and a tap on one would cancel a timer that has done its
      // job.
      const settled = cancelling.has(t.id) || (isDue(t) && isWait(t));
      if (!settled) {
        chip.appendChild(closeButton(t));
        wireChip(chip, t);
      }
      container.appendChild(chip);
    });

    // Any render guarantees the local ticker is live (idempotent). Belt-and-
    // suspenders so a re-render can never leave a running timer frozen because
    // a prior tick self-cleared the interval.
    ensureTicking();
    keep();
  }

  // ---- hearth banner -------------------------------------------------------

  function hideBanner() {
    if (!banner) return;
    banner.hidden = true;
    banner.innerHTML = "";
    banner.style.removeProperty("--timer-accent");
    bannerId = null;
  }

  // The lead timer, drawn big. Rebuilds the markup only when the lead changes;
  // otherwise `updateBanner` moves the ring and readout in place each tick.
  function renderBanner(list) {
    if (!banner) return;
    const lead = isFamiliarActive() ? list[0] : null;
    if (!lead) return hideBanner();

    if (bannerId !== lead.id || !banner.firstChild) {
      bannerId = lead.id;
      banner.innerHTML = `
        <div class="familiar-hearth-timer-band">
          <div class="familiar-hearth-timer-ring" data-state="running" data-banner-ring>
            <svg class="familiar-hearth-timer-svg" viewBox="0 0 100 100" aria-hidden="true">
              <circle class="familiar-hearth-timer-track" cx="50" cy="50" r="45"></circle>
              <circle class="familiar-hearth-timer-progress" cx="50" cy="50" r="45"
                      stroke-dasharray="${BANNER_CIRCUMFERENCE.toFixed(2)}"></circle>
            </svg>
            <span class="familiar-hearth-timer-readout" data-banner-readout></span>
          </div>
          <button type="button" class="familiar-hearth-timer-close" data-banner-close
                  aria-label="Cancel timer">×</button>
        </div>
        <div class="familiar-hearth-timer-label" data-banner-label hidden></div>
        <div class="familiar-hearth-timer-minis" data-banner-minis hidden></div>
      `;
      wireBanner();
    }
    banner.hidden = false;
    if (lead.color) banner.style.setProperty("--timer-accent", lead.color);
    else banner.style.removeProperty("--timer-accent");
    updateBanner(lead);
    renderMinis(isFamiliarActive() ? list.slice(1) : []);
  }

  // The other timers, as a small coarse row under the band — the hearth shows
  // whole minutes (fmtBanner), never the m:ss a corner chip carries. Reconciled
  // by id so a tick can refresh a readout in place without rebuilding the row;
  // each one taps to pause/resume (or cancel when ringing) and carries its own ×.
  function renderMinis(rest) {
    const wrap = banner.querySelector("[data-banner-minis]");
    if (!wrap) return;

    const seen = new Set();
    rest.forEach((t) => {
      seen.add(String(t.id));
      let chip = wrap.querySelector(`[data-mini-id="${t.id}"]`);
      if (!chip) {
        chip = document.createElement("div");
        chip.className = "familiar-hearth-timer-mini";
        chip.dataset.miniId = t.id;
        chip.innerHTML = `
          <span class="familiar-hearth-timer-mini-time" data-mini-readout></span>
          <button type="button" class="familiar-hearth-timer-mini-close" data-mini-close
                  aria-label="Cancel timer">×</button>
        `;
        wireMini(chip, t.id);
        wrap.appendChild(chip);
      }
      if (t.color) chip.style.setProperty("--timer-accent", t.color);
      else chip.style.removeProperty("--timer-accent");
      updateMini(chip, t);
    });

    Array.from(wrap.children).forEach((c) => {
      if (!seen.has(c.dataset.miniId)) c.remove();
    });
    wrap.hidden = wrap.children.length === 0;
  }

  function updateMini(chip, t) {
    const ringing = isDue(t) && !isWait(t);
    chip.dataset.state = ringing ? "fired" : isPaused(t) ? "paused" : "running";
    if (cancelling.has(t.id)) chip.dataset.pending = "cancel";
    else delete chip.dataset.pending;
    const r = chip.querySelector("[data-mini-readout]");
    if (r) r.textContent = ringing ? "0m" : fmtBanner(remainingMs(t));
  }

  function wireMini(chip, id) {
    onChipTap(chip, (e) => {
      if (e.target?.closest?.("button")) return;

      const current = timers.get(id);
      if (!current) return;
      tapped(current, chip);
    });
    const close = chip.querySelector("[data-mini-close]");
    if (close) {
      onChipTap(close, (e) => {
        e.stopPropagation();
        e.preventDefault();
        cancelTimer(id);
      });
    }
  }

  // The banner is the hearth's only timer control — the corner chip stack is
  // hidden there (CSS), so the lead timer is reached through the ring and its ×.
  // A tap on a ringing banner ends it (the same "make it stop means gone" as a
  // ringing chip); a tap on a running one pauses/resumes, or opens a
  // rotation's answers; the × always cancels.
  // Everything else on the overlay stays pointer-events:none so a tap on the pet
  // still acknowledges the alarm (armAck's document-level listener). The handler
  // reads `bannerId` live, so it always acts on whatever timer the banner shows.
  function wireBanner() {
    const ringEl = banner.querySelector("[data-banner-ring]");
    const closeEl = banner.querySelector("[data-banner-close]");
    if (ringEl) {
      onChipTap(ringEl, (e) => {
        if (e.target?.closest?.("button")) return;

        const current = bannerId != null ? timers.get(bannerId) : null;
        if (!current) return;
        tapped(current, ringEl);
      });
    }
    if (closeEl) {
      onChipTap(closeEl, (e) => {
        e.stopPropagation();
        e.preventDefault();
        if (bannerId != null) cancelTimer(bannerId);
      });
    }
  }

  function updateBanner(t) {
    if (!banner || !banner.firstChild) return;
    const ringing = isDue(t) && !isWait(t);
    const remMs = remainingMs(t);
    const progress = elapsedFraction(t);

    const ringEl = banner.querySelector(".familiar-hearth-timer-ring");
    const prog = banner.querySelector(".familiar-hearth-timer-progress");
    const readout = banner.querySelector("[data-banner-readout]");
    const label = banner.querySelector("[data-banner-label]");

    if (ringEl) {
      ringEl.dataset.state = ringing ? "fired" : isPaused(t) ? "paused" : "running";
    }
    if (prog) {
      prog.setAttribute("stroke-dashoffset", (BANNER_CIRCUMFERENCE * progress).toFixed(2));
    }
    if (readout) readout.textContent = ringing ? "0m" : fmtBanner(remMs);
    if (label) {
      label.textContent = t.name || "";
      label.hidden = !t.name;
    }
  }

  // Update only the readout text each tick — cheap, no re-layout. A timer
  // crossing its end_at gets the fuller treatment: that changes the chip's
  // state and its place in the stack, and it's the moment the alarm starts.
  function tick() {
    let anyRunning = false;
    let due = 0;
    timers.forEach((t) => {
      if (isPaused(t)) return;
      if (isDue(t)) {
        due += 1;
        return;
      }
      anyRunning = true;
      const el = container.querySelector(`[data-readout="${t.id}"]`);
      if (el) el.textContent = fmt(remainingMs(t));
      const bar = container.querySelector(`[data-bar="${t.id}"]`);
      if (bar) setBar(bar, elapsedFraction(t));
    });
    // The banner's lead is not in the chip list, so move it here too — its ring
    // and readout have to advance every tick, not only when the stack changes.
    // The mini row rides along: coarse minutes still need the tick that crosses
    // a minute boundary, since no socket event marks it.
    if (banner && bannerId != null) {
      const lead = timers.get(bannerId);
      if (lead) updateBanner(lead);
      banner.querySelectorAll("[data-mini-id]").forEach((chip) => {
        const t = timers.get(Number(chip.dataset.miniId));
        if (t) updateMini(chip, t);
      });
    }
    if (due !== dueCount) {
      render();
      syncAlarm();
      actOnEnds();
    }
    if (!anyRunning && tickHandle) {
      clearInterval(tickHandle);
      tickHandle = 0;
    }
  }

  function setBar(bar, fraction) {
    bar.style.setProperty("--timer-progress", `${(fraction * 100).toFixed(2)}%`);
  }

  function ensureTicking() {
    if (!tickHandle) tickHandle = window.setInterval(tick, 250);
  }

  // ---- interaction: tap = pause/resume, × = cancel ------------------------

  // A real button, so it is reachable by keyboard and reads as a control. The
  // hit area is padding rather than glyph size — see .familiar-chip-close.
  function closeButton(t) {
    const btn = document.createElement("button");
    btn.type = "button";
    btn.className = "familiar-chip-close";
    btn.textContent = "×";
    const label = `Cancel ${t.name || "timer"}`;
    btn.title = label;
    btn.setAttribute("aria-label", label);
    onChipTap(btn, (e) => {
      e.stopPropagation();
      e.preventDefault();
      cancelTimer(t.id);
    });
    return btn;
  }

  function wireChip(chip, t) {
    onChipTap(chip, (e) => {
      // The × is inside the chip, and it has already done its own thing.
      if (e.target?.closest?.("button")) return;

      // A RINGING chip is finished with, so a tap on it ends it. It used to run
      // pause/resume like any other chip, which left the thing paused at zero
      // forever: the alarm stopped (any tap anywhere does that), the countdown
      // had nowhere left to go, and the chip sat in the corner as a ⏸ nobody
      // could do anything with. It is also the tap most likely to be a reflex
      // at a noise, and "make it stop" means gone, not parked.
      //
      // Acknowledging WITHOUT cancelling is still there and is what every other
      // tap does — `armAck` silences on a pointerdown anywhere on the page. It
      // is only a tap on the ringing chip itself that means this one is done.
      const current = timers.get(t.id) || t;
      tapped(current, chip);
    });
  }

  // What a tap on any face of a timer does - the corner chip, the hearth's ring
  // or one of its minis. Ringing ends it; a rotation still counting asks how it
  // went, so the laundry can be rotated before the clock says so; anything
  // else pauses or resumes.
  function tapped(t, anchor) {
    if (isDue(t)) cancelTimer(t.id);
    else if (t.rotation) openRotationMenu(t, anchor);
    else toggleTimer(t);
  }

  // ---- answering a rotation early -----------------------------------------

  // The card a rotation posts when it rings, offered from the countdown: the
  // same three answers, plus pause, which is what a tap did before. Built on
  // the message menu's look (.familiar-msg-menu) so it reads as one of Familiar's own.
  let rotationMenu = null;

  function openRotationMenu(t, anchor) {
    closeRotationMenu();
    const root = container.closest(".familiar-app") || document.body;
    const rotation = t.rotation || {};
    const menu = document.createElement("div");
    menu.className = "familiar-msg-menu familiar-timer-menu";

    const item = (label, onPick, { desc = "", primary = false } = {}) => {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = `familiar-msg-menu-item${primary ? " is-primary" : ""}`;
      btn.textContent = label;
      if (desc) {
        const sub = document.createElement("span");
        sub.className = "familiar-timer-menu-desc";
        sub.textContent = desc;
        btn.appendChild(sub);
      }
      btn.addEventListener("click", () => {
        closeRotationMenu();
        onPick();
      });
      menu.appendChild(btn);
    };

    const leaves =
      rotation.item && rotation.list ? `Puts ${rotation.item} on ${rotation.list}` : "";
    item(rotation.again || "Again", () => answerRotation(t.id, "again"), { primary: true });
    item("Done", () => answerRotation(t.id, "done"), { desc: leaves });
    item("Skip", () => answerRotation(t.id, "skip"));
    item(isPaused(t) ? "Resume" : "Pause", () => toggleTimer(timers.get(t.id) || t));

    // A press inside is the menu's own; anywhere else closes it.
    menu.addEventListener("pointerdown", (e) => e.stopPropagation());
    root.appendChild(menu);
    placeMenu(menu, anchor);
    rotationMenu = menu;
    window.setTimeout(() => {
      document.addEventListener("pointerdown", closeRotationMenu);
      document.addEventListener("keydown", closeOnEscape);
    }, 0);
  }

  // Under the timer, kept inside the viewport with an 8px gutter.
  function placeMenu(menu, anchor) {
    const gutter = 8;
    const at = anchor.getBoundingClientRect();
    const size = menu.getBoundingClientRect();
    let left = at.left;
    let top = at.bottom + 6;
    if (left + size.width + gutter > window.innerWidth) left = window.innerWidth - size.width - gutter;
    if (top + size.height + gutter > window.innerHeight) top = at.top - size.height - 6;
    menu.style.left = `${Math.max(gutter, left)}px`;
    menu.style.top = `${Math.max(gutter, top)}px`;
  }

  function closeOnEscape(e) {
    if (e.key === "Escape") closeRotationMenu();
  }

  function closeRotationMenu() {
    document.removeEventListener("pointerdown", closeRotationMenu);
    document.removeEventListener("keydown", closeOnEscape);
    rotationMenu?.remove();
    rotationMenu = null;
  }

  // The chip changes by broadcast: Again archives this timer and starts the
  // next round, Done and Skip archive it. A failure leaves it as it was, which
  // is the truth, and flashes the chip the way a failed cancel does.
  async function answerRotation(id, choice) {
    try {
      await apiCall(`/familiar/timers/${id}/answer`, "POST", { choice });
    } catch (e) {
      console.warn("[familiar] rotation answer failed", e);
      cancelFailed.add(id);
      render();
      window.setTimeout(() => {
        if (!cancelFailed.delete(id)) return;

        render();
      }, 2000);
    }
  }

  function toggleTimer(t) {
    const id = t.id;
    const kind = isPaused(t) ? "resume" : "pause";
    tap(kind, id, `/familiar/timers/${id}/${kind}`, "POST");
  }

  // A tap on the × cancels, now: the chip goes and the alarm with it, and the
  // DELETE waits in the queue until the server can take it. The queue is the
  // record that it was asked for, kept through reloads and power cuts, so a
  // cancel made offline still reaches the server. One the server turns down
  // brings the chip back with a flash (see tapQueue's onDone).
  function cancelTimer(id) {
    silenced.delete(id);
    tap("cancel", id, `/familiar/timers/${id}`, "DELETE");
  }

  // ---- alarm orchestration ------------------------------------------------

  function dueTimers() {
    return Array.from(timers.values()).filter(isDue);
  }

  // The ones that actually make a noise. A wait is due like any other timer and
  // sorts to the top of the stack like any other, but it has nothing to say and
  // nothing to acknowledge — so it stays out of the alarm, out of the ack, and
  // out of the silenced bookkeeping that exists to serve them.
  function ringingTimers() {
    return dueTimers().filter((t) => !isWait(t));
  }

  // Ring while any timer is due; a single tap anywhere acknowledges them all.
  //
  // `dueCount` still counts every due timer, waits included — it is what `tick`
  // compares against to notice the stack changed, and filtering it here would
  // re-render four times a second for as long as a spent wait sat in the list.
  // Only the RINGING set is narrowed.
  function syncAlarm() {
    const due = dueTimers();
    dueCount = due.length;
    const ringing = ringingTimers();

    if (ringing.some((t) => !silenced.has(t.id))) {
      if (!alarmRunning()) startAlarm({ hero });
      armAck();
    } else if (alarmRunning()) {
      stopAlarm({ hero });
      disarmAck();
    }
    drainSilenced();
  }

  // A timer silenced on our clock is confirmed once the SERVER agrees it fired,
  // and not a moment before. `confirm!` clears end_at, and TimerFireWorker
  // bails on a timer with no end_at — so confirming inside the few seconds
  // before the scheduled fire runs would cancel it, and with it the line in the
  // thread and the push that are the record of the alarm going off.
  function drainSilenced() {
    Array.from(silenced).forEach((id) => {
      const t = timers.get(id);
      if (!t) {
        silenced.delete(id);
        return;
      }
      if (!isFired(t)) return;
      silenced.delete(id);
      confirmTimer(id);
    });
  }

  function armAck() {
    if (ackArmed) return;
    ackArmed = true;
    ackHandler = () => acknowledgeAll();
    // Capture phase so it fires before chip handlers; one real tap silences it.
    document.addEventListener("pointerdown", ackHandler, { capture: true });
  }
  function disarmAck() {
    if (!ackArmed) return;
    ackArmed = false;
    document.removeEventListener("pointerdown", ackHandler, { capture: true });
    ackHandler = null;
  }

  function acknowledgeAll() {
    stopAlarm({ hero });
    disarmAck();
    ringingTimers().forEach((t) => {
      if (isFired(t)) confirmTimer(t.id);
      else silenced.add(t.id);
    });
    keep();
  }

  // Silent ack (no alarm) — used for timers found already-fired on open.
  function confirmTimer(id) {
    tap("confirm", id, `/familiar/timers/${id}/confirm`, "POST");
  }

  // ---- store mutations ----------------------------------------------------

  function upsert(served) {
    if (!served || served.id == null) return;
    const t = withWaiting(served);
    // Confirmed/archived countdowns are done — drop them from the stack.
    if (!t || t.archived_at || (t.confirmed_at && !t.started_at && !t.fired_at)) {
      timers.delete(served.id);
    } else {
      timers.set(t.id, t);
    }
    render();
    ensureTicking();
    syncAlarm();
  }

  // ---- public surface -----------------------------------------------------

  // The connection is back: taps made without it go out now.
  window.addEventListener("online", () => tapQueue.flush());

  const api = {
    // Initial + reconnect hydrate. A timer that went off and nobody has
    // acknowledged rings, however it was found: only a tap acknowledges one, and
    // a page opening or reconnecting by itself (a window coming back to the
    // front, the socket waking up) is nobody tapping. A tap from before the
    // reload still counts (`silenced` outlives it).
    async hydrate() {
      if (!active) return;
      // Taps made while the server was out of reach land first, so the list
      // that comes back already has them in.
      await tapQueue.flush();
      try {
        const url = hearthId == null ? "/familiar/timers" : `/familiar/timers?hearth_id=${encodeURIComponent(hearthId)}`;
        const data = await apiCall(url, "GET");
        pageId = data.page_id;
        timers.clear();
        (data.timers || []).forEach((served) => {
          const t = withWaiting(served);
          if (t) timers.set(t.id, t);
        });
      } catch (e) {
        // No server: the list this screen kept, still counting from its own
        // end times, with its waiting taps already in it.
        if (!timers.size) readJson(KEPT_KEY, []).forEach((t) => t?.id != null && timers.set(t.id, t));
      }
      render();
      ensureTicking();
      syncAlarm();
      actOnEnds();
    },

    // A :timers MonitorChannel broadcast. Ignores timers that aren't Familiar's
    // (the person's regular hearth timers ride the same per-user stream).
    applyBroadcast(payload) {
      if (!active) return;
      const data = payload?.data || {};
      const t = data.timer;
      if (!t) return;
      // A hearth also shows household timers, which live on their own pages.
      if (onHearthFn) {
        if (!onHearthFn(t)) {
          if (timers.has(t.id)) {
            timers.delete(t.id);
            render();
            syncAlarm();
          }
          return;
        }
      } else if (pageId != null && t.timer_page_id !== pageId) {
        return;
      }
      if (data.reason === "archived") {
        // Whoever archived it, the tap that asked for it is answered.
        cancelling.delete(t.id);
        cancelFailed.delete(t.id);
        timers.delete(t.id);
        render();
        syncAlarm();
        return;
      }
      upsert(t);
    },

    setActive() {
      render();
    },

    // The surface's "Timer alerts" switch. Turning it off tears everything
    // down at once — the chips, the alarm, the ack listener, the local ticker —
    // and makes the stream a no-op; turning it on re-hydrates from the server.
    setEnabled(on) {
      const next = on !== false;
      if (next === active) return;

      active = next;
      if (!active) {
        timers.clear();
        silenced.clear();
        cancelling.clear();
        cancelFailed.clear();
        if (tickHandle) {
          clearInterval(tickHandle);
          tickHandle = 0;
        }
        stopAlarm({ hero });
        disarmAck();
        dueCount = 0;
        render();
      } else {
        this.hydrate();
      }
    },

    muted: isFamiliarMuted,
  };
  return api;
}

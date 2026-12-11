// The pet's thought bubble on a hearth: what it WANTS, or an idea, as opposed to
// the speech bubble's standing omens. Three sources, strongest first:
//
//   0. the newest very high item on the hearth's list (Familiar::HearthList). The
//      pet shouts about it - flipping between playful and surprised, silent -
//      until it's checked off, and a tap on the pet doesn't put it away.
//      Next to it, the newest yell set on this hearth by name (Arcana `Familiar.yell`,
//      see Familiar::HearthYell): the same shouting, until it's resolved, its time
//      runs out, or the pet is tapped.
//   1. a dream sent from Arcana (`Familiar.dream` — Whisper wanting food), aimed at a
//      group the hearth watches. The newest one sent is the one shown.
//   2. otherwise, now and then, one of the hearth's hot chores, at the hearth's
//      own pace: a fresh draw `every` minutes, weighted the way the morning hot
//      picks are (each item carries its `hot_weight`), landing on nothing
//      `blank` percent of the time. After a chore shows, the pet rests for
//      `rest` minutes, and nothing shows in its quiet hours. The same chore can
//      win several rounds running.
//
// The pet wears a dream's face (thinking, unless the dream names one) as a SOFT
// hold on the hero: it shows only while nothing else is held and the pet's mood
// is idle, so any real face takes over and the dream face returns after.
//
// The draw is seeded by the cycle and the hearth, so every screen showing a
// hearth agrees, and the server opens the page already wearing the face this is
// about to pick. Familiar::HearthDream makes the same draw in Ruby; the two must
// stay identical (spec/javascript/hearth_dream_spec.rb).

import { FACE_STRENGTH, strengthOr } from "./face_strength.js";
import { groupsOverlap, newestListItem } from "./hearth_scope.js";
import { startOmenFlip, stopOmenFlip } from "./alarm.js";

export const DEFAULT_PACE = { every: 30, blank: 25, rest: 0, quietFrom: null, quietTo: null };
const DREAM_FACE = "thinking";
const DREAM_HOLD = "hearth-dream";
const SHOUT = "hearth-list";
const SHOUT_FACES = ["playful", "surprised"];

// mulberry32: a float in [0, 1) from a 32-bit seed.
export function mulberry32(seed) {
  let a = seed | 0;
  a = (a + 0x6d2b79f5) | 0;
  let t = Math.imul(a ^ (a >>> 15), 1 | a);
  t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
  return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
}

export function dreamSeed(hearthId, cycle) {
  return (cycle * 31 + Number(hearthId || 0)) >>> 0;
}

// A hearth's pace from its metadata (or a broadcast of it), defaults filled in.
// The server only ever stores values it offers.
export function paceFromMeta(meta) {
  const m = meta || {};
  const hour = (v) => (v === null || v === undefined || v === "" ? null : Number(v));
  return {
    every: Number(m.dream_minutes) || DEFAULT_PACE.every,
    blank: m.dream_blank_percent == null ? DEFAULT_PACE.blank : Number(m.dream_blank_percent),
    rest: Number(m.dream_rest_minutes) || 0,
    quietFrom: hour(m.dream_quiet_from),
    quietTo: hour(m.dream_quiet_to),
  };
}

// "Every 30 min, rest 1 hr, quiet 9 PM–7 AM": how a hearth's dreams are set,
// for the row that opens their dialog.
export function dreamSummary(on, pace) {
  if (!on) return "Off";

  const mins = (m) => (m < 60 ? `${m} min` : `${m / 60} hr`);
  const hour = (h) => `${((h + 11) % 12) + 1} ${h < 12 ? "AM" : "PM"}`;
  const parts = [`Every ${mins(pace.every)}`];
  if (pace.rest) parts.push(`rest ${mins(pace.rest)}`);
  if (pace.quietFrom !== null && pace.quietTo !== null && pace.quietFrom !== pace.quietTo) {
    parts.push(`quiet ${hour(pace.quietFrom)}–${hour(pace.quietTo)}`);
  }
  return parts.join(", ");
}

// Rests are worked out from the hearth's local midnight: the first cycle
// starting at or after it, so every screen agrees on where they fall.
function dayFirstCycle(ms, cycleMs, utcOffset) {
  const localMinutes = Math.floor(ms / 60000) + utcOffset;
  const dayStartMs = (Math.floor(localMinutes / 1440) * 1440 - utcOffset) * 60000;
  return Math.ceil(dayStartMs / cycleMs);
}

function quietAt(ms, pace, utcOffset) {
  const { quietFrom: from, quietTo: to } = pace;
  if (from === null || to === null || from === to) return false;

  const hour = (((Math.floor((Math.floor(ms / 60000) + utcOffset) / 60)) % 24) + 24) % 24;
  return from < to ? hour >= from && hour < to : hour >= from || hour < to;
}

// One cycle's draw: nothing `blank` percent of the time, else a hot chore.
function drawCycle(pool, hearthId, cycle, blank) {
  const r = mulberry32(dreamSeed(hearthId, cycle));
  const cut = blank / 100;
  if (r < cut) return null;

  let roll = ((r - cut) / (1 - cut)) * pool.reduce((sum, item) => sum + Number(item.hot_weight), 0);
  for (const item of pool) {
    roll -= Number(item.hot_weight);
    if (roll < 0) return item;
  }
  return pool[pool.length - 1];
}

// Hot chores still asking today, in id order so both sides walk them alike.
export function dreamCandidates(items) {
  return (items || [])
    .filter(
      (item) =>
        (item.kind || "chore") === "chore" &&
        Number(item.hot_weight) > 0 &&
        item.today_visible &&
        !item.archived &&
        Number(item.progress_count) < Number(item.target_count) &&
        !item.skipped_today &&
        !item.dismissed,
    )
    .sort((a, b) => Number(a.id) - Number(b.id));
}

// The hot chore this hearth dreams of right now, or null for nothing (quiet
// hours, a rest, the draw landing on nothing, or the pet tapped since this draw
// at `dismissedAt` ms). `utcOffset` is the hearth's local offset in minutes,
// which places its quiet hours.
export function pickChoreDream(
  items, hearthId, nowMs, pace = DEFAULT_PACE, utcOffset = localOffset(nowMs), dismissedAt = 0,
) {
  pace = { ...DEFAULT_PACE, ...pace };
  const pool = dreamCandidates(items);
  if (!pool.length) return null;
  if (quietAt(nowMs, pace, utcOffset)) return null;

  const cycleMs = pace.every * 60000;
  const cycle = Math.floor(nowMs / cycleMs);
  const restCycles = Math.ceil(pace.rest / pace.every);
  const first = dayFirstCycle(cycle * cycleMs, cycleMs, utcOffset);
  const shown = new Map();
  for (let k = first; k <= cycle; k++) {
    let resting = false;
    for (let j = Math.max(k - restCycles, first); j < k; j++) if (shown.get(j)) resting = true;
    const quiet = quietAt(k * cycleMs, pace, utcOffset);
    shown.set(k, !resting && !quiet ? drawCycle(pool, hearthId, k, pace.blank) : null);
  }
  if (dismissedAt && dismissedAt >= cycle * cycleMs) return null;

  return shown.get(cycle) || null;
}

// The device's offset from UTC in minutes, east positive (Ruby's sign).
function localOffset(ms) {
  return -new Date(ms).getTimezoneOffset();
}

// The newest of this hearth's yells whose time hasn't run out at `now` (ms).
export function standingYell(yells, now) {
  return (yells || [])
    .filter((y) => y && y.body && !(y.expires_at && Date.parse(y.expires_at) <= now))
    .sort((a, b) => String(b.raised_at || "").localeCompare(String(a.raised_at || "")))[0] || null;
}

// The newest Arcana dream aimed at a group this hearth watches, raised since the
// pet was last tapped.
export function newestDream(omens, tags, dismissedAt = 0) {
  return (omens || [])
    .filter((a) => a && a.dream && a.body && groupsOverlap(a.groups, tags))
    .filter((a) => !dismissedAt || Date.parse(a.last_raised_at || "") > dismissedAt)
    .sort((a, b) => String(b.last_raised_at || "").localeCompare(String(a.last_raised_at || "")))[0] || null;
}

export function initHearthDream({
  bubble, hero, tags, hearthIdFn, iconFor, choreDreams = true, pace = DEFAULT_PACE, dismissedAt = 0,
}) {
  if (!bubble) {
    return {
      setOmens: () => {}, setItems: () => {}, setYells: () => {}, setTags: () => {}, setChoreDreams: () => {},
      setPace: () => {},
      dismiss: () => {},
    };
  }

  let watched = Array.isArray(tags) ? tags : [];
  let omens = [];
  let items = [];
  let yells = [];
  let shown = null;
  let slotTimer = 0;
  let yellTimer = 0;

  function clear() {
    stopOmenFlip({ hero, owner: SHOUT });
    if (shown === null) return;
    shown = null;
    bubble.hidden = true;
    bubble.textContent = "";
    hero?.releaseExpression?.(DREAM_HOLD);
  }

  // Redrawn only when what it says changed: a resync every household tap must
  // not rebuild the bubble under the person reading it.
  // `shout` swaps the dream's face for the shouting.
  function show(key, build, face, strength = FACE_STRENGTH.dream, { shout = false } = {}) {
    if (shout) startOmenFlip({ hero, owner: SHOUT, faces: SHOUT_FACES });
    else stopOmenFlip({ hero, owner: SHOUT });
    if (shown === key) return;
    shown = key;
    bubble.textContent = "";
    build();
    bubble.hidden = false;
    if (shout) hero?.releaseExpression?.(DREAM_HOLD);
    else hero?.holdExpression?.(DREAM_HOLD, face || DREAM_FACE, strength);
  }

  // Repaints when the next standing yell's time runs out, so the shouting stops
  // on the minute even if the server's word is slow to arrive.
  function armYellTimer() {
    clearTimeout(yellTimer);
    const now = Date.now();
    const next = yells
      .map((y) => Date.parse(y?.expires_at || ""))
      .filter((ms) => Number.isFinite(ms) && ms > now)
      .sort((a, b) => a - b)[0];
    if (next) yellTimer = window.setTimeout(render, next - now + 50);
  }

  function line(text) {
    const span = document.createElement("span");
    span.className = "familiar-hearth-dream-text";
    span.textContent = text;
    return span;
  }

  function render() {
    const urgent = newestListItem(items, "very_high");
    if (urgent) {
      return show(`list:${urgent.id}:${urgent.name}`, () => {
        const icon = urgent.icon ? iconFor?.(urgent) : null;
        if (icon) {
          icon.classList.add("familiar-hearth-dream-icon");
          bubble.appendChild(icon);
        }
        bubble.appendChild(line(urgent.short_name || urgent.name || ""));
      }, null, FACE_STRENGTH.dream, { shout: true });
    }

    const yell = standingYell(yells, Date.now());
    armYellTimer();
    if (yell) {
      return show(`yell:${yell.key}:${yell.raised_at}:${yell.body}:${yell.icon || ""}`, () => {
        if (yell.icon) {
          const icon = document.createElement("span");
          icon.className = "familiar-hearth-dream-icon";
          icon.textContent = yell.icon;
          bubble.appendChild(icon);
        }
        bubble.appendChild(line(yell.body));
      }, null, FACE_STRENGTH.dream, { shout: true });
    }

    const dream = newestDream(omens, watched, dismissedAt);
    if (dream) {
      const face = dream.faces;
      return show(`dream:${dream.id}:${dream.body}:${dream.icon || ""}:${JSON.stringify(face || "")}:${dream.strength || ""}`, () => {
        if (dream.icon) {
          const icon = document.createElement("span");
          icon.className = "familiar-hearth-dream-icon";
          icon.textContent = dream.icon;
          bubble.appendChild(icon);
        }
        bubble.appendChild(line(dream.body));
      }, face, strengthOr(dream.strength, FACE_STRENGTH.dream));
    }

    // Hot-chore dreams can be switched off per hearth; Arcana's still show.
    const chore = choreDreams ? pickChoreDream(items, hearthIdFn?.(), Date.now(), pace, undefined, dismissedAt) : null;
    if (!chore) return clear();

    show(`chore:${chore.id}:${chore.short_name}`, () => {
      const icon = iconFor?.(chore);
      if (icon) {
        icon.classList.add("familiar-hearth-dream-icon");
        bubble.appendChild(icon);
      }
      bubble.appendChild(line(chore.short_name || chore.name || ""));
    });
  }

  // A fresh look at each new draw, all screens together.
  function scheduleSlot() {
    clearTimeout(slotTimer);
    // The next draw, or the next hour if sooner - where quiet hours turn.
    const now = Date.now();
    const cycleMs = pace.every * 60000;
    const wait = Math.min(cycleMs - (now % cycleMs), 3600000 - (now % 3600000)) + 1000;
    slotTimer = window.setTimeout(() => {
      render();
      scheduleSlot();
    }, wait);
  }
  scheduleSlot();

  return {
    setOmens(next) {
      if (Array.isArray(next)) omens = next;
      render();
    },
    setItems(next) {
      if (Array.isArray(next)) items = next;
      render();
    },
    setYells(next) {
      yells = Array.isArray(next) ? next : [];
      render();
    },
    setTags(next) {
      watched = Array.isArray(next) ? next.map((t) => String(t).toLowerCase()) : [];
      render();
    },
    setChoreDreams(on) {
      choreDreams = on !== false;
      render();
    },
    setPace(next) {
      pace = { ...DEFAULT_PACE, ...next };
      scheduleSlot();
      render();
    },
    // The pet was tapped: put away whatever shows until the next draw or a
    // dream raised after `at` (ms, or an ISO time from the server).
    // A yell raised before the tap stops with it; the server clears it too.
    dismiss(at) {
      const ms = typeof at === "number" ? at : Date.parse(at || "");
      if (!Number.isFinite(ms)) return;
      const heard = yells.filter((y) => !(Date.parse(y?.raised_at || "") > ms));
      if (heard.length) yells = yells.filter((y) => !heard.includes(y));
      if (ms <= dismissedAt && !heard.length) return;
      dismissedAt = Math.max(dismissedAt, ms);
      render();
    },
  };
}

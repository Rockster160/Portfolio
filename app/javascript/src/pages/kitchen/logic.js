// The kitchen page's decisions, apart from the page: how recipes are grouped
// for browsing, when the screen goes soft-off, which pinned recipes show where,
// and what state a timer is in. No DOM here, so kitchen_logic_runner.js can
// check each one.

export const RECIPE_TAG = "kitchen";
// Below this many recipes, browsing is one list of titles: grouping a handful
// only adds a tap.
export const GROUP_BELOW = 7;
export const MAX_PINS = 4;
export const REST_GROUP = "Everything else";

const byTitle = (a, b) => a.title.localeCompare(b.title, undefined, { sensitivity: "base" });

// The groups the recipe browser offers, one per tag, each recipe under every
// tag it has. Recipes with no other tag land in REST_GROUP, last. A short
// collection comes back as one group with no tag.
export function groupRecipes(recipes, { groupBelow = GROUP_BELOW } = {}) {
  const sorted = (recipes || []).slice().sort(byTitle);
  if (sorted.length < groupBelow) return [{ tag: null, recipes: sorted }];

  const groups = new Map();
  const rest = [];
  sorted.forEach((recipe) => {
    const tags = (recipe.tags || []).filter((tag) => tag.toLowerCase() !== RECIPE_TAG);
    if (!tags.length) rest.push(recipe);
    tags.forEach((tag) => {
      const key = tag.toLowerCase();
      if (!groups.has(key)) groups.set(key, { tag, recipes: [] });
      groups.get(key).recipes.push(recipe);
    });
  });
  const list = Array.from(groups.values()).sort((a, b) => a.tag.localeCompare(b.tag));
  if (rest.length) list.push({ tag: REST_GROUP, recipes: rest });
  return list;
}

// Whether the screen should go soft-off. The quiet time counts from whichever
// is later: the last touch, or the last moment a timer was running - so it
// never goes off while one runs, and not the moment the last one is cleared.
// `minutes` of 0 is never.
export function softOffDue({ now, lastTouchAt, lastTimerAt = 0, minutes }) {
  if (!minutes || minutes <= 0) return false;
  return now - Math.max(lastTouchAt || 0, lastTimerAt || 0) >= minutes * 60000;
}

// Idle enough for an update to land without surprising anyone: off, or nobody
// has touched it and no timer has run for `quietMs`.
export function isIdle({ now, lastTouchAt, lastTimerAt = 0, softOff, quietMs = 2 * 60000 }) {
  if (softOff) return true;
  return now - Math.max(lastTouchAt || 0, lastTimerAt || 0) >= quietMs;
}

// ---- pinned recipes -------------------------------------------------------
//
// `pins` is the recipe ids on tabs, oldest first; `view` is which show,
// `{ left, right }`, either possibly null.

// Pins a recipe and shows it, in an empty half or else the right one. Past
// MAX_PINS the oldest pin that isn't showing makes room.
export function pin(pins, view, id) {
  let next = pins.includes(id) ? pins.slice() : pins.concat([id]);
  while (next.length > MAX_PINS) {
    const drop = next.find((other) => other !== id && other !== view.left && other !== view.right);
    next = next.filter((other) => other !== (drop ?? next[0]));
  }
  return { pins: next, view: show(view, id, "right") };
}

export function unpin(pins, view, id) {
  const next = pins.filter((other) => other !== id);
  return { pins: next, view: settle(next, view) };
}

// Shows `id`. One already showing stays where it is; otherwise it fills an
// empty half, or replaces the half nearer the tab that was tapped.
export function show(view, id, nearer) {
  if (view.left === id || view.right === id) return view;
  if (!view.left) return { left: id, right: view.right ?? null };
  if (!view.right) return { left: view.left, right: id };
  return nearer === "left" ? { left: id, right: view.right } : { left: view.left, right: id };
}

// Which half a tab is nearer, from its middle across the recipe area.
export function nearerHalf(tabMiddle, areaLeft, areaWidth) {
  return tabMiddle - areaLeft < areaWidth / 2 ? "left" : "right";
}

// The view with anything no longer pinned taken out and its half filled from
// the other pins, so a half is only empty when there's nothing left to show.
export function settle(pins, view) {
  let left = pins.includes(view.left) ? view.left : null;
  let right = pins.includes(view.right) ? view.right : null;
  if (!left && right) {
    left = right;
    right = null;
  }
  const spare = pins.filter((id) => id !== left && id !== right);
  if (!left) left = spare.shift() ?? null;
  if (!right) right = spare.shift() ?? null;
  return { left, right };
}

// A recipe sent from a phone opens the first time this tablet sees its key,
// and never again: the server hands a send out until it hears back, and a kept
// copy of the page can carry one that was already opened and closed.
export function takeSent(taken, sent, { keep = 50 } = {}) {
  if (!sent?.key || !sent.recipe || taken.includes(sent.key)) return { taken, open: null };
  return {
    taken: [...taken, sent.key].slice(-keep),
    open:  { ...sent.recipe, sent_from: sent.from ?? null },
  };
}

// ---- timers ---------------------------------------------------------------

export function remainingMs(timer, now) {
  if (timer.paused_at) return Math.max(0, timer.paused_remaining_ms || 0);
  return Date.parse(timer.end_at) - now;
}

export function timerState(timer, now) {
  if (timer.paused_at) return "paused";
  return remainingMs(timer, now) <= 0 ? "ringing" : "running";
}

// A running timer with `ms` left, as of `now`. A paused one stays paused.
export function withRemaining(timer, ms, now) {
  const left = Math.max(1000, Math.round(ms / 1000) * 1000);
  if (timer.paused_at) return { ...timer, paused_remaining_ms: left };
  return { ...timer, end_at: new Date(now + left).toISOString() };
}

export function paused(timer, now) {
  if (timer.paused_at) return timer;
  return {
    ...timer,
    paused_at:           new Date(now).toISOString(),
    paused_remaining_ms: Math.max(0, remainingMs(timer, now)),
  };
}

export function resumed(timer, now) {
  if (!timer.paused_at) return timer;
  return {
    ...timer,
    paused_at:           null,
    paused_remaining_ms: null,
    end_at:              new Date(now + (timer.paused_remaining_ms || 0)).toISOString(),
  };
}

// "12:05" under an hour, "1:02:05" past it, counting up once it's done.
export function clock(ms) {
  const total = Math.ceil(Math.abs(ms) / 1000);
  const hours = Math.floor(total / 3600);
  const minutes = Math.floor((total % 3600) / 60);
  const seconds = total % 60;
  const pad = (n) => String(n).padStart(2, "0");
  const body = hours ? `${hours}:${pad(minutes)}:${pad(seconds)}` : `${minutes}:${pad(seconds)}`;
  return ms < 0 ? `+${body}` : body;
}

// "15m", "1h 30m", "45s" for a tile's length.
export function lengthLabel(seconds) {
  const hours = Math.floor(seconds / 3600);
  const minutes = Math.floor((seconds % 3600) / 60);
  const secs = seconds % 60;
  return [hours && `${hours}h`, minutes && `${minutes}m`, secs && `${secs}s`].filter(Boolean).join(" ");
}

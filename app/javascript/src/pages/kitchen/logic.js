// The kitchen page's decisions, apart from the page: the order of the recipe
// tabs and their pins, when the screen goes soft-off, and what state a timer
// is in. No DOM here, so kitchen_runner.js can check each one.

// A pinned tab's color, the first one no other pin has.
export const PIN_COLORS = ["#FF9F43", "#5AA9FF", "#2ECC9A", "#B07CF0", "#F25C7A", "#F5B83D"];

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

// ---- recipe tabs ----------------------------------------------------------
//
// `pins` is `{ id, color }` for each pinned recipe, in the order pinned.

// The tabs left to right: the pinned recipes in the order they were pinned,
// then every other recipe in the order it came in (the kitchen's own order).
export function tabOrder(recipes, pins) {
  const byId = new Map((recipes || []).map((recipe) => [recipe.id, recipe]));
  const pinned = pins.map((pinned) => byId.get(pinned.id)).filter(Boolean);
  return pinned.concat((recipes || []).filter((recipe) => !pins.some((pinned) => pinned.id === recipe.id)));
}

// The whole order after some of it was dragged around: the dragged ids fill
// the places they held before, in their new order, so the ones that weren't
// showing (pinned) keep theirs. An id the order didn't have goes on the end.
export function reorder(order, moved) {
  const movedSet = new Set(moved);
  const queue = moved.filter((id) => order.includes(id));
  const placed = order.map((id) => (movedSet.has(id) ? queue.shift() : id));
  return placed.concat(moved.filter((id) => !order.includes(id)));
}

// Pins a recipe in the first color no other pin has, or unpins it.
export function togglePin(pins, id, colors = PIN_COLORS) {
  if (pins.some((pinned) => pinned.id === id)) return pins.filter((pinned) => pinned.id !== id);
  const used = pins.map((pinned) => pinned.color);
  const color = colors.find((choice) => !used.includes(choice)) || colors[pins.length % colors.length];
  return pins.concat([{ id, color }]);
}

// A recipe sent from a phone, pinned and held: it outlasts the screen going to
// sleep until someone has used the tablet since it came.
export function holdPin(pins, id, colors = PIN_COLORS) {
  const pinned = pins.some((entry) => entry.id === id) ? pins : togglePin(pins, id, colors);
  return pinned.map((entry) => (entry.id === id ? { ...entry, held: true } : entry));
}

// The tablet was used: held pins are ordinary pins from now on. The same list
// comes back when nothing was held, so a touch saves nothing.
export function releasePins(pins) {
  if (!pins.some((entry) => entry.held)) return pins;
  return pins.map(({ held: _held, ...entry }) => entry);
}

// Going to sleep unpins everything but the held ones.
export function pinsAfterSleep(pins) {
  return pins.filter((entry) => entry.held);
}

// The recipe to show: the one picked while it's still a tab, else the first.
export function shownRecipe(tabs, current) {
  return (tabs.find((recipe) => recipe.id === current) || tabs[0])?.id ?? null;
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

// A pinned recipe's timer is a circle to start it, and once started the running
// timer stands in for it: the start circle comes back when that one is stopped.
export function idlePinned(pinned, running) {
  const started = new Set(running.map((timer) => timer.from).filter(Boolean));
  return pinned.filter((entry) => !started.has(entry.key));
}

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

// A sheet closes from its backdrop only when the press began on the backdrop
// too. A drag that starts in a field and lets go past the sheet's edge ends in
// a click on the backdrop, and that one leaves the sheet open.
export function backdropDismiss(sheet, close) {
  let pressedBackdrop = false;
  return {
    pointerdown: (e) => {
      pressedBackdrop = e.target === sheet;
    },
    click: (e) => {
      if (e.target === sheet && pressedBackdrop) close();
      pressedBackdrop = false;
    },
  };
}

// ---- the menu -------------------------------------------------------------
//
// The Menu tab deals meals from a deck the server rolled ahead of time, per
// meal and energy, so a roll shows the moment it's tapped and works offline.

// The deck's key for an energy: 1-3, or "unset" when none is set.
export function energyKey(level) {
  return level == null ? "unset" : String(level);
}

// Today's energy on this tablet: its own pick when made today, else the one
// the check-ins set, else none.
export function menuEnergy(override, today, serverEnergy) {
  if (override && override.date === today && override.level != null) return override.level;
  return serverEnergy ?? null;
}

const samePick = (a, b) => Boolean(a && b) && a.dish_id === b.dish_id &&
  JSON.stringify(a.side_ids || []) === JSON.stringify(b.side_ids || []);

// Whether rolling the meal could only give back what's shown: nothing on the
// menu fits it, or there's one plate and it's already there. `plates` is the
// board's entry for the meal.
export function rollStaysPut(plates, shown) {
  if (!plates) return false;
  return plates.count === 0 || (plates.count === 1 && samePick(plates.only, shown));
}

// The next roll in the deck from `cursor` that isn't the meal already shown,
// and where the deck stands after it. Null `pick` once it's used up.
export function dealFrom(rolls, cursor, shown) {
  const list = rolls || [];
  for (let index = cursor || 0; index < list.length; index += 1) {
    if (!samePick(list[index], shown)) return { pick: list[index], cursor: index + 1 };
  }
  return { pick: null, cursor: list.length };
}

// The meal shown for each part of today: one still waiting to be saved wins
// over what the server last said.
export function shownMeals(meals, days, pending, today) {
  const planned = ((days || []).find((day) => day.date === today)?.meals) || [];
  return (meals || []).map((meal) => {
    const waiting = pending[`${today}:${meal}`];
    if (waiting) return { ...waiting.body, missing: waiting.missing || [] };
    return planned.find((row) => row.meal === meal) || { date: today, meal, dish_id: null, side_ids: [], missing: [] };
  });
}

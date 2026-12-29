// Someone who has just opened the app, or come back to it, and not touched it yet. A phone stops an
// app's timers the moment it's put away, so an update can't be taken while nobody is looking, the
// way a computer does: this is the only quiet moment a phone has.

// Popping out to copy something and straight back isn't an arrival.
export const AWAY_MS = 60 * 1000;
// How long after arriving, still untouched, the page can change under them without interrupting.
export const ARRIVAL_MS = 10 * 1000;
// One reload per arrival, however many updates turn up.
export const AGAIN_MS = 10 * 60 * 1000;

const ACTIVITY = ["pointerdown", "touchstart", "keydown", "wheel", "input"];
const RELOADED_KEY = "arrival:reloaded_at";

export function initArrival({ now = () => Date.now(), storage = globalThis.sessionStorage } = {}) {
  let arrivedAt = document.hidden ? null : now();
  let leftAt = null;

  const touched = () => { arrivedAt = null; };
  ACTIVITY.forEach((type) => window.addEventListener(type, touched, { capture: true, passive: true }));
  document.addEventListener("visibilitychange", () => {
    if (document.hidden) {
      leftAt = now();
      arrivedAt = null;
    } else if (leftAt === null || now() - leftAt >= AWAY_MS) {
      arrivedAt = now();
    }
  });

  function reloadedLately() {
    try { return now() - Number(storage.getItem(RELOADED_KEY) || 0) < AGAIN_MS; }
    catch (_) { return true; }
  }

  return {
    justArrived: () => arrivedAt !== null && now() - arrivedAt <= ARRIVAL_MS && !reloadedLately(),
    noteReload:  () => {
      try { storage.setItem(RELOADED_KEY, String(now())); }
      catch (_) { /* storage disabled */ }
    },
  };
}

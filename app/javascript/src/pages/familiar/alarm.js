// Familiar's timer-expiry alarm. Deliberately separate from the Timers app's
// audio.js: it has its OWN mute key (familiar:muted, per the user's choice) and
// couples sound to Familiar's face, which timers/audio.js knows nothing about.
//
// The cry is Hollow-Knight-Grub-ish: three quick descending pulses, repeated
// once a second until the person interacts. While it rings, Familiar's face flips
// between an excited/yelling look and neutral every 0.5s. A single tap anywhere
// acknowledges (the caller wires the actual confirm + stop).

const MUTE_KEY = "familiar:muted";

export function isFamiliarMuted() {
  return localStorage.getItem(MUTE_KEY) === "true";
}

// Returns the new muted state. Muting stops any active alarm immediately.
export function setFamiliarMuted(value) {
  localStorage.setItem(MUTE_KEY, value ? "true" : "false");
  if (value) stopAlarmSound();
  return value;
}

export function toggleFamiliarMuted() {
  return setFamiliarMuted(!isFamiliarMuted());
}

// --- Web Audio (lazy, born inside a gesture for iOS) -----------------------

let ctx = null;
function getCtx() {
  if (ctx) return ctx;
  const AudioContext = window.AudioContext || window.webkitAudioContext;
  if (!AudioContext) return null;
  ctx = new AudioContext();
  return ctx;
}

// Three descending pulses — the grub "wail". Frequencies fall, each pulse
// short and slightly overlapping so it reads as one cry, not three beeps.
const GRUB_PULSES = [
  { f: 640, t: 0.0, d: 0.15, g: 0.22, w: "triangle" },
  { f: 500, t: 0.16, d: 0.15, g: 0.2, w: "triangle" },
  { f: 380, t: 0.32, d: 0.22, g: 0.2, w: "triangle" },
];

function playGrubOnce() {
  const c = ctx;
  if (!c || c.state !== "running") return;
  const base = c.currentTime + 0.01;
  GRUB_PULSES.forEach(({ f, t, d, g, w }) => {
    const osc = c.createOscillator();
    const gain = c.createGain();
    osc.type = w;
    osc.frequency.setValueAtTime(f, base + t);
    // A slight downward glide within each pulse deepens the "wail".
    osc.frequency.exponentialRampToValueAtTime(f * 0.85, base + t + d);
    gain.gain.setValueAtTime(0, base + t);
    gain.gain.linearRampToValueAtTime(g, base + t + 0.02);
    gain.gain.exponentialRampToValueAtTime(0.0001, base + t + d);
    osc.connect(gain);
    gain.connect(c.destination);
    osc.start(base + t);
    osc.stop(base + t + d + 0.05);
  });
}

// --- Alarm lifecycle -------------------------------------------------------

// Flip between the pet's alarm face and neutral while ringing. Which face is
// the companion's own (Familiar::Companion.alarm_face), carried in the themes
// table, so it is always one this pet has art for — a name from another pet's
// set renders blank, which reads as the face flashing in and out.
function alarmFaces() {
  const theme = document.querySelector("[data-familiar-hero]")?.dataset.familiarTheme;
  let themes = {};
  try {
    themes = JSON.parse(document.querySelector("[data-familiar-themes]")?.dataset.familiarThemes || "{}");
  } catch (e) {
    themes = {};
  }
  return [themes[theme]?.alarm_face || "neutral", "neutral"];
}

let soundInterval = 0;
let faceInterval = 0;
let running = false;
let stoppedAt = 0;

// Start ringing + the face loop. Idempotent — a second expiring timer while one
// already rings just keeps the single alarm going. `hero` is the familiar hero
// handle (setExpression). Sound is skipped when muted, but the face loop still
// runs so there's a visual even on silent.
export function startAlarm({ hero }) {
  if (running) return;
  running = true;

  const c = getCtx();
  if (c && c.state === "suspended") c.resume().catch(() => {});

  if (!isFamiliarMuted()) {
    playGrubOnce();
    soundInterval = window.setInterval(playGrubOnce, 1000);
  }

  const [faceA, faceB] = alarmFaces();
  let flip = false;
  // Paint the first frame immediately so the toggle is visible from tick one.
  hero?.setExpression(faceA, { transient: true });
  faceInterval = window.setInterval(() => {
    flip = !flip;
    hero?.setExpression(flip ? faceB : faceA, { transient: true });
  }, 500);
}

// --- Standing-omen face loop (silent) -------------------------------------

// A hearth omen (the laundry gate is open, the Whisper is hungry) makes the pet
// do the same back-and-forth as a ringing timer so it's noticed from across the
// room — but with NO sound, because it's a standing condition, not a one-shot
// that someone has to come and silence. Shares the alarm faces; a REAL ringing
// timer always wins the face, so this yields whenever one is going and picks
// back up on its next tick once that stops.
//
// This is the GENERIC attention animation, for an omen with no face of its
// own. An omen that names a face (the laundry gate's "up to no good" look)
// doesn't flip — hearth_omen HOLDS that face through the hero's held-state
// layer instead, so it stands steady and survives a mood change rather than
// being a transient the next repaint wipes.
//
// Several things can want it at once (a hearth omen, a very high list item the
// pet is shouting about), so each start names who wants it and the loop runs
// until the last of them stops. A start may bring its own pair of faces; the
// newest start's pair is the one shown, else the alarm's.
let omenFlipInterval = 0;
const omenFlipOwners = new Map();

function flipFaces() {
  const pairs = Array.from(omenFlipOwners.values()).filter(Boolean);
  return pairs.length ? pairs[pairs.length - 1] : alarmFaces();
}

export function startOmenFlip({ hero, owner = "omen", faces = null }) {
  const wasRunning = omenFlipOwners.size > 0;
  omenFlipOwners.delete(owner);
  omenFlipOwners.set(owner, faces);
  if (wasRunning) return;

  let flip = false;
  if (!running) hero?.setExpression(flipFaces()[0], { transient: true });
  omenFlipInterval = window.setInterval(() => {
    if (running) return; // a ringing timer owns the face while it rings
    flip = !flip;
    const [faceA, faceB] = flipFaces();
    hero?.setExpression(flip ? faceB : faceA, { transient: true });
  }, 600);
}

export function stopOmenFlip({ hero, owner = "omen" } = {}) {
  if (!omenFlipOwners.delete(owner) || omenFlipOwners.size > 0) return;
  if (omenFlipInterval) {
    clearInterval(omenFlipInterval);
    omenFlipInterval = 0;
  }
  if (!running) hero?.restExpression?.();
}

// Stop just the sound (used by mute) without touching the face loop.
function stopAlarmSound() {
  if (soundInterval) {
    clearInterval(soundInterval);
    soundInterval = 0;
  }
}

// Fully stop: silence + end the face loop and drop the transient face back to
// the resting mood (clearThinking falls through to the stored expression).
export function stopAlarm({ hero } = {}) {
  if (running) stoppedAt = Date.now();
  running = false;
  stopAlarmSound();
  if (faceInterval) {
    clearInterval(faceInterval);
    faceInterval = 0;
  }
  // If a standing omen is still flipping the face, leave it be — its loop takes
  // the face back over now that `running` is false. Only rest when nothing else
  // is driving the expression.
  if (omenFlipOwners.size === 0) hero?.restExpression?.();
}

export function alarmRunning() {
  return running;
}

// When a ringing alarm was last stopped, so the tap that silenced it isn't
// also taken as a tap on the pet.
export function alarmStoppedAt() {
  return stoppedAt;
}

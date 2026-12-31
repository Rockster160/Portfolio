// Trainer board rules — pure functions over the board blob, no DOM. The page
// (index.js) renders and persists; what a set tap records, what weight comes
// next, and what finishing a workout logs live here, so
// spec/javascript/trainer_rules_runner.js can drive them in node.
//
// The board:
//   settings: { resetHour, unit, rest, autoFinish, sound, defaults, log }
//   workouts: [Workout]   in board order
//   sessions: [Session]   newest last; one per workout per day
//   plan:     numbered days to tick off, see plan_rules.js
//
// Workout:  { id, name, icon, days: [0-6], exercises: [Exercise], short, video, minutes, notes, color, log }
//   With no exercises it's one thing to do — a follow-along video, a walk —
//   finished in one tap.
//   short    what a plan's day calls it, blank for the name
//   minutes  how long it runs, for one finished without timing it
//   log      false keeps finishing it from logging anything
// Exercise: { id, name, icon, notes, video, sets, measure, reps, seconds, load, rest, step }
//   measure  "reps" counts reps, "time" times each set, "sets" only ticks them
//   load     "dumbbell" is per hand, "total" the whole bar, "bodyweight" any
//            weight added to the body, "none" has no weight at all
//   rest     seconds after each set; blank takes the board's
//   step     how much the weight goes up once every set was done; blank never
//   start    the weight the first session is done at
// Session:  { id, workout, name, date, startedAt, weights, done, finishes }
//   done     { exerciseId: [Set | null] }, one slot per set
//   finishes every time it was finished, the last one standing unless undone

const QuestRules = require("../quests/rules");

const DAY_MS = 24 * 3600 * 1000;
// Long enough to read a season of progress back; a session is a few hundred
// bytes, so this stays far below the board's size limit.
const KEEP_DAYS = 400;

const DEFAULT_SETTINGS = {
  resetHour:  4,
  unit:       "lbs",
  rest:       90,
  autoFinish: false,
  sound:      true,
  defaults:   { sets: 3, reps: "10", seconds: 30, load: "dumbbell" },
  log:        { event: true, name: "Workout", invoke: "" },
};

const MEASURES = ["reps", "time", "sets"];
const COLORS = ["", "green", "violet", "blue", "amber", "rose"];
const LOADS = ["dumbbell", "total", "bodyweight", "none"];

function emptyBoard() {
  return { version: 1, kind: "trainer", updatedAt: 0, settings: {}, workouts: [], sessions: [] };
}

function settingsOf(board) {
  const own = board?.settings || {};
  return {
    ...DEFAULT_SETTINGS,
    ...own,
    defaults: { ...DEFAULT_SETTINGS.defaults, ...(own.defaults || {}) },
    log:      { ...DEFAULT_SETTINGS.log, ...(own.log || {}) },
  };
}

function today(board, now) {
  return QuestRules.gameDate(now, QuestRules.resetHourOf(board));
}

function dayOf(board, now) {
  return QuestRules.dayKey(today(board, now));
}

function newId(prefix) {
  return QuestRules.newId(prefix);
}

// ------------------------------------------------------------ lookups

function findWorkout(board, id) {
  return (board.workouts || []).find(w => w.id === id) || null;
}

function findExercise(workout, id) {
  return (workout?.exercises || []).find(e => e.id === id) || null;
}

function sessionFor(board, workoutId, date) {
  return (board.sessions || []).find(s => s.workout === workoutId && s.date === date) || null;
}

function ensureSession(board, workout, date) {
  let session = sessionFor(board, workout.id, date);
  if (session) return session;
  session = {
    id:        newId("s"),
    workout:   workout.id,
    name:      workout.name,
    date,
    startedAt: null,
    weights:   {},
    done:      {},
    finishes:  [],
  };
  (board.sessions ||= []).push(session);
  return session;
}

function finishOf(session) {
  const last = (session?.finishes || []).at(-1);
  return last && !last.undone ? last : null;
}

function isFinished(session) {
  return !!finishOf(session);
}

function scheduledOn(workout, date) {
  return !(workout.days || []).length || workout.days.includes(date.getDay());
}

// The workout the page shows: the one picked from the tabs today, else the
// one already going, else the plan's, else the first one scheduled for today.
function workoutFor(board, now, picked, planned = null) {
  const workouts = board.workouts || [];
  const chosen = findWorkout(board, picked);
  if (chosen) return chosen;
  const date = dayOf(board, now);
  const going = workouts.find(w => {
    const session = sessionFor(board, w.id, date);
    return session?.startedAt && !isFinished(session);
  });
  if (going) return going;
  const next = findWorkout(board, planned);
  if (next) return next;
  const day = today(board, now);
  return workouts.find(w => (w.days || []).includes(day.getDay()))
    || workouts.find(w => scheduledOn(w, day))
    || workouts[0]
    || null;
}

// ------------------------------------------------------------ sets

function setCount(exercise) {
  const n = parseInt(exercise?.sets, 10);
  return Number.isFinite(n) && n > 0 ? Math.min(n, 20) : 1;
}

function setsOf(session, exercise) {
  const slots = session?.done?.[exercise.id] || [];
  return Array.from({ length: setCount(exercise) }, (_, i) => slots[i] || null);
}

function progress(workout, session) {
  let done = 0;
  let total = 0;
  (workout?.exercises || []).forEach(exercise => {
    const sets = setsOf(session, exercise);
    total += sets.length;
    done += sets.filter(Boolean).length;
  });
  return { done, total };
}

function hasWeight(exercise) {
  return (exercise?.load || "dumbbell") !== "none";
}

function numberOr(value, fallback) {
  const n = parseFloat(value);
  return Number.isFinite(n) ? n : fallback;
}

// The most recent other day this exercise was done or given a weight: the
// weight it was done at, and whether every set was done at it.
function lastTime(board, exercise, date) {
  const sessions = (board.sessions || []).filter(s => s.date < date);
  for (let i = sessions.length - 1; i >= 0; i -= 1) {
    const session = sessions[i];
    const sets = (session.done?.[exercise.id] || []).filter(Boolean);
    const typed = numberOr(session.weights?.[exercise.id], null);
    if (!sets.length && typed == null) continue;
    const weights = sets.map(s => numberOr(s.weight, null)).filter(w => w != null);
    const weight = weights.length ? Math.max(...weights) : typed;
    const slots = (session.done?.[exercise.id] || []).slice(0, setCount(exercise));
    const complete = slots.length === setCount(exercise) && slots.every(Boolean)
      && sets.every(s => s.reps == null || s.reps >= plannedReps(exercise));
    return { date: session.date, weight, sets: sets.length, complete };
  }
  return null;
}

// What to try next: up a step once every set was done last time, otherwise
// the same again. With no history yet it's the exercise's starting weight.
function suggestion(board, exercise, date) {
  if (!hasWeight(exercise)) return null;
  const last = lastTime(board, exercise, date);
  if (last?.weight == null) {
    const start = numberOr(exercise.start, null);
    return start == null ? null : { weight: start, up: false };
  }
  const step = numberOr(exercise.step, 0);
  if (last.complete && step > 0) return { weight: round(last.weight + step), up: true };
  return { weight: last.weight, up: false };
}

function round(n) {
  return Math.round(n * 100) / 100;
}

// The weight a set tapped now is done at: what was typed today, else what's
// suggested.
function weightFor(board, session, exercise, date) {
  if (!hasWeight(exercise)) return null;
  const typed = numberOr(session?.weights?.[exercise.id], null);
  if (typed != null) return typed;
  return suggestion(board, exercise, date)?.weight ?? null;
}

function plannedReps(exercise) {
  return parseInt(exercise?.reps, 10) || 0;
}

function setWeight(board, workout, exercise, date, value) {
  const session = ensureSession(board, workout, date);
  const n = numberOr(value, null);
  if (n == null) delete session.weights[exercise.id];
  else session.weights[exercise.id] = n;
  // A set done before the weight was typed is the weight being fixed.
  (session.done[exercise.id] || []).forEach(set => {
    if (set && n != null) set.weight = n;
  });
  return session;
}

// A tap on a set: marks it done, or takes it back when it already was. A
// finished workout refuses, since what it logged would no longer match.
// `record` carries what a timed set ran for or reps typed in the set editor.
function toggleSet(board, workout, exercise, index, now, record = {}) {
  const date = dayOf(board, now);
  const session = ensureSession(board, workout, date);
  if (isFinished(session)) return { refused: "finished" };
  if (index < 0 || index >= setCount(exercise)) return { refused: "missing" };
  const slots = (session.done[exercise.id] ||= []);
  if (slots[index]) {
    slots[index] = null;
    trimSlots(session, exercise.id);
    return { undone: true, session };
  }
  session.startedAt ||= now.getTime();
  slots[index] = {
    at:      now.getTime(),
    weight:  weightFor(board, session, exercise, date),
    reps:    record.reps ?? null,
    seconds: record.seconds ?? null,
  };
  return { done: true, session, set: slots[index], all: allDone(workout, session) };
}

// What a set already done was actually done at, as the set editor saves it.
// A blank amount is "as planned".
function editSet(board, workout, exercise, index, now, { reps, seconds, weight }) {
  const session = sessionFor(board, workout.id, dayOf(board, now));
  const set = session?.done?.[exercise.id]?.[index];
  if (!set || isFinished(session)) return false;
  set.reps = numberOr(reps, null);
  set.seconds = numberOr(seconds, null);
  if (hasWeight(exercise)) set.weight = numberOr(weight, null);
  return true;
}

function trimSlots(session, exerciseId) {
  const slots = session.done[exerciseId];
  while (slots.length && !slots.at(-1)) slots.pop();
  if (!slots.length) delete session.done[exerciseId];
}

function allDone(workout, session) {
  const { done, total } = progress(workout, session);
  return total > 0 && done === total;
}

// ------------------------------------------------------------ finishing

function minutesBetween(from, to) {
  return Math.max(1, Math.round((to - from) / 60000));
}

function unitLabel(board, exercise) {
  const unit = settingsOf(board).unit;
  return exercise.load === "bodyweight" ? `+${unit}` : unit;
}

// "Goblet squats 3×10 @ 25 lbs": each exercise that had a set done, as it was
// done, a line each. Sets that differ are listed one by one: "10, 10, 8".
function summary(board, workout, session) {
  return (workout.exercises || []).flatMap(exercise => {
    const sets = setsOf(session, exercise).filter(Boolean);
    if (!sets.length) return [];
    const amounts = sets.map(set => {
      if (exercise.measure === "time") return `${set.seconds ?? exercise.seconds}s`;
      return String(set.reps ?? exercise.reps);
    });
    const same = amounts.every(a => a === amounts[0]);
    const what = (
      exercise.measure === "sets" ? `${sets.length} sets`
        : same ? `${sets.length}×${amounts[0]}`
          : amounts.join(", ")
    );
    const weights = sets.map(s => s.weight).filter(w => w != null);
    const at = weights.length ? ` @ ${Math.max(...weights)} ${unitLabel(board, exercise)}` : "";
    return [`${exercise.name} ${what}${at}`];
  }).join("\n");
}

function isSingle(workout) {
  return !(workout?.exercises || []).length;
}

// Finishes the day's session of `workout`, answering the finish with the
// hooks it fires, or null when there's nothing to finish. One with exercises
// needs a set done unless it's forced. `minutes` is how long it ran when
// that's known better than by the clock.
function finish(board, workout, now, { force = false, minutes: ran = null } = {}) {
  const date = dayOf(board, now);
  const existing = sessionFor(board, workout.id, date);
  if (isFinished(existing)) return null;
  const { done, total } = progress(workout, existing);
  if (!done && !force && !isSingle(workout)) return null;
  const session = existing || ensureSession(board, workout, date);
  const timed = session.startedAt ? minutesBetween(session.startedAt, now.getTime()) : null;
  const minutes = ran ?? timed ?? numberOr(workout.minutes, null);
  const startedAt = session.startedAt || (now.getTime() - ((minutes || 0) * 60000));
  const log = settingsOf(board).log;
  const exercises = summary(board, workout, session);
  const hooks = [];
  const logs = workout.log !== false;
  if (logs && log.event) {
    const data = { source: "trainer" };
    if (minutes != null) data.Duration = minutes;
    if (done) Object.assign(data, { Sets: done, Exercises: exercises });
    hooks.push({
      kind:      "event",
      name:      log.name || "Workout",
      notes:     workout.name,
      timestamp: new Date(startedAt).toISOString(),
      data,
    });
  }
  if (logs && String(log.invoke || "").trim()) {
    hooks.push({
      kind:    "invocation",
      invoke:  log.invoke.trim(),
      data:    { workout: workout.name, minutes, sets: done, total, exercises, action: "finish" },
    });
  }
  const entry = { id: newId("f"), at: now.getTime(), minutes, sets: done, total, summary: exercises, hooks };
  session.name = workout.name;
  session.finishes.push(entry);
  return entry;
}

// "Finished · 20 min · 5/7 sets", leaving out what a finish doesn't have.
function finishText({ minutes, sets, total }) {
  return ["Finished", minutes ? `${minutes} min` : "", total ? `${sets}/${total} sets` : ""].filter(Boolean).join(" · ");
}

// Takes the day's finish back, answering it so its hooks can be reversed.
function reopen(board, workout, now) {
  const session = sessionFor(board, workout.id, dayOf(board, now));
  const entry = finishOf(session);
  if (!entry) return null;
  entry.undone = true;
  return entry;
}

function findFinish(board, id) {
  for (const session of board.sessions || []) {
    const entry = (session.finishes || []).find(f => f.id === id);
    if (entry) return entry;
  }
  return null;
}

function payloadFor(_board, _entry, hook) {
  if (hook.kind === "invocation") return { kind: "invocation", invoke: hook.invoke, data: hook.data };
  return { kind: "event", name: hook.name, notes: hook.notes, timestamp: hook.timestamp, data: hook.data };
}

// Forgets sessions past KEEP_DAYS, and any from an earlier day that never got
// a set or a weight. A finish whose hooks are still on their way stays, so
// the outbox can settle it.
function prune(board, now) {
  const cutoff = QuestRules.dayKey(new Date(today(board, now).getTime() - (KEEP_DAYS * DAY_MS)));
  const date = dayOf(board, now);
  board.sessions = (board.sessions || []).filter(session => {
    const pending = (session.finishes || []).some(f => f.hooks.some(h => !h.state));
    if (pending) return true;
    if (session.date < cutoff) return false;
    const empty = !Object.keys(session.done || {}).length && !Object.keys(session.weights || {}).length
      && !isFinished(session);
    return !(empty && session.date < date);
  });
}

// ------------------------------------------------------------ building

function newWorkout(attrs = {}) {
  return {
    id:        newId("w"),
    name:      "",
    icon:      "",
    days:      [],
    exercises: [],
    short:     "",
    video:     "",
    minutes:   null,
    notes:     "",
    color:     "",
    log:       true,
    ...attrs,
  };
}

function newExercise(board, attrs = {}) {
  const defaults = settingsOf(board).defaults;
  return {
    id:      newId("e"),
    name:    "",
    icon:    "",
    notes:   "",
    video:   "",
    sets:    defaults.sets,
    measure: "reps",
    reps:    defaults.reps,
    seconds: defaults.seconds,
    load:    defaults.load,
    rest:    null,
    step:    null,
    start:   null,
    ...attrs,
  };
}

const LIST_MARK = /^\s*(?:[-*•]|\d+\s*[.)])\s*/;
const SETS_BY = /(\d+)\s*[x×]\s*(amrap|\d+(?:\s*[-–]\s*\d+)?)\s*(s|secs?|seconds|m|mins?|minutes|reps?)?\b/i;
const SETS_OF = /(\d+)\s*sets?(?:\s*(?:of|x|×)\s*(amrap|\d+(?:\s*[-–]\s*\d+)?)\s*(s|secs?|seconds|m|mins?|minutes|reps?)?)?\b/i;
const WEIGHT = /@\s*(\d+(?:\.\d+)?)\s*(?:lbs?|kg)?|(\d+(?:\.\d+)?)\s*(?:lbs?|kg)\b/i;

// One exercise per line, the way a plan reads when it's pasted in:
// "1. Goblet squats 3x10 @ 25", "Plank 3x45s", "Shoulder presses — 3 sets of 8-12".
// Sets and reps left out take the board's defaults; a weight is where the
// first session starts.
function parseQuickAdd(text) {
  return String(text || "").split(/\r?\n/).map(line => parseLine(line)).filter(Boolean);
}

function parseLine(line) {
  let rest = line.replace(LIST_MARK, "");
  const parsed = {};
  const weight = WEIGHT.exec(rest);
  if (weight) {
    parsed.weight = parseFloat(weight[1] ?? weight[2]);
    rest = rest.replace(weight[0], " ");
  }
  const sets = SETS_BY.exec(rest) || SETS_OF.exec(rest);
  if (sets) {
    parsed.sets = Math.max(1, Math.min(20, parseInt(sets[1], 10)));
    const amount = sets[2]?.replace(/\s+/g, "").replace("-", "–");
    const unit = (sets[3] || "").toLowerCase();
    if (amount && /^(s|sec|secs|seconds)$/.test(unit)) {
      Object.assign(parsed, { measure: "time", seconds: parseInt(amount, 10) });
    } else if (amount && /^(m|min|mins|minutes)$/.test(unit)) {
      Object.assign(parsed, { measure: "time", seconds: parseInt(amount, 10) * 60 });
    } else if (amount) {
      Object.assign(parsed, { measure: "reps", reps: /amrap/i.test(amount) ? "AMRAP" : amount });
    }
    rest = rest.replace(sets[0], " ");
  }
  // A dash standing on its own separates; one inside a word ("Bent-over") stays.
  let name = rest.replace(/(^|\s)[—–-]+(?=\s|$)/g, " ");
  name = name.replace(/[:,()]+/g, " ").replace(/\s+/g, " ").trim();
  if (!name) return null;
  return { name, ...parsed };
}

// The exercise's name as icon search words.
function iconQuery(name) {
  return String(name || "").replace(/\d+/g, " ").replace(/\s+/g, " ").trim();
}

const TrainerRules = {
  DEFAULT_SETTINGS, MEASURES, LOADS, COLORS,
  emptyBoard, settingsOf, today, dayOf, newId,
  findWorkout, findExercise, sessionFor, ensureSession, finishOf, isFinished, scheduledOn, workoutFor,
  setCount, setsOf, progress, hasWeight, lastTime, suggestion, weightFor, plannedReps, setWeight,
  toggleSet, editSet, allDone, unitLabel, summary, isSingle, finish, finishText, reopen, findFinish, payloadFor, prune,
  newWorkout, newExercise, parseQuickAdd, iconQuery,
};

if (typeof module !== "undefined" && module.exports) module.exports = TrainerRules;

// Drives the trainer board rules through a real week of training — a pasted
// plan, a session done at a typed weight, the next one stepping up, a set
// taken back, a finish that logs and a reopen that takes it back — and prints
// JSON for trainer_rules_spec.rb.

const path = require("path");

const T = require(path.resolve(
  __dirname, "..", "..", "app", "javascript", "src", "pages", "trainer", "rules.js",
));

// Local wall-clock times; the board's day starts at 4am.
const at = (y, mo, d, h = 12, mi = 0) => new Date(y, mo - 1, d, h, mi);
const MON = at(2026, 11, 23, 17, 0);
const WED = at(2026, 11, 25, 17, 0);

const parsed = T.parseQuickAdd([
  "1. Goblet squats 3x10 @ 25",
  "2. Romanian deadlifts — 3 sets of 8-12",
  "Plank 3x45s",
  "Bent-over rows",
  "- Push-ups 3xAMRAP",
  "Farmer carry 2x1m 50 lbs",
  "",
].join("\n"));

function board() {
  const b = T.emptyBoard();
  const squats = T.newExercise(b, { id: "squat", name: "Goblet squats", sets: 3, reps: "10", start: 25, step: 5 });
  const rows = T.newExercise(b, { id: "row", name: "Bent-over rows", sets: 2, reps: "8", step: 5 });
  const plank = T.newExercise(b, { id: "plank", name: "Plank", sets: 2, measure: "time", seconds: 45, load: "none" });
  b.workouts.push(T.newWorkout({ id: "full", name: "Full-body", days: [1, 3], exercises: [squats, rows, plank] }));
  b.workouts.push(T.newWorkout({ id: "legs", name: "Legs", days: [5], exercises: [] }));
  return b;
}

const b = board();
const full = b.workouts[0];
const [squats, rows, plank] = full.exercises;

// Monday: squats at the starting weight, every set; rows typed at 40, one set short.
const firstSuggestion = T.suggestion(b, squats, "2026-11-23");
const firstTap = T.toggleSet(b, full, squats, 0, MON);
T.toggleSet(b, full, squats, 1, at(2026, 11, 23, 17, 5));
T.toggleSet(b, full, squats, 2, at(2026, 11, 23, 17, 9));
T.toggleSet(b, full, rows, 0, at(2026, 11, 23, 17, 12));
T.setWeight(b, full, rows, "2026-11-23", "40");
const rowWeightFixed = T.sessionFor(b, "full", "2026-11-23").done.row[0].weight;
T.toggleSet(b, full, plank, 0, at(2026, 11, 23, 17, 15), { seconds: 38 });

// A set tapped by mistake and tapped again.
T.toggleSet(b, full, plank, 1, at(2026, 11, 23, 17, 16));
const undone = T.toggleSet(b, full, plank, 1, at(2026, 11, 23, 17, 16));
const slotsAfterUndo = T.sessionFor(b, "full", "2026-11-23").done.plank.length;

// The last squat set went past the plan.
T.editSet(b, full, squats, 2, at(2026, 11, 23, 17, 17), { reps: 12, weight: 25 });

const mondayProgress = T.progress(full, T.sessionFor(b, "full", "2026-11-23"));
b.settings.log = { event: true, name: "Workout", trigger: "workout_logged" };
const finish = T.finish(b, full, at(2026, 11, 23, 17, 42));
const refusedAfterFinish = T.toggleSet(b, full, plank, 1, at(2026, 11, 23, 17, 43)).refused;
const finishAgain = T.finish(b, full, at(2026, 11, 23, 17, 44));
const found = T.findFinish(b, finish.id) === finish;
const payloads = finish.hooks.map(hook => T.payloadFor(b, finish, hook));

const reopened = T.reopen(b, full, at(2026, 11, 23, 17, 50));
const afterReopen = {
  finished: T.isFinished(T.sessionFor(b, "full", "2026-11-23")),
  undone:   reopened === finish && finish.undone === true,
  tap:      !!T.toggleSet(b, full, plank, 1, at(2026, 11, 23, 17, 51)).done,
};
T.finish(b, full, at(2026, 11, 23, 17, 55));

// Wednesday: squats step up, rows don't.
const wednesday = {
  squats:   T.suggestion(b, squats, "2026-11-25"),
  rows:     T.suggestion(b, rows, "2026-11-25"),
  plank:    T.suggestion(b, plank, "2026-11-25"),
  last:     T.lastTime(b, rows, "2026-11-25"),
  tapped:   T.toggleSet(b, full, squats, 0, WED).set.weight,
};

// Every set done, but one short of its reps, isn't ready to go up.
const short = board();
const shortSquats = short.workouts[0].exercises[0];
[0, 1, 2].forEach(i => T.toggleSet(short, short.workouts[0], shortSquats, i, MON));
T.editSet(short, short.workouts[0], shortSquats, 2, MON, { reps: 8, weight: 25 });
const shortSuggestion = T.suggestion(short, shortSquats, "2026-11-25");

// 2am Thursday is still Wednesday's training day.
const lateNight = T.dayOf(b, at(2026, 11, 26, 2, 0));

// Which workout the page opens on.
const fresh = board();
const opensOn = {
  friday:      T.workoutFor(fresh, at(2026, 11, 27, 9), null)?.id,
  tuesday:     T.workoutFor(fresh, at(2026, 11, 24, 9), null)?.id,
  picked:      T.workoutFor(fresh, at(2026, 11, 27, 9), "full")?.id,
  pickedGone:  T.workoutFor(fresh, at(2026, 11, 27, 9), "deleted")?.id,
};
T.toggleSet(fresh, fresh.workouts[1], T.newExercise(fresh, { id: "x" }), 0, at(2026, 11, 27, 9));
opensOn.going = T.workoutFor(fresh, at(2026, 11, 27, 10), null)?.id;
opensOn.pickedOverGoing = T.workoutFor(fresh, at(2026, 11, 27, 10), "full")?.id;

// Old and empty sessions go; one with a hook still on its way stays.
const pruning = board();
pruning.sessions = [
  { id: "old", workout: "full", date: "2025-01-01", done: { squat: [{}] }, weights: {}, finishes: [] },
  { id: "oldPending", workout: "full", date: "2025-01-02", done: { squat: [{}] }, weights: {},
    finishes: [{ id: "f", hooks: [{ kind: "event" }] }] },
  { id: "empty", workout: "full", date: "2026-11-20", done: {}, weights: {}, finishes: [] },
  { id: "kept", workout: "full", date: "2026-11-21", done: { squat: [{}] }, weights: {}, finishes: [] },
  { id: "today", workout: "full", date: "2026-11-25", done: {}, weights: {}, finishes: [] },
];
T.prune(pruning, WED);

console.log(JSON.stringify({
  parsed,
  firstSuggestion,
  firstTap: { weight: firstTap.set.weight, startedAt: T.sessionFor(b, "full", "2026-11-23").startedAt === MON.getTime() },
  rowWeightFixed,
  undone: { undone: !!undone.undone, slots: slotsAfterUndo },
  mondayProgress,
  finish: { minutes: finish.minutes, sets: finish.sets, total: finish.total },
  payloads,
  startedIso: MON.toISOString(),
  refusedAfterFinish,
  finishAgain,
  found,
  afterReopen,
  wednesday,
  shortSuggestion,
  lateNight,
  opensOn,
  pruned: pruning.sessions.map(s => s.id),
}));

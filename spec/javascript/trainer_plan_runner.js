// Drives a trainer board's plan through its days — ticked, caught up, taken
// back, finished set by set — and the video links it plays, and prints JSON
// for trainer_plan_spec.rb.

const path = require("path");

const load = name => require(path.resolve(
  __dirname, "..", "..", "app", "javascript", "src", "pages", "trainer", name,
));
const T = load("rules.js");
const P = load("plan_rules.js");
const { parseVideo } = load("video.js");

const at = (d, h = 9) => new Date(2027, 0, d, h);

function board() {
  const b = T.emptyBoard();
  b.workouts = [
    T.newWorkout({ id: "a", name: "Strength", short: "A", minutes: 20, video: "https://youtu.be/TOXmdZ35CH0" }),
    T.newWorkout({ id: "sets", name: "Gym", exercises: [T.newExercise(b, { id: "x", sets: 1, load: "none" })] }),
    T.newWorkout({ id: "rest", name: "Rest", log: false }),
  ];
  const days = ["a", "rest", "a", "sets"].map((workout, i) => ({ id: `d${i + 1}`, workout }));
  b.plan = { notes: "", sections: [
    { id: "p1", name: "Week 1 · Learn", note: "", days: days.slice(0, 2) },
    { id: "p2", name: "Week 2", note: "", days: days.slice(2) },
  ], done: {} };
  return b;
}
const current = (b, now) => P.currentDay(b, now)?.number;

const b = board();
const out = { startsOn: current(b, at(1)) };
const first = P.tick(b, "d1", at(1));
out.firstHook = first.entry.hooks[0];
out.finishedToday = T.isFinished(T.sessionFor(b, "a", "2027-01-01"));
out.staysToday = current(b, at(1, 20));
out.tomorrow = current(b, at(2));
out.twice = P.tick(b, "d1", at(1));

// A follow-along session has no sets, and tidying up keeps it all the same.
T.prune(b, at(3));
out.keptAfterPrune = b.sessions.length;

const undone = P.untick(b, "d1", at(1, 10));
out.undo = { reversed: undone.entry.id === first.entry.id, progress: P.progress(b), finished: T.isFinished(b.sessions[0]) };

const short = board();
out.fiveMinutes = P.tick(short, "d1", at(1), "five").entry.hooks[0].data.Duration;
out.rested = P.tick(board(), "d1", at(1), "rested").entry;
out.restDayHooks = P.tick(board(), "d2", at(1)).entry.hooks;

// Day 1 taken back a day later keeps the workout it logged.
const later = board();
P.tick(later, "d1", at(1));
out.untickedLater = { entry: P.untick(later, "d1", at(2)).entry, stillLogged: T.isFinished(later.sessions[0]) };

// Skipping day 1 moves the plan on; it comes round again at the end.
const skipped = board();
P.tick(skipped, "d2", at(1));
out.afterSkip = current(skipped, at(2));
P.tick(skipped, "d3", at(2));
P.tick(skipped, "d4", at(3));
out.skippedLast = current(skipped, at(4));

// Finished from the workout's own card, then reopened.
const card = board();
["d1", "d2", "d3"].forEach((id, i) => P.tick(card, id, at(1 + i)));
const gym = card.workouts[1];
T.toggleSet(card, gym, gym.exercises[0], 0, at(5));
const entry = T.finish(card, gym, at(5, 10));
out.ticksDay = P.finished(card, gym, entry, at(5, 10))?.number;
P.reopened(card, T.reopen(card, gym, at(5, 11)));
out.reopenedDone = !!P.doneOf(card, "d4");
out.unfinishable = T.finish(board(), board().workouts[1], at(1));

const built = board();
const copy = P.duplicateSection(built, "p1");
out.copied = { name: copy.name, workouts: copy.days.map(d => d.workout), freshIds: copy.days.every(d => !["d1", "d2"].includes(d.id)) };
P.forgetWorkout(built, "a");
out.withoutA = P.days(built).map(d => d.workout);

out.videos = Object.fromEntries([
  "https://www.youtube.com/watch?v=TOXmdZ35CH0&utm_source=chatgpt.com",
  "youtu.be/TOXmdZ35CH0?t=1m30s",
  "https://m.youtube.com/shorts/TOXmdZ35CH0",
  "https://vimeo.com/76979871",
  "https://example.com/move.mp4",
  "https://example.com/page",
  "javascript:alert(1)",
  "just words",
  "",
].map(url => [url, parseVideo(url)]).map(([url, v]) => [url, v && { kind: v.kind, src: v.src, link: v.link }]));

console.log(JSON.stringify(out));

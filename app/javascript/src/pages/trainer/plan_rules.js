// A trainer board's plan — pure functions over the board blob, no DOM. A plan
// is a run of numbered days in sections, each day pointing at one of the
// board's workouts, ticked off one at a time.
//
//   plan: { notes, sections: [{ id, name, note, days: [{ id, workout }] }], done }
//   done: { dayId: { at, date, level, finish } }
//     level   how much of it was done, one of LEVELS
//     finish  the workout finish the tick made or stands for, if any
//
// Days carry no calendar date: a day missed is just done next.
//
// app/service/trainer_plan.rb ticks a day from the server the same way.

const TrainerRules = require("./rules");

const LEVELS = [
  { key: "full",   label: "All of it", minutes: null },
  { key: "ten",    label: "10 min",    minutes: 10 },
  { key: "five",   label: "5 min",     minutes: 5 },
  { key: "rested", label: "Rested",    minutes: 0 },
];

function levelOf(key) {
  return LEVELS.find(l => l.key === key) || LEVELS[0];
}

function newPlan() {
  return { notes: "", sections: [newSection("Week 1")], done: {} };
}

function newSection(name, days = []) {
  return { id: TrainerRules.newId("p"), name, note: "", days };
}

function newDay(workoutId) {
  return { id: TrainerRules.newId("d"), workout: workoutId };
}

function hasPlan(board) {
  return !!board?.plan?.sections;
}

// Every day in order, numbered from 1 across the sections.
function days(board) {
  let number = 0;
  return (board.plan?.sections || []).flatMap(section => (section.days || []).map(day => {
    number += 1;
    return { ...day, number, section };
  }));
}

function findDay(board, dayId) {
  return days(board).find(d => d.id === dayId) || null;
}

function doneOf(board, dayId) {
  return board.plan?.done?.[dayId] || null;
}

function progress(board) {
  const all = days(board);
  const done = all.filter(d => doneOf(board, d.id)).length;
  return { done, total: all.length, percent: all.length ? Math.round((done / all.length) * 100) : 0 };
}

// The day to do next: the first one after the furthest done, so a skipped day
// never holds the plan back, then any that were skipped.
function nextDay(board) {
  const all = days(board);
  const furthest = all.reduce((last, day, i) => (doneOf(board, day.id) ? i : last), -1);
  return all.slice(furthest + 1)[0] || all.find(d => !doneOf(board, d.id)) || null;
}

// The day the plan is on: the one ticked last today, else the next to do.
function currentDay(board, now) {
  const date = TrainerRules.dayOf(board, now);
  const today = days(board).filter(d => doneOf(board, d.id)?.date === date);
  today.sort((a, b) => doneOf(board, b.id).at - doneOf(board, a.id).at);
  return today[0] || nextDay(board);
}

// Ticks a day off, finishing its workout for today unless that's already done
// or the day was rested. Answers the finish to fire hooks for, if it made one.
function tick(board, dayId, now, level = "full") {
  const day = findDay(board, dayId);
  if (!day || doneOf(board, dayId)) return null;
  const date = TrainerRules.dayOf(board, now);
  const workout = TrainerRules.findWorkout(board, day.workout);
  const { key, minutes } = levelOf(level);
  let finish = null;
  let entry = null;
  if (workout && key !== "rested") {
    finish = TrainerRules.finishOf(TrainerRules.sessionFor(board, workout.id, date));
    if (!finish) {
      entry = TrainerRules.finish(board, workout, now, { force: true, minutes });
      finish = entry;
    }
  }
  (board.plan.done ||= {})[dayId] = { at: now.getTime(), date, level: key, finish: finish?.id || null };
  return { day, entry };
}

// Takes a tick back. What it logged goes too when that was today and no other
// day stands on it; an older workout stays logged.
function untick(board, dayId, now) {
  const record = doneOf(board, dayId);
  if (!record) return null;
  delete board.plan.done[dayId];
  const shared = Object.values(board.plan.done).some(r => r.finish && r.finish === record.finish);
  if (!record.finish || shared || record.date !== TrainerRules.dayOf(board, now)) return { entry: null };
  const entry = TrainerRules.findFinish(board, record.finish);
  if (!entry || entry.undone) return { entry: null };
  entry.undone = true;
  return { entry };
}

// A workout finished set by set is the plan's day done, when it's the one next.
function finished(board, workout, entry, now) {
  const date = TrainerRules.dayOf(board, now);
  const already = days(board).some(d => d.workout === workout.id && doneOf(board, d.id)?.date === date);
  const next = nextDay(board);
  if (already || next?.workout !== workout.id || doneOf(board, next.id)) return null;
  (board.plan.done ||= {})[next.id] = { at: now.getTime(), date, level: "full", finish: entry.id };
  return next;
}

function reopened(board, entry) {
  Object.entries(board.plan?.done || {}).forEach(([dayId, record]) => {
    if (record.finish === entry.id) delete board.plan.done[dayId];
  });
}

function startOver(board) {
  board.plan.done = {};
}

// ------------------------------------------------------------ building

function findSection(board, sectionId) {
  return (board.plan?.sections || []).find(s => s.id === sectionId) || null;
}

// "Week 2 · Repeat" is followed by "Week 3".
function nextName(name) {
  const [, word, number] = /^(.*?)(\d+)/.exec(name || "") || [];
  return number ? `${word}${parseInt(number, 10) + 1}` : "Week";
}

function addSection(board) {
  const sections = board.plan.sections;
  const section = newSection(sections.length ? nextName(sections.at(-1).name) : "Week 1");
  sections.push(section);
  return section;
}

function duplicateSection(board, sectionId) {
  const sections = board.plan.sections;
  const index = sections.findIndex(s => s.id === sectionId);
  if (index < 0) return null;
  const source = sections[index];
  const copy = newSection(nextName(source.name), source.days.map(d => newDay(d.workout)));
  sections.splice(index + 1, 0, copy);
  return copy;
}

function removeSection(board, sectionId) {
  const section = findSection(board, sectionId);
  if (!section) return;
  section.days.forEach(d => { delete board.plan.done?.[d.id]; });
  board.plan.sections = board.plan.sections.filter(s => s.id !== sectionId);
}

function addDay(board, sectionId, workoutId) {
  findSection(board, sectionId)?.days.push(newDay(workoutId));
}

function setDay(board, dayId, workoutId) {
  board.plan.sections.forEach(section => section.days.forEach(day => {
    if (day.id === dayId) day.workout = workoutId;
  }));
}

function removeDays(board, matches) {
  (board.plan?.sections || []).forEach(section => {
    section.days = section.days.filter(day => {
      if (!matches(day)) return true;
      delete board.plan.done?.[day.id];
      return false;
    });
  });
}

function removeDay(board, dayId) {
  removeDays(board, day => day.id === dayId);
}

function forgetWorkout(board, workoutId) {
  removeDays(board, day => day.workout === workoutId);
}

const PlanRules = {
  LEVELS, levelOf, newPlan, hasPlan, days, findDay, findSection, doneOf, progress, nextDay, currentDay,
  tick, untick, finished, reopened, startOver,
  addSection, duplicateSection, removeSection, addDay, setDay, removeDay, forgetWorkout,
};

if (typeof module !== "undefined" && module.exports) module.exports = PlanRules;

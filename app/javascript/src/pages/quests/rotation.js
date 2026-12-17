// Rotation quests — pure functions over the board blob, no DOM, so
// spec/javascript/quest_rotation_runner.js can drive them in node.
//
// A rotation is a set of options that come around: each game day has at most
// one MAIN pick and any number of EXTRAS. A main option comes at most once a
// week (Monday to Sunday, matching the weekly quests), so one already picked
// this week isn't expected again; one that wasn't picked at all last week is
// DUE. An option with a fixed day is that day's pick unless another was
// recorded, and is never due. An extra can turn up on any day alongside the
// main pick.
//
// The item:
//   { kind: "rotation", name, icon, section,
//     options: [{ id, name, icon, slot: "main" | "extra", day: null | 0-6 }] }
// What was picked:
//   board.rotations: { itemId: { "2026-11-09": { main: optionId, extras: [optionId] } } }

import QuestRules from "./rules";

function isRotation(item) {
  return item?.kind === "rotation";
}

const { findOption, fixedDay, mainOn, extrasOn, rotationEntry, isHere, isCancelled } = QuestRules;

function repeatsAnyDay(item) {
  return item?.repeat === "any";
}

function isExtra(option) {
  return option?.slot === "extra";
}

function mondayOf(date) {
  return QuestRules.addDays(date, -((date.getDay() + 6) % 7));
}

function weekDays(date) {
  const monday = mondayOf(date);
  return Array.from({ length: 7 }, (_, i) => QuestRules.addDays(monday, i));
}

function pickedInWeek(board, item, date) {
  const picked = new Set();
  weekDays(date).forEach(day => {
    const main = mainOn(board, item, day);
    if (main) picked.add(main);
    extrasOn(board, item, day).forEach(id => picked.add(id));
  });
  return picked;
}

// Every option with where it stands in the week holding `date`.
function standings(board, item, date) {
  if (repeatsAnyDay(item)) return (item.options || []).map(option => ({ ...option, picked: false, due: false }));
  const thisWeek = pickedInWeek(board, item, date);
  const lastWeek = pickedInWeek(board, item, QuestRules.addDays(mondayOf(date), -7));
  return (item.options || []).map(option => ({
    ...option,
    picked: thisWeek.has(option.id),
    due:    !isExtra(option) && fixedDay(option) == null && !thisWeek.has(option.id) && !lastWeek.has(option.id),
  }));
}

function store(board, item, date, entry) {
  QuestRules.storeRotationDay(board, item.id, QuestRules.dayKey(date), entry);
}

// Tapping an option on a day: a main option becomes that day's pick, or stops
// being it when tapped again; an extra is added or taken off.
function toggle(board, item, date, optionId) {
  const option = findOption(item, optionId);
  if (!option) return false;
  const current = rotationEntry(board, item, date) || {};
  const entry = { main: current.main || null, extras: [...(current.extras || [])], cancelled: current.cancelled || [] };
  if (isExtra(option)) {
    entry.extras = entry.extras.includes(optionId)
      ? entry.extras.filter(id => id !== optionId)
      : [...entry.extras, optionId];
  } else {
    entry.main = mainOn(board, item, date) === optionId ? null : optionId;
  }
  // A cancel belongs to the day the option came; one that came again starts
  // fresh.
  entry.cancelled = entry.cancelled.filter(id => id !== optionId);
  store(board, item, date, entry);
  return true;
}

// Cancels, or brings back, what an option that's here does that day.
function cancel(board, item, date, optionId) {
  if (!findOption(item, optionId) || !isHere(board, item, date, optionId)) return false;
  const current = rotationEntry(board, item, date) || {};
  const cancelled = current.cancelled || [];
  store(board, item, date, {
    main:      current.main || null,
    extras:    [...(current.extras || [])],
    cancelled: cancelled.includes(optionId) ? cancelled.filter(id => id !== optionId) : [...cancelled, optionId],
  });
  return true;
}

// The options here on a day, the main pick first, each with whether it's
// cancelled.
function hereOn(board, item, date) {
  const ids = [mainOn(board, item, date), ...extrasOn(board, item, date)].filter(Boolean);
  return ids.map(id => ({ ...findOption(item, id), cancelled: isCancelled(board, item, date, id) }));
}

// Two weeks is all "due" needs; the rest is kept as long as counts are, and a
// deleted rotation's picks go with it.
function prune(board, today) {
  const cut = QuestRules.dayKey(QuestRules.addDays(today, -60));
  const live = new Set((board.items || []).filter(isRotation).map(i => i.id));
  Object.keys(board.rotations || {}).forEach(itemId => {
    if (!live.has(itemId)) { delete board.rotations[itemId]; return; }
    const days = board.rotations[itemId];
    Object.keys(days).forEach(k => { if (k < cut) delete days[k]; });
    if (!Object.keys(days).length) delete board.rotations[itemId];
  });
}

function newRotation(attrs = {}) {
  return { id: QuestRules.newId("q"), kind: "rotation", name: "", icon: "", section: "", options: [], ...attrs };
}

function newOption(attrs = {}) {
  return { id: QuestRules.newId("o"), name: "", icon: "", slot: "main", day: null, notes: "", rules: [], ...attrs };
}

// The editor's "Fills in" choices, as [value, label]: nothing, or any
// rotation on the board.
function fillChoices(board) {
  const rotations = (board.items || []).filter(isRotation);
  return [["", "Nothing"], ...rotations.map(r => [r.id, r.name || "(unnamed rotation)"])];
}

// What the editor saves for its "Fills in" choice: nothing at all for Nothing.
function readFills(value) {
  return value ? String(value) : undefined;
}

const QuestRotation = {
  isRotation, findOption, isExtra, fixedDay, weekDays, mainOn, extrasOn, standings, toggle, prune,
  newRotation, newOption, repeatsAnyDay, cancel, hereOn, fillChoices, readFills,
};

export default QuestRotation;

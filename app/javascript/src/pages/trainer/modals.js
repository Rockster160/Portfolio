// The trainer's editors: an exercise, a workout, and one set held to say what
// it was actually done at. Each edits a copy and hands it back on Save, so
// Cancel leaves the board as it was.

import TrainerRules from "./rules";
import { formControls, wireDismiss, numberField, bindVideo } from "./forms";
import { bindIconStack } from "../../icon_stack";

// Picked by hand only, never filled in from the name: exercise names match
// the wrong emoji too often for a guess to be worth clearing.
function bindIcon(modal, nameInput) {
  const stack = modal.querySelector("[data-icon-stack]");
  bindIconStack(stack, { searchQuery: () => TrainerRules.iconQuery(nameInput.value) });
  return {
    set: value => stack.__setIconValue(value || "", { silent: true }),
    get: () => stack.__iconValue().trim(),
  };
}

export function setupExerciseModal({ getBoard, onSave, onDelete }) {
  const modal = document.querySelector("[data-exercise-modal]");
  const form = modal.querySelector("[data-exercise-form]");
  const advanced = modal.querySelector("[data-advanced]");
  const deleteBtn = modal.querySelector("[data-exercise-delete]");
  const controls = formControls(form);
  const { field } = controls;
  const video = bindVideo(field("video"), modal.querySelector("[data-video-state]"));
  const icon = bindIcon(modal, field("name"));
  let editing = null;
  let workoutId = null;
  let isNew = false;

  const close = () => modal.classList.add("hidden");
  wireDismiss(modal, close);

  function open(exercise, workout, { isNew: fresh = false } = {}) {
    const board = getBoard();
    const settings = TrainerRules.settingsOf(board);
    editing = exercise;
    workoutId = workout.id;
    isNew = fresh;
    modal.querySelector("[data-exercise-title]").textContent = fresh ? "Add Exercise" : "Edit Exercise";
    deleteBtn.classList.toggle("hidden", fresh);

    field("name").value = exercise.name || "";
    icon.set(exercise.icon);
    field("notes").value = exercise.notes || "";
    video.set(exercise.video);
    field("sets").value = TrainerRules.setCount(exercise);
    field("reps").value = exercise.reps ?? "";
    field("seconds").value = exercise.seconds ?? settings.defaults.seconds;
    field("start").value = exercise.start ?? "";
    field("step").value = exercise.step ?? "";
    field("rest").value = exercise.rest ?? "";
    field("rest").placeholder = String(settings.rest);
    form.querySelectorAll("[data-unit]").forEach(node => { node.textContent = settings.unit; });

    const select = field("workout");
    select.replaceChildren(...(board.workouts || []).map(w => {
      const option = document.createElement("option");
      option.value = w.id;
      option.textContent = w.name || "(unnamed)";
      return option;
    }));
    select.value = workout.id;

    controls.setPills("measure", exercise.measure || "reps");
    controls.setPills("load", exercise.load || settings.defaults.load);
    advanced.open = [exercise.start, exercise.step, exercise.rest].some(v => v != null && v !== "");
    modal.classList.remove("hidden");
    if (fresh) field("name").focus();
  }

  form.addEventListener("submit", e => {
    e.preventDefault();
    const name = field("name").value.trim();
    if (!name) { field("name").focus(); return; }
    if (video.get() === null) { field("video").focus(); return; }
    const exercise = {
      ...editing,
      name,
      icon:    icon.get(),
      notes:   field("notes").value.trim(),
      video:   video.get(),
      sets:    Math.max(1, Math.min(20, numberField(field("sets")) || 1)),
      measure: controls.getPills("measure") || "reps",
      reps:    field("reps").value.trim() || TrainerRules.settingsOf(getBoard()).defaults.reps,
      seconds: Math.max(1, numberField(field("seconds")) || 30),
      load:    controls.getPills("load") || "dumbbell",
      start:   numberField(field("start")),
      step:    numberField(field("step")),
      rest:    numberField(field("rest")),
    };
    close();
    onSave(exercise, { from: workoutId, to: field("workout").value || workoutId, isNew });
  });

  deleteBtn.addEventListener("click", () => {
    if (!window.confirm(`Delete "${editing.name}"? Its past sets stay in History.`)) return;
    close();
    onDelete(editing, workoutId);
  });

  return { open };
}

export function setupWorkoutModal({ onSave, onDelete, onDuplicate }) {
  const modal = document.querySelector("[data-workout-modal]");
  const form = modal.querySelector("[data-workout-form]");
  const controls = formControls(form);
  const { field } = controls;
  const icon = bindIcon(modal, field("name"));
  const video = bindVideo(field("video"), modal.querySelector("[data-video-state]"));
  const deleteBtn = modal.querySelector("[data-workout-delete]");
  const duplicateBtn = modal.querySelector("[data-workout-duplicate]");
  let editing = null;
  let isNew = false;

  const close = () => modal.classList.add("hidden");
  wireDismiss(modal, close);

  function open(workout, { isNew: fresh = false } = {}) {
    editing = workout;
    isNew = fresh;
    modal.querySelector("[data-workout-modal-title]").textContent = fresh ? "Add Workout" : "Edit Workout";
    deleteBtn.classList.toggle("hidden", fresh);
    duplicateBtn.classList.toggle("hidden", fresh);
    field("name").value = workout.name || "";
    icon.set(workout.icon);
    controls.setChips("days", workout.days || []);
    video.set(workout.video);
    field("short").value = workout.short || "";
    field("minutes").value = workout.minutes ?? "";
    field("notes").value = workout.notes || "";
    controls.setPills("color", workout.color || "");
    controls.setPills("log", workout.log === false ? "off" : "on");
    modal.classList.remove("hidden");
    if (fresh) field("name").focus();
  }

  form.addEventListener("submit", e => {
    e.preventDefault();
    const name = field("name").value.trim();
    if (!name) { field("name").focus(); return; }
    if (video.get() === null) { field("video").focus(); return; }
    close();
    onSave({
      ...editing,
      name,
      icon:    icon.get(),
      days:    controls.getChips("days"),
      video:   video.get(),
      short:   field("short").value.trim(),
      minutes: numberField(field("minutes")),
      notes:   field("notes").value.trim(),
      color:   controls.getPills("color"),
      log:     controls.getPills("log") !== "off",
    }, { isNew });
  });

  deleteBtn.addEventListener("click", () => {
    if (!window.confirm(`Delete "${editing.name}", its exercises and its days in the plan? Past workouts stay in History.`)) return;
    close();
    onDelete(editing);
  });

  duplicateBtn.addEventListener("click", () => {
    close();
    onDuplicate(editing);
  });

  return { open };
}

export function setupSetModal({ getBoard, onSave, onUndo }) {
  const modal = document.querySelector("[data-set-modal]");
  const form = modal.querySelector("[data-set-form]");
  const reps = modal.querySelector("[data-set-reps]");
  const weight = modal.querySelector("[data-set-weight]");
  const undoBtn = modal.querySelector("[data-set-undo]");
  let target = null;

  const close = () => { modal.classList.add("hidden"); target = null; };
  wireDismiss(modal, close);

  // `set` is what's recorded, or null for a set not done yet, which Save then
  // marks done at what's typed.
  function open({ workout, exercise, index, set, weightNow }) {
    const board = getBoard();
    target = { workout, exercise, index, done: !!set };
    const timed = exercise.measure === "time";
    modal.querySelector("[data-set-title]").textContent = `${exercise.name} — Set ${index + 1}`;
    modal.querySelector("[data-set-reps-label]").textContent = timed ? "seconds" : "reps";
    reps.value = (timed ? set?.seconds : set?.reps) ?? "";
    reps.placeholder = timed ? String(exercise.seconds) : String(exercise.reps || "");
    const weighted = TrainerRules.hasWeight(exercise);
    modal.querySelector("[data-set-weight-row]").classList.toggle("hidden", !weighted);
    weight.value = (set ? set.weight : weightNow) ?? "";
    modal.querySelector("[data-unit]").textContent = TrainerRules.unitLabel(board, exercise);
    undoBtn.classList.toggle("hidden", !set);
    modal.classList.remove("hidden");
    reps.focus();
  }

  form.addEventListener("submit", e => {
    e.preventDefault();
    const picked = target;
    close();
    if (!picked) return;
    const amount = numberField(reps);
    onSave(picked, {
      reps:    picked.exercise.measure === "time" ? null : amount,
      seconds: picked.exercise.measure === "time" ? amount : null,
      weight:  numberField(weight),
    });
  });

  undoBtn.addEventListener("click", () => {
    const picked = target;
    close();
    if (picked) onUndo(picked);
  });

  return { open };
}

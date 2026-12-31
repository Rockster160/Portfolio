// Trainer board entry. Boots on a trainer board's /quests/:id
// (data-trainer-root) and no-ops on every other page — this module is
// bundled into application.js.
//
// One workout is shown at a time, picked from the tabs above it. Tap a set to
// tick it off (a timed set counts down first), tap it again to take it back,
// hold it to say what it was actually done at. Each set done starts the rest
// timer. Finish logs the workout; Reopen takes the log back. Edit mode makes
// the workout and its exercises editable and draggable. A board with a plan
// (plan_view.js) shows its days above all that.

import TrainerRules from "./rules";
import PlanRules from "./plan_rules";
import { openBoard } from "./board_store";
import { createPlayer } from "./player";
import { createPlanView } from "./plan_view";
import { parseVideo } from "./video";
import { wireDismiss } from "./forms";
import { setupExerciseModal, setupWorkoutModal, setupSetModal } from "./modals";
import { setupSettings, setupHistory } from "./settings";
import { renderIconValue, loadIconPool, onIconPoolChanged } from "../../icon_picker";

const LONG_MS = 550;
const MOVE_THRESHOLD = 8;
const TICK_MS = 250;
const REST_EXTRA_S = 15;
const DAY_FORMAT = { weekday: "short", month: "short", day: "numeric" };

function clock(seconds) {
  const s = Math.max(0, Math.ceil(seconds));
  return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`;
}

function readLocal(key) {
  try { return localStorage.getItem(key); } catch (_e) { return null; }
}

function writeLocal(key, value) {
  try { localStorage.setItem(key, value); } catch (_e) { /* full or blocked */ }
}

function bootTrainer(root) {
  const boardId = root.dataset.boardId;
  const tabsEl = root.querySelector("[data-workout-tabs]");
  const cardEl = root.querySelector("[data-workout-card]");
  const titleEl = root.querySelector("[data-workout-title]");
  const countEl = root.querySelector("[data-progress-text]");
  const barEl = root.querySelector("[data-progress-bar]");
  const metaEl = root.querySelector("[data-session-meta]");
  const listEl = root.querySelector("[data-exercises]");
  const workoutEmptyEl = root.querySelector("[data-workout-empty]");
  const emptyEl = root.querySelector("[data-trainer-empty]");
  const finishBtn = root.querySelector("[data-finish]");
  const reopenBtn = root.querySelector("[data-reopen]");
  const dayEl = root.querySelector("[data-trainer-day]");
  const pendingEl = root.querySelector("[data-pending-hooks]");
  const connDot = root.querySelector("[data-conn-dot]");
  const editBtn = root.querySelector("[data-edit-mode-toggle]");
  const flashEl = document.querySelector("[data-trainer-flash]");
  const exerciseTemplate = root.querySelector('[data-template="exercise"]');
  const restEl = root.querySelector("[data-rest]");
  const workoutVideoBtn = root.querySelector("[data-workout-video]");
  const workoutNotesEl = root.querySelector("[data-workout-notes]");
  const PICKED_KEY = `trainer:picked:${boardId}`;

  const nodes = new Map();
  let editMode = false;
  let dragging = false;
  let sortable = null;
  // "<day>|<workout id>": a workout picked from the tabs holds for the rest of
  // that day, then the day's schedule takes over again.
  let picked = readLocal(PICKED_KEY);
  // Both live on this device only: a rest or a countdown is about the person
  // holding the phone, and a reload simply drops them.
  let rest = null;
  let running = null;
  let flashTimer = null;

  function flash(text, kind = "") {
    if (!flashEl) return;
    flashEl.textContent = text;
    flashEl.className = `chores-flash show ${kind}`.trim();
    clearTimeout(flashTimer);
    flashTimer = setTimeout(() => flashEl.classList.remove("show"), 2200);
  }

  const { store } = openBoard(boardId, {
    onChange: () => render(),
    onError:  msg => flash(msg, "error"),
  });
  const board = () => store.board;
  const settings = () => TrainerRules.settingsOf(board());
  const date = () => TrainerRules.dayOf(board(), new Date());
  const pickedToday = () => {
    const [day, id] = String(picked || "").split("|");
    return day === date() ? id : null;
  };
  const plannedToday = () => PlanRules.currentDay(board(), new Date())?.workout;
  const current = () => TrainerRules.workoutFor(board(), new Date(), pickedToday(), plannedToday());
  const commit = () => store.commit();

  // ------------------------------------------------------------ plan and video

  let watching = false;
  const player = createPlayer(root.querySelector("[data-player]"), {
    onChange: on => { watching = on; render(); },
  });
  const planView = createPlanView(root.querySelector("[data-plan]"), { store, player });

  // ------------------------------------------------------------ sound

  // Made, and woken, on a tap's release: a page can only start audio from a
  // tap, and iOS doesn't count the press itself.
  let audio = null;
  function unlockAudio() {
    if (!settings().sound) return;
    const Context = window.AudioContext || window.webkitAudioContext;
    if (!audio && Context) audio = new Context();
    if (audio?.state === "suspended") audio.resume().catch(() => {});
  }
  function beep(times = 1) {
    if (!settings().sound || !audio) return;
    for (let i = 0; i < times; i += 1) {
      const osc = audio.createOscillator();
      const gain = audio.createGain();
      const start = audio.currentTime + (i * 0.25);
      osc.frequency.value = 880;
      gain.gain.setValueAtTime(0.25, start);
      gain.gain.exponentialRampToValueAtTime(0.001, start + 0.18);
      osc.connect(gain).connect(audio.destination);
      osc.start(start);
      osc.stop(start + 0.2);
    }
  }

  // ------------------------------------------------------------ screen

  // Keeps the screen on while a workout is going, so the phone sitting on a
  // bench doesn't lock between sets.
  let wakeLock = null;
  async function syncWakeLock(on) {
    if (!("wakeLock" in navigator)) return;
    if (on && !wakeLock && document.visibilityState === "visible") {
      try {
        wakeLock = await navigator.wakeLock.request("screen");
        wakeLock.addEventListener("release", () => { wakeLock = null; });
      } catch (_e) { /* refused; the screen just locks as usual */ }
    } else if (!on && wakeLock) {
      wakeLock.release().catch(() => {});
      wakeLock = null;
    }
  }

  // ------------------------------------------------------------ rendering

  function paintIcon(el, value) {
    if (el.dataset.value === (value || "") && el.childNodes.length) return;
    el.dataset.value = value || "";
    el.replaceChildren();
    if (value) renderIconValue(el, value);
    el.classList.toggle("hidden", !value);
  }

  function setText(el, text) {
    if (el.textContent !== text) el.textContent = text;
  }

  function planText(exercise) {
    const sets = TrainerRules.setCount(exercise);
    if (exercise.measure === "time") return `${sets} × ${clock(exercise.seconds || 0)}`;
    if (exercise.measure === "sets") return `${sets} ${sets === 1 ? "set" : "sets"}`;
    return `${sets} × ${exercise.reps || "?"}`;
  }

  function weightLabel(exercise) {
    const unit = settings().unit;
    if (exercise.load === "total") return `Weight (${unit})`;
    if (exercise.load === "bodyweight") return `Added weight (${unit})`;
    return `Weight (${unit} per dumbbell)`;
  }

  function shortDate(key) {
    const [y, m, d] = key.split("-").map(Number);
    return new Date(y, m - 1, d).toLocaleDateString(undefined, DAY_FORMAT);
  }

  function lastText(exercise) {
    const last = TrainerRules.lastTime(board(), exercise, date());
    if (!last) return "";
    const parts = [`Last: ${shortDate(last.date)}`];
    if (last.weight != null) parts.push(`${last.weight} ${TrainerRules.unitLabel(board(), exercise)}`);
    parts.push(last.complete ? "every set" : `${last.sets} of ${TrainerRules.setCount(exercise)} sets`);
    return parts.join(" · ");
  }

  function setLabel(exercise, set, index) {
    const live = running && running.exercise === exercise.id && running.index === index;
    if (live) return clock((running.endsAt - Date.now()) / 1000);
    if (!set) return `Set ${index + 1}`;
    if (exercise.measure === "time" && set.seconds != null) return `✓ ${clock(set.seconds)}`;
    if (set.reps != null) return `✓ ${set.reps} reps`;
    return `✓ Set ${index + 1}`;
  }

  function buildExercise(exercise) {
    const node = exerciseTemplate.content.firstElementChild.cloneNode(true);
    node.dataset.exerciseId = exercise.id;
    return node;
  }

  function patchExercise(node, exercise, number, session, finished) {
    paintIcon(node.querySelector("[data-icon]"), exercise.icon);
    setText(node.querySelector("[data-ex-name]"), `${number}. ${exercise.name}`);
    setText(node.querySelector("[data-ex-plan]"), planText(exercise));
    const notes = node.querySelector("[data-ex-notes]");
    setText(notes, exercise.notes || "");
    notes.classList.toggle("hidden", !exercise.notes);
    node.querySelector("[data-ex-video]").classList.toggle("hidden", !parseVideo(exercise.video));

    const weighted = TrainerRules.hasWeight(exercise);
    const weightRow = node.querySelector("[data-weight-row]");
    weightRow.classList.toggle("hidden", !weighted);
    if (weighted) {
      setText(node.querySelector("[data-weight-label]"), weightLabel(exercise));
      const input = node.querySelector("[data-weight]");
      const typed = session?.weights?.[exercise.id];
      const suggested = TrainerRules.suggestion(board(), exercise, date());
      if (document.activeElement !== input) input.value = typed ?? "";
      input.placeholder = suggested ? String(suggested.weight) : settings().unit;
      input.disabled = finished;
      const chip = node.querySelector("[data-suggest]");
      const offer = suggested?.up && typed == null && !finished;
      chip.classList.toggle("hidden", !offer);
      if (offer) setText(chip, `↑ ${suggested.weight}`);
      chip.title = offer ? "Every set was done last time — up a step" : "";
    }

    const last = node.querySelector("[data-last]");
    const text = lastText(exercise);
    setText(last, text);
    last.classList.toggle("hidden", !text);

    const setsEl = node.querySelector("[data-sets]");
    const sets = TrainerRules.setsOf(session, exercise);
    while (setsEl.children.length > sets.length) setsEl.lastElementChild.remove();
    while (setsEl.children.length < sets.length) {
      const button = document.createElement("button");
      button.type = "button";
      button.className = "trainer-set";
      button.dataset.setIndex = String(setsEl.children.length);
      setsEl.appendChild(button);
    }
    sets.forEach((set, index) => {
      const button = setsEl.children[index];
      const live = running && running.exercise === exercise.id && running.index === index;
      button.classList.toggle("done", !!set);
      button.classList.toggle("running", !!live);
      setText(button, setLabel(exercise, set, index));
    });
  }

  function renderTabs(workouts, workout) {
    const showTabs = workouts.length > 1 || editMode;
    tabsEl.classList.toggle("hidden", !showTabs);
    if (!showTabs) { tabsEl.replaceChildren(); return; }
    const today = TrainerRules.today(board(), new Date());
    const tabs = workouts.map(w => {
      const tab = document.createElement("button");
      tab.type = "button";
      tab.className = "pill trainer-tab";
      tab.dataset.workoutId = w.id;
      tab.classList.toggle("active", w.id === workout?.id);
      tab.classList.toggle("scheduled", (w.days || []).includes(today.getDay()));
      const session = TrainerRules.sessionFor(board(), w.id, date());
      tab.classList.toggle("finished", TrainerRules.isFinished(session));
      if (w.icon) {
        const icon = document.createElement("span");
        icon.className = "trainer-tab-icon";
        renderIconValue(icon, w.icon);
        tab.appendChild(icon);
      }
      tab.appendChild(document.createTextNode(w.name || "(unnamed)"));
      return tab;
    });
    if (editMode) {
      const add = document.createElement("button");
      add.type = "button";
      add.className = "pill trainer-tab trainer-tab-add";
      add.dataset.addWorkout = "1";
      add.textContent = "+ Workout";
      tabs.push(add);
      if (workouts.length && !PlanRules.hasPlan(board())) {
        const plan = add.cloneNode();
        delete plan.dataset.addWorkout;
        plan.dataset.addPlan = "1";
        plan.textContent = "+ Plan";
        tabs.push(plan);
      }
    }
    tabsEl.replaceChildren(...tabs);
  }

  function renderMeta(workout, session, finished) {
    const finish = TrainerRules.finishOf(session);
    if (finished) {
      setText(metaEl, TrainerRules.finishText(finish));
    } else if (session?.startedAt) {
      const at = new Date(session.startedAt).toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" });
      const minutes = Math.max(0, Math.floor((Date.now() - session.startedAt) / 60000));
      setText(metaEl, `Started ${at} · ${minutes} min`);
    } else {
      const past = (board().sessions || []).filter(s => s.workout === workout.id && s.date < date());
      const last = past.filter(TrainerRules.isFinished).at(-1);
      setText(metaEl, last ? `Last done ${shortDate(last.date)}` : "");
    }
    metaEl.classList.toggle("hidden", !metaEl.textContent);
  }

  function render() {
    if (dragging) return;
    const b = board();
    const workouts = b.workouts || [];
    const workout = current();
    renderTabs(workouts, workout);
    emptyEl.classList.toggle("hidden", !!workout);
    // The plan already shows a workout that's one thing to do, Done and all.
    const inPlan = PlanRules.hasPlan(b) && !editMode && !pickedToday() && TrainerRules.isSingle(workout);
    cardEl.classList.toggle("hidden", !workout || inPlan);
    planView.render();

    const day = TrainerRules.today(b, new Date()).toLocaleDateString(undefined, DAY_FORMAT);
    setText(dayEl, day);
    const pending = store.pendingHooks;
    pendingEl.classList.toggle("hidden", !pending);
    pendingEl.textContent = `${pending} pending`;
    if (!workout) { syncWakeLock(watching); return; }

    const session = TrainerRules.sessionFor(b, workout.id, date());
    const finished = TrainerRules.isFinished(session);
    const { done, total } = TrainerRules.progress(workout, session);
    setText(titleEl, workout.name || "(unnamed)");
    const single = TrainerRules.isSingle(workout);
    setText(countEl, single ? (workout.minutes ? `${workout.minutes} min` : "") : `${done}/${total} sets`);
    barEl.parentNode.classList.toggle("hidden", single);
    workoutVideoBtn.classList.toggle("hidden", !parseVideo(workout.video));
    setText(workoutNotesEl, workout.notes || "");
    workoutNotesEl.classList.toggle("hidden", !workout.notes);
    barEl.style.width = total ? `${(done / total) * 100}%` : "0";
    cardEl.classList.toggle("finished", finished);
    renderMeta(workout, session, finished);

    const exercises = workout.exercises || [];
    const described = workout.video || workout.notes || workout.minutes;
    workoutEmptyEl.classList.toggle("hidden", exercises.length > 0 || !!described);
    const seen = new Set();
    const ordered = exercises.map((exercise, i) => {
      let node = nodes.get(exercise.id);
      if (!node) { node = buildExercise(exercise); nodes.set(exercise.id, node); }
      patchExercise(node, exercise, i + 1, session, finished);
      seen.add(exercise.id);
      return node;
    });
    ordered.forEach((node, i) => {
      if (listEl.children[i] !== node) listEl.insertBefore(node, listEl.children[i] || null);
    });
    while (listEl.children.length > ordered.length) listEl.lastElementChild.remove();
    [...nodes.keys()].forEach(id => { if (!seen.has(id)) nodes.delete(id); });

    finishBtn.classList.toggle("hidden", finished);
    finishBtn.disabled = !done && !single;
    setText(finishBtn, single ? "Done" : "Finish workout");
    finishBtn.classList.toggle("ready", done === total);
    reopenBtn.classList.toggle("hidden", !finished);
    syncWakeLock(watching || (!!session?.startedAt && !finished));
    if (editMode) bindSortable();
  }

  // ------------------------------------------------------------ rest

  function startRest(seconds) {
    if (!(seconds > 0)) { stopRest(); return; }
    rest = { endsAt: Date.now() + (seconds * 1000), total: seconds };
    restEl.classList.remove("hidden");
    paintRest();
  }

  function stopRest() {
    rest = null;
    restEl.classList.add("hidden");
  }

  function paintRest() {
    if (!rest) return;
    const left = (rest.endsAt - Date.now()) / 1000;
    if (left <= 0) {
      stopRest();
      navigator.vibrate?.([200, 100, 200]);
      beep(2);
      flash("Rest's up");
      return;
    }
    setText(restEl.querySelector("[data-rest-time]"), clock(left));
    restEl.querySelector("[data-rest-fill]").style.width = `${(left / rest.total) * 100}%`;
  }

  restEl.querySelector("[data-rest-add]").addEventListener("click", () => {
    if (!rest) return;
    rest.endsAt += REST_EXTRA_S * 1000;
    rest.total += REST_EXTRA_S;
    paintRest();
  });
  restEl.querySelector("[data-rest-skip]").addEventListener("click", stopRest);

  function restAfter(exercise) {
    return exercise.rest ?? settings().rest;
  }

  // ------------------------------------------------------------ sets

  function locate(button) {
    const node = button?.closest("[data-exercise-id]");
    const workout = current();
    const exercise = TrainerRules.findExercise(workout, node?.dataset.exerciseId);
    if (!exercise) return null;
    return { workout, exercise, index: parseInt(button.dataset.setIndex, 10) };
  }

  function refuseFinished() {
    flash("Finished — Reopen to change it", "warn");
  }

  // Ticks the set off (or takes it back), then whatever follows a set: the
  // rest timer, and finishing when that was the last one and the board says so.
  function toggle({ workout, exercise, index }, record = {}) {
    const result = TrainerRules.toggleSet(board(), workout, exercise, index, new Date(), record);
    if (result.refused === "finished") { refuseFinished(); return null; }
    if (result.refused) return null;
    if (result.undone) {
      navigator.vibrate?.([10, 40, 10]);
      commit();
      return result;
    }
    navigator.vibrate?.(10);
    commit();
    if (result.all) {
      stopRest();
      if (settings().autoFinish) finishWorkout();
      else flash("Every set done");
    } else {
      startRest(restAfter(exercise));
    }
    return result;
  }

  function startCountdown(target) {
    const seconds = target.exercise.seconds || 30;
    stopRest();
    running = {
      workout:   target.workout.id,
      exercise:  target.exercise.id,
      index:     target.index,
      startedAt: Date.now(),
      endsAt:    Date.now() + (seconds * 1000),
    };
    render();
  }

  // A countdown that reached zero is the set done at full time; one tapped
  // early is done for as long as it ran.
  function endCountdown({ early }) {
    const live = running;
    running = null;
    const workout = TrainerRules.findWorkout(board(), live.workout);
    const exercise = TrainerRules.findExercise(workout, live.exercise);
    if (!exercise) { render(); return; }
    const seconds = early ? Math.round((Date.now() - live.startedAt) / 1000) : null;
    if (!early) { navigator.vibrate?.([200, 100, 200]); beep(1); }
    toggle({ workout, exercise, index: live.index }, { seconds });
  }

  function cancelCountdown() {
    running = null;
    flash("Timer cancelled");
    render();
  }

  function tapSet(target) {
    const session = TrainerRules.sessionFor(board(), target.workout.id, date());
    if (TrainerRules.isFinished(session)) { refuseFinished(); return; }
    const isRunning = running && running.exercise === target.exercise.id && running.index === target.index;
    if (isRunning) { endCountdown({ early: true }); return; }
    const done = TrainerRules.setsOf(session, target.exercise)[target.index];
    if (!done && target.exercise.measure === "time") { startCountdown(target); return; }
    toggle(target);
  }

  function holdSet(target) {
    const isRunning = running && running.exercise === target.exercise.id && running.index === target.index;
    if (isRunning) { cancelCountdown(); return; }
    const session = TrainerRules.sessionFor(board(), target.workout.id, date());
    if (TrainerRules.isFinished(session)) { refuseFinished(); return; }
    const set = TrainerRules.setsOf(session, target.exercise)[target.index];
    navigator.vibrate?.(10);
    setEditor.open({
      ...target,
      set,
      weightNow: TrainerRules.weightFor(board(), session, target.exercise, date()),
    });
  }

  const setEditor = setupSetModal({
    getBoard: board,
    onSave(target, values) {
      const workout = TrainerRules.findWorkout(board(), target.workout.id);
      const exercise = TrainerRules.findExercise(workout, target.exercise.id);
      if (!exercise) return;
      const placed = { workout, exercise, index: target.index };
      const session = TrainerRules.sessionFor(board(), workout.id, date());
      const done = TrainerRules.setsOf(session, exercise)[target.index];
      if (!done && !toggle(placed, values)) return;
      TrainerRules.editSet(board(), workout, exercise, target.index, new Date(), values);
      commit();
    },
    onUndo(target) {
      const session = TrainerRules.sessionFor(board(), target.workout.id, date());
      if (TrainerRules.setsOf(session, target.exercise)[target.index]) toggle(target);
    },
  });

  // ------------------------------------------------------------ gestures

  const press = { pointerId: null, button: null, x: 0, y: 0, moved: false, fired: false, timer: null };
  function resetPress() {
    clearTimeout(press.timer);
    Object.assign(press, { pointerId: null, button: null, moved: false, fired: false, timer: null });
  }

  listEl.addEventListener("pointerdown", e => {
    if (press.pointerId !== null || editMode) return;
    const button = e.target.closest("[data-set-index]");
    if (!button) return;
    Object.assign(press, { pointerId: e.pointerId, button, x: e.clientX, y: e.clientY, moved: false, fired: false });
    press.timer = setTimeout(() => {
      if (!press.button || press.moved) return;
      press.fired = true;
      const target = locate(press.button);
      if (target) holdSet(target);
    }, LONG_MS);
  });
  listEl.addEventListener("pointermove", e => {
    if (press.pointerId !== e.pointerId) return;
    if (Math.hypot(e.clientX - press.x, e.clientY - press.y) > MOVE_THRESHOLD) {
      press.moved = true;
      clearTimeout(press.timer);
    }
  });
  listEl.addEventListener("pointerup", e => {
    if (press.pointerId !== e.pointerId) return;
    const { button, moved, fired } = press;
    resetPress();
    if (button) unlockAudio();
    if (!button || moved || fired) return;
    const target = locate(button);
    if (target) tapSet(target);
  });
  ["pointercancel", "pointerleave"].forEach(evt => {
    listEl.addEventListener(evt, e => { if (press.pointerId === e.pointerId) resetPress(); });
  });
  listEl.addEventListener("contextmenu", e => {
    if (e.target.closest("[data-set-index]")) e.preventDefault();
  });

  // In edit mode the whole exercise is the way into its editor.
  listEl.addEventListener("click", e => {
    const node = e.target.closest("[data-exercise-id]");
    if (!node) return;
    const workout = current();
    const exercise = TrainerRules.findExercise(workout, node.dataset.exerciseId);
    if (!exercise) return;
    if (editMode) {
      if (e.target.closest("[data-ex-handle]")) return;
      exerciseEditor.open(exercise, workout);
      return;
    }
    if (e.target.closest("[data-ex-video]")) {
      player.open({ video: exercise.video, title: exercise.name });
      return;
    }
    if (e.target.closest("[data-suggest]")) {
      const suggested = TrainerRules.suggestion(board(), exercise, date());
      TrainerRules.setWeight(board(), workout, exercise, date(), suggested?.weight);
      commit();
    }
  });

  listEl.addEventListener("input", e => {
    const input = e.target.closest("[data-weight]");
    if (!input) return;
    const workout = current();
    const exerciseId = input.closest("[data-exercise-id]")?.dataset.exerciseId;
    const exercise = TrainerRules.findExercise(workout, exerciseId);
    if (!exercise) return;
    TrainerRules.setWeight(board(), workout, exercise, date(), input.value);
    commit();
  });

  // ------------------------------------------------------------ workouts

  tabsEl.addEventListener("click", e => {
    const tab = e.target.closest("[data-workout-id], [data-add-workout], [data-add-plan]");
    if (!tab) return;
    if (tab.dataset.addPlan) {
      board().plan = PlanRules.newPlan();
      commit();
      return;
    }
    if (tab.dataset.addWorkout) {
      workoutEditor.open(TrainerRules.newWorkout(), { isNew: true });
      return;
    }
    if (editMode && tab.dataset.workoutId === current()?.id) {
      workoutEditor.open(current());
      return;
    }
    pick(tab.dataset.workoutId);
  });

  function pick(workoutId) {
    picked = `${date()}|${workoutId}`;
    writeLocal(PICKED_KEY, picked);
    stopRest();
    running = null;
    render();
  }

  titleEl.addEventListener("click", () => {
    if (editMode && current()) workoutEditor.open(current());
  });
  workoutVideoBtn.addEventListener("click", () => {
    const workout = current();
    if (workout) player.open({ video: workout.video, title: workout.name });
  });

  function finishWorkout() {
    const workout = current();
    if (!workout) return;
    const entry = TrainerRules.finish(board(), workout, new Date());
    if (!entry) return;
    PlanRules.finished(board(), workout, entry, new Date());
    stopRest();
    running = null;
    commit();
    if (entry.hooks.length) store.fireHooks(entry);
    flash(TrainerRules.finishText(entry));
  }

  finishBtn.addEventListener("click", () => {
    const workout = current();
    const session = TrainerRules.sessionFor(board(), workout?.id, date());
    const { done, total } = TrainerRules.progress(workout, session);
    if (done < total && !window.confirm(`Finish with ${done} of ${total} sets done?`)) return;
    finishWorkout();
  });

  reopenBtn.addEventListener("click", () => {
    const workout = current();
    if (!workout) return;
    const entry = TrainerRules.reopen(board(), workout, new Date());
    if (!entry) return;
    PlanRules.reopened(board(), entry);
    if (entry.hooks.length) store.reverseHooks(entry);
    commit();
    flash(entry.hooks.length ? "Reopened — its log was taken back" : "Reopened");
  });

  const workoutEditor = setupWorkoutModal({
    onSave(workout, { isNew }) {
      const b = board();
      const index = (b.workouts ||= []).findIndex(w => w.id === workout.id);
      if (index >= 0) b.workouts[index] = workout;
      else b.workouts.push(workout);
      commit();
      if (isNew) pick(workout.id);
    },
    onDelete(workout) {
      board().workouts = board().workouts.filter(w => w.id !== workout.id);
      PlanRules.forgetWorkout(board(), workout.id);
      commit();
    },
    onDuplicate(workout) {
      const copy = TrainerRules.newWorkout({
        ...workout,
        id:        undefined,
        name:      `${workout.name} (copy)`,
        exercises: (workout.exercises || []).map(e => ({ ...e, id: TrainerRules.newId("e") })),
      });
      copy.id = TrainerRules.newId("w");
      board().workouts.push(copy);
      commit();
      pick(copy.id);
      workoutEditor.open(copy);
    },
  });

  // ------------------------------------------------------------ exercises

  const exerciseEditor = setupExerciseModal({
    getBoard: board,
    // Saved in place, or onto the end of the workout it was moved to.
    onSave(exercise, { from, to, isNew }) {
      const b = board();
      const source = TrainerRules.findWorkout(b, from);
      const target = TrainerRules.findWorkout(b, to) || source;
      if (!target) return;
      const index = (source?.exercises || []).findIndex(e => e.id === exercise.id);
      if (target === source && index >= 0) {
        source.exercises[index] = exercise;
      } else {
        if (index >= 0) source.exercises.splice(index, 1);
        (target.exercises ||= []).push(exercise);
      }
      commit();
      if (isNew) flash("Added");
      else if (target !== source) flash(`Moved to ${target.name}`);
    },
    onDelete(exercise, workoutId) {
      const workout = TrainerRules.findWorkout(board(), workoutId);
      if (!workout) return;
      workout.exercises = workout.exercises.filter(e => e.id !== exercise.id);
      commit();
    },
  });

  // The first exercise added to an empty board makes its first workout,
  // named after the board.
  function ensureWorkout() {
    const existing = current();
    if (existing) return existing;
    const name = root.querySelector("[data-trainer-name]").textContent.trim() || "Workout";
    const workout = TrainerRules.newWorkout({ name });
    (board().workouts ||= []).push(workout);
    picked = `${date()}|${workout.id}`;
    writeLocal(PICKED_KEY, picked);
    return workout;
  }

  const quickModal = root.querySelector("[data-quick-modal]");
  const quickForm = quickModal.querySelector("[data-quick-form]");
  const quickText = quickModal.querySelector("[data-quick-text]");
  const closeQuick = () => quickModal.classList.add("hidden");
  wireDismiss(quickModal, closeQuick);

  // Exercises are added without an icon: names like "presses" or "flys" match
  // the wrong emoji far more often than the right one. The editor has a picker.
  // A timed exercise carries no weight unless the line gave it one.
  function drafts() {
    return TrainerRules.parseQuickAdd(quickText.value).map(({ weight, ...attrs }) => {
      const load = attrs.measure === "time" && weight == null ? { load: "none" } : {};
      return TrainerRules.newExercise(board(), { ...attrs, ...load, start: weight ?? null });
    });
  }

  root.querySelector("[data-add-exercise]").addEventListener("click", () => {
    quickText.value = "";
    const workout = current();
    setText(quickModal.querySelector("[data-quick-title]"), workout ? `Add to ${workout.name}` : "Add Exercises");
    quickModal.classList.remove("hidden");
    quickText.focus();
  });

  quickForm.addEventListener("submit", e => {
    e.preventDefault();
    const added = drafts();
    if (!added.length) { quickText.focus(); return; }
    closeQuick();
    const workout = ensureWorkout();
    (workout.exercises ||= []).push(...added);
    commit();
    flash(added.length === 1 ? "Added" : `Added ${added.length} exercises`);
  });

  quickModal.querySelector("[data-quick-advanced]").addEventListener("click", () => {
    const [draft] = drafts();
    closeQuick();
    const workout = ensureWorkout();
    commit();
    exerciseEditor.open(draft || TrainerRules.newExercise(board()), workout, { isNew: true });
  });

  // ------------------------------------------------------------ edit mode

  function bindSortable() {
    if (sortable || typeof window.Sortable === "undefined") return;
    sortable = window.Sortable.create(listEl, {
      handle: "[data-ex-handle]",
      animation: 150, ghostClass: "sortable-ghost", chosenClass: "sortable-chosen", dragClass: "sortable-drag",
      forceFallback: true, fallbackOnBody: true, fallbackTolerance: 0,
      onStart: () => { dragging = true; },
      onEnd: persistOrder,
    });
  }

  function persistOrder() {
    dragging = false;
    const workout = current();
    if (!workout) return;
    const order = Array.from(listEl.children).map(node => node.dataset.exerciseId);
    workout.exercises = order.map(id => TrainerRules.findExercise(workout, id)).filter(Boolean);
    commit();
  }

  function setEditMode(on) {
    editMode = on;
    editBtn.classList.toggle("active", on);
    root.classList.toggle("edit-mode", on);
    planView.setEditing(on);
    if (!on) { sortable?.destroy(); sortable = null; }
    render();
  }
  editBtn.addEventListener("click", () => setEditMode(!editMode));

  setupSettings({ root, getBoard: board, commit, flash });
  setupHistory({ root, getBoard: board });

  // ------------------------------------------------------------ liveness

  function syncConn() {
    connDot?.classList.toggle("offline", !navigator.onLine);
    if (connDot) connDot.title = navigator.onLine ? "Online" : "Offline";
  }
  window.addEventListener("online", syncConn);
  window.addEventListener("offline", syncConn);
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "visible") render();
  });

  // The rest and the countdown tick fast; the elapsed minutes and the day
  // rolling over ride along.
  let lastPaint = 0;
  setInterval(() => {
    paintRest();
    if (running && Date.now() >= running.endsAt) { endCountdown({ early: false }); return; }
    if (running || Date.now() - lastPaint > 30000) {
      lastPaint = Date.now();
      render();
    }
  }, TICK_MS);

  // A `hicon:` icon is a pointer into the household's uploads; paint the
  // icons again once those are known, and whenever they change.
  const repaintIcons = () => {
    nodes.forEach(node => { node.querySelector("[data-icon]").dataset.value = ""; });
    render();
  };
  loadIconPool().then(repaintIcons);
  onIconPoolChanged(repaintIcons);

  syncConn();
  render();
  store.pull();
  store.flush();
}

function boot() {
  const root = document.querySelector("[data-trainer-root]");
  if (root && !root.dataset.booted) {
    root.dataset.booted = "1";
    bootTrainer(root);
  }
}

if (document.readyState === "loading") {
  document.addEventListener("DOMContentLoaded", boot);
} else {
  boot();
}

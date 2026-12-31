// A trainer board's plan, drawn the same on the trainer page and in a card in
// a Familiar thread: the day it's on with its video and a Done button, every
// day as a tile, the videos, and the plan's notes.
//
// Tapping a tile marks its day done, or takes that back; tapping the name
// under the number plays its video; holding it brings the day up top.
// While editing, the workouts become a brush: pick one, then tap days.

import TrainerRules from "./rules";
import PlanRules from "./plan_rules";
import { parseVideo } from "./video";
import { createPlayer } from "./player";
import { renderMarkdown, escapeHtml, escapeAttr } from "../familiar/markdown";
import { hydrateInlineIcons } from "../../icon_picker";

const HOLD_MS = 500;
const MOVE_THRESHOLD = 8;
const REMOVE = "remove";

const shortOf = workout => workout?.short || workout?.name || "?";
const tint = workout => (workout?.color ? ` tint-${escapeAttr(workout.color)}` : "");

export function createPlanView(el, { store, player: sharedPlayer = null, onChange } = {}) {
  el.classList.add("workout-plan");
  el.innerHTML = `
    ${sharedPlayer ? "" : '<div class="wp-player hidden" data-player></div>'}
    <div data-part="now"></div>
    <div data-part="progress"></div>
    <div data-part="sections"></div>
    <div data-part="legend"></div>
    <div class="wp-notes" data-part="notes"></div>`;
  const player = sharedPlayer || createPlayer(el.querySelector("[data-player]"));
  const part = name => el.querySelector(`[data-part="${name}"]`);
  const board = () => store.board;
  const workoutOf = day => TrainerRules.findWorkout(board(), day?.workout);

  let editing = false;
  let brush = null;
  let held = null;
  let typing = false;

  // Only what changed is redrawn, and never the part being typed in.
  function paint(name, html) {
    const node = part(name);
    if (node.painted === html || (node.contains(document.activeElement) && document.activeElement.matches("input, textarea"))) return;
    node.painted = html;
    node.innerHTML = html;
    hydrateInlineIcons(node);
  }

  // ------------------------------------------------------------ drawing

  function shownDay() {
    return (held && PlanRules.findDay(board(), held)) || PlanRules.currentDay(board(), new Date());
  }

  function nowHtml() {
    const day = shownDay();
    const workout = workoutOf(day);
    if (editing || !day || !workout) return "";
    const done = PlanRules.doneOf(board(), day.id);
    const video = parseVideo(workout.video);
    const { total } = PlanRules.progress(board());
    const picture = video?.thumb ? ` style="background-image:url('${escapeAttr(video.thumb)}')"` : "";
    const play = video ? `<button type="button" class="wp-thumb" data-play="${escapeAttr(workout.id)}"${picture}
      aria-label="Play ${escapeAttr(workout.name)}"><span class="wp-thumb-icon">▶</span></button>` : "";
    const level = done && done.level !== "full" ? ` · ${PlanRules.levelOf(done.level).label}` : "";
    // A day that logs nothing has nothing to do less of.
    const levels = done || workout.log === false ? "" : PlanRules.LEVELS.slice(1).map(l => (
      `<button type="button" class="wp-level" data-tick="${escapeAttr(day.id)}" data-level="${l.key}">${l.label}</button>`
    )).join("");
    const meta = [workout.minutes ? `${workout.minutes} min` : "", workout.notes].filter(Boolean).join(" · ");
    return `
      <div class="wp-now">
        ${play}
        <div class="wp-now-body">
          <div class="wp-now-day">Day ${day.number} of ${total} · ${escapeHtml(day.section.name)}</div>
          <div class="wp-now-name">${escapeHtml(workout.name)}</div>
          ${meta ? `<div class="wp-now-meta">${escapeHtml(meta)}</div>` : ""}
          <div class="wp-now-actions">
            <button type="button" class="wp-done${done ? " done" : ""}" data-toggle="${escapeAttr(day.id)}"
              aria-pressed="${!!done}">${done ? `✓ Done${level}` : "Done"}</button>
            ${levels}
          </div>
        </div>
      </div>`;
  }

  function progressHtml() {
    const { done, total, percent } = PlanRules.progress(board());
    if (!total) return "";
    const over = done > 0 ? '<button type="button" class="wp-link" data-start-over>Start over</button>' : "";
    return `
      <div class="wp-progress">
        <span class="wp-progress-count">${done}/${total} days</span>
        ${done === total || editing ? over : ""}
        <span class="wp-progress-percent">${percent}%</span>
      </div>
      <div class="wp-bar"><div class="wp-bar-fill" style="width:${percent}%"></div></div>`;
  }

  function tileHtml(day, current) {
    const workout = workoutOf(day);
    const done = PlanRules.doneOf(board(), day.id);
    const label = escapeHtml(shortOf(workout));
    const classes = `wp-day${tint(workout)}${done ? " done" : ""}${day.id === current?.id ? " current" : ""}`;
    const id = escapeAttr(day.id);
    const about = escapeAttr(`Day ${day.number}, ${workout?.name || ""}`);
    if (editing) {
      return `<div class="${classes}"><button type="button" class="wp-day-main" data-paint="${id}" aria-label="${about}">
        <span class="wp-day-number">${day.number}</span><span class="wp-day-label">${label}</span></button></div>`;
    }
    const video = parseVideo(workout?.video);
    const number = done ? "✓" : day.number;
    return `<div class="${classes}" data-day="${id}">
      <button type="button" class="wp-day-main" data-toggle="${id}" aria-pressed="${!!done}" aria-label="${about}">
        <span class="wp-day-number">${number}</span>${video ? "" : `<span class="wp-day-label">${label}</span>`}
      </button>
      ${video ? `<button type="button" class="wp-day-play" data-play="${escapeAttr(workout.id)}"
        aria-label="Play ${escapeAttr(workout.name)}">${label}</button>` : ""}
    </div>`;
  }

  function sectionsHtml() {
    const current = PlanRules.currentDay(board(), new Date());
    const all = PlanRules.days(board());
    const sections = board().plan.sections.map(section => {
      const id = escapeAttr(section.id);
      const tiles = all.filter(d => d.section.id === section.id).map(d => tileHtml(d, current)).join("");
      const head = editing ? `
        <div class="wp-section-edit" data-section="${id}">
          <input type="text" data-section-field="name" value="${escapeAttr(section.name)}" aria-label="Section name"
            autocomplete="off" data-1p-ignore="true" data-lpignore="true">
          <button type="button" class="wp-link" data-duplicate-section="${id}">Copy</button>
          <button type="button" class="wp-link" data-remove-section="${id}">Delete</button>
          <input type="text" data-section-field="note" value="${escapeAttr(section.note)}" aria-label="Section note"
            placeholder="Note" autocomplete="off" data-1p-ignore="true" data-lpignore="true">
        </div>` : `
        <div class="wp-section-name">${escapeHtml(section.name)}</div>
        ${section.note && current?.section.id === section.id ? `<div class="wp-section-note">${escapeHtml(section.note)}</div>` : ""}`;
      const add = editing ? `<div class="wp-day add"><button type="button" class="wp-day-main" data-add-day="${id}"
        aria-label="Add a day">+</button></div>` : "";
      return `<div class="wp-section">${head}<div class="wp-days">${tiles}${add}</div></div>`;
    });
    if (editing) {
      sections.push('<button type="button" class="wp-link" data-add-section>+ Section</button>');
      sections.push('<button type="button" class="wp-link" data-remove-plan>Delete plan</button>');
    }
    return sections.join("");
  }

  function legendHtml() {
    const used = new Set(PlanRules.days(board()).map(d => d.workout));
    const workouts = (board().workouts || []).filter(w => editing || (used.has(w.id) && parseVideo(w.video)));
    const pills = workouts.map(w => {
      const label = w.short && w.short !== w.name ? `${w.short} · ${w.name}` : w.name;
      const action = editing ? `data-brush="${escapeAttr(w.id)}"` : `data-play="${escapeAttr(w.id)}"`;
      const active = editing && brush === w.id ? " active" : "";
      return `<button type="button" class="wp-pill${tint(w)}${active}" ${action}>${editing ? "" : "▶ "}${escapeHtml(label)}</button>`;
    });
    if (editing) {
      const active = brush === REMOVE ? " active" : "";
      pills.push(`<button type="button" class="wp-pill${active}" data-brush="${REMOVE}">Remove day</button>`);
    }
    return pills.length ? `<div class="wp-legend">${pills.join("")}</div>` : "";
  }

  function notesHtml() {
    const notes = board().plan.notes || "";
    if (!editing) return notes ? renderMarkdown(notes) : "";
    return `<label class="wp-notes-edit">Notes
      <textarea class="emoji-autocomplete" data-plan-notes rows="6">${escapeHtml(notes)}</textarea></label>`;
  }

  function render() {
    if (typing) return;
    const shown = PlanRules.hasPlan(board());
    el.classList.toggle("hidden", !shown);
    if (!shown) return;
    if (editing && brush !== REMOVE && !TrainerRules.findWorkout(board(), brush)) {
      brush = board().workouts?.[0]?.id || null;
    }
    el.classList.toggle("editing", editing);
    paint("now", nowHtml());
    paint("progress", progressHtml());
    paint("sections", sectionsHtml());
    paint("legend", legendHtml());
    paint("notes", notesHtml());
  }

  // ------------------------------------------------------------ doing

  function commit() {
    store.commit();
    onChange?.();
  }

  function toggle(dayId, level) {
    const now = new Date();
    const record = PlanRules.doneOf(board(), dayId);
    const earlier = record && record.date !== TrainerRules.dayOf(board(), now);
    if (earlier && !window.confirm(`Mark day ${PlanRules.findDay(board(), dayId).number} not done?`)) return;
    navigator.vibrate?.(10);
    held = null;
    const result = record ? PlanRules.untick(board(), dayId, now) : PlanRules.tick(board(), dayId, now, level);
    commit();
    if (!result?.entry?.hooks.length) return;
    if (record) store.reverseHooks(result.entry);
    else store.fireHooks(result.entry);
    if (record) commit();
  }

  function play(workoutId) {
    const workout = TrainerRules.findWorkout(board(), workoutId);
    if (workout) player.open({ video: workout.video, title: workout.name });
  }

  function paintDay(dayId) {
    if (brush === REMOVE) PlanRules.removeDay(board(), dayId);
    else if (brush) PlanRules.setDay(board(), dayId, brush);
    commit();
  }

  const ACTIONS = {
    toggle:           id => toggle(id),
    tick:             (id, node) => toggle(id, node.dataset.level),
    play,
    paint:            paintDay,
    brush:            id => { brush = id; render(); },
    addDay:           id => { if (brush && brush !== REMOVE) { PlanRules.addDay(board(), id, brush); commit(); } },
    addSection:       () => { PlanRules.addSection(board()); commit(); },
    duplicateSection: id => { PlanRules.duplicateSection(board(), id); commit(); },
    removeSection:    id => {
      const section = PlanRules.findSection(board(), id);
      if (section.days.length && !window.confirm(`Delete "${section.name}" and its days?`)) return;
      PlanRules.removeSection(board(), id);
      commit();
    },
    startOver:        () => {
      if (!window.confirm("Clear every tick and start again from day 1? Past workouts stay in History.")) return;
      PlanRules.startOver(board());
      commit();
    },
    removePlan:       () => {
      if (!window.confirm("Delete the plan and its ticks? The workouts and History stay.")) return;
      delete board().plan;
      commit();
    },
  };

  const press = { timer: null, fired: false, x: 0, y: 0 };
  el.addEventListener("pointerdown", e => {
    press.fired = false;
    clearTimeout(press.timer);
    const tile = e.target.closest("[data-day]");
    if (!tile) return;
    Object.assign(press, { x: e.clientX, y: e.clientY });
    press.timer = setTimeout(() => {
      press.fired = true;
      held = tile.dataset.day;
      navigator.vibrate?.(10);
      render();
      part("now").scrollIntoView({ block: "nearest", behavior: "smooth" });
    }, HOLD_MS);
  });
  el.addEventListener("pointermove", e => {
    if (Math.hypot(e.clientX - press.x, e.clientY - press.y) > MOVE_THRESHOLD) clearTimeout(press.timer);
  });
  ["pointerup", "pointercancel", "pointerleave"].forEach(type => {
    el.addEventListener(type, () => clearTimeout(press.timer));
  });
  el.addEventListener("contextmenu", e => { if (e.target.closest("[data-day]")) e.preventDefault(); });

  el.addEventListener("click", e => {
    if (press.fired) { press.fired = false; return; }
    const button = e.target.closest("button");
    const name = button && Object.keys(ACTIONS).find(key => key in button.dataset);
    if (name) ACTIONS[name](button.dataset[name], button);
  });

  el.addEventListener("change", e => {
    const field = e.target.dataset.sectionField;
    if (field) {
      const section = PlanRules.findSection(board(), e.target.closest("[data-section]").dataset.section);
      if (!section) return;
      section[field] = e.target.value.trim();
    } else if ("planNotes" in e.target.dataset) {
      board().plan.notes = e.target.value;
    } else {
      return;
    }
    // The field already shows it, and a redraw here would take away the button
    // whose press is what ended the typing.
    typing = true;
    commit();
    typing = false;
  });

  function setEditing(on) {
    editing = on;
    held = null;
    render();
  }

  return { render, setEditing, shownDay };
}

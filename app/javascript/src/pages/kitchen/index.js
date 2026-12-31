// The kitchen wall tablet (/kitchen), a portrait screen in two halves: the
// recipes on top, as cards with the pinned ones on tabs, and below them the
// running timers, the quick timers and the kitchen's own Home Assistant
// buttons, drawn as the Hearths draw theirs.
//
// It opens from the kept copy with no connection, drawing from the newer of
// the page's own data and the last data saved on the device, and its timers
// never need the server (see ./timers.js). A button calls Home Assistant
// straight from the tablet's app; only without that does it go through the
// server.
import {
  appInfo,
  durableStorage,
  hassCall,
  hassConnected,
  hassStates,
  hassWatch,
  inHearthApp,
  onApp,
  setIdle,
  setSoftOff,
} from "../../support/hearth_app";
import { startTimerSound, stopTimerSound, armAudioWarmup } from "../timers/audio";
import { Monitor } from "../dashboard/cells/monitor";
import { initReloadCountdown, updateWanted } from "../familiar/reload_countdown";
import { pageReady } from "../familiar/reload_preflight";
import { iconNode } from "../familiar/chore_hearth";
import { rowHandle, sortableRows } from "../familiar/hearth_spell_buttons";
import { bindIconStack, IconPool } from "../../icon_stack";
import { createKitchenTimers } from "./timers";
import { parseDuration, formatDurationShort } from "../timers/duration";
import { DURATION_PLACEHOLDER, durationRead } from "../familiar/ritual_step";
import {
  backdropDismiss,
  clock,
  holdPin,
  idlePinned,
  dealFrom,
  energyKey,
  isIdle,
  lengthLabel,
  menuEnergy,
  pinsAfterSleep,
  releasePins,
  rollStaysPut,
  remainingMs,
  reorder,
  shownMeals,
  shownRecipe,
  softOffDue,
  tabOrder,
  takeSent,
  timerState,
  togglePin,
} from "./logic";

const BOARD_KEY = "kitchen.board";
const WHOSE_KEY = "kitchen.whose";
const TABS_KEY = "kitchen.recipe_tabs";
const PLACES_KEY = "kitchen.recipe_places";
const SENT_KEY = "kitchen.sent";
const TAKEN_KEY = "kitchen.sent_taken";
const MENU_ENERGY_KEY = "kitchen.menu_energy";
const MENU_PENDING_KEY = "kitchen.menu_pending";
// The Menu tab's place among the recipe tabs, where a recipe's id would be.
const MENU_TAB = "menu";
const MEAL_NAMES = { breakfast: "Breakfast", lunch: "Lunch", dinner: "Dinner", snack: "Snack" };
// Used until a board arrives with the levels the server knows.
const ENERGY_CHOICES = [
  { level: 1, label: "Low" },
  { level: 2, label: "Medium" },
  { level: 3, label: "High" },
];
const HOLD_MS = 550;
const TICK_MS = 500;
// How long a button waits on Home Assistant before it's marked as not done.
const PRESS_TIMEOUT_MS = 6000;
const ADJUSTMENTS = [
  { label: "−5m", seconds: -300 },
  { label: "−1m", seconds: -60 },
  { label: "−30s", seconds: -30 },
  { label: "+30s", seconds: 30 },
  { label: "+1m", seconds: 60 },
  { label: "+5m", seconds: 300 },
];
// What the new-timer sheet's buttons add or take away, no keyboard needed.
const CUSTOM_STEPS = [
  { label: "1m", seconds: 60 },
  { label: "5m", seconds: 300 },
  { label: "30m", seconds: 1800 },
  { label: "1h", seconds: 3600 },
];
const CUSTOM_MOST = 24 * 3600;
// A held step button repeats: first after this long, then this often.
const REPEAT_AFTER_MS = 450;
const REPEAT_EVERY_MS = 140;
const TIMER_COLOR = "#FF9F43";
const QUICK_COLOR = "#5AA9FF";
const BUTTON_COLORS = ["#F5B83D", "#FF8A5B", "#F25F7A", "#B27CF2", "#5AA9FF", "#2EC4B6", "#7BD389", "#94A3B8"];
// A button with no icon of its own wears its kind's.
const DOMAIN_ICONS = {
  light:         "ti-mdi-lightbulb",
  switch:        "ti-mdi-power_plug",
  fan:           "ti-mdi-fan",
  input_boolean: "ti-mdi-toggle_switch",
  cover:         "ti-mdi-blinds",
  scene:         "ti-mdi-palette",
  script:        "ti-mdi-play",
};

function el(tag, attrs = {}, children = []) {
  const node = document.createElement(tag);
  Object.entries(attrs).forEach(([key, value]) => {
    if (value == null || value === false) return;
    if (key === "text") node.textContent = value;
    else if (key === "html") node.innerHTML = value;
    else if (key === "class") node.className = value;
    else if (key.startsWith("on")) node.addEventListener(key.slice(2), value);
    else node.setAttribute(key, value === true ? "" : value);
  });
  (Array.isArray(children) ? children : [children]).forEach((child) => {
    if (child == null || child === false) return;
    node.appendChild(typeof child === "string" ? document.createTextNode(child) : child);
  });
  return node;
}

function icon(name) {
  return el("i", { class: `ti ${name}`, "aria-hidden": "true" });
}

function readJson(storage, key, fallback) {
  try {
    const value = JSON.parse(storage.getItem(key) || "null");
    return value ?? fallback;
  } catch (_) {
    return fallback;
  }
}

function csrfToken() {
  return document.querySelector("meta[name='csrf-token']")?.content || "";
}

async function send(url, { method = "GET", body = null } = {}) {
  const res = await fetch(url, {
    method,
    credentials: "same-origin",
    headers:     {
      "Accept":       "application/json",
      "Content-Type": "application/json",
      "X-CSRF-Token": csrfToken(),
    },
    body:        body ? JSON.stringify(body) : null,
  });
  const data = res.status === 204 ? {} : await res.json().catch(() => ({}));
  if (!res.ok) {
    const error = new Error(data.error || `The server said ${res.status}.`);
    error.status = res.status;
    throw error;
  }
  return data;
}

function boot() {
  const app = document.querySelector("[data-kitchen]");
  if (!app) return;

  const storage = durableStorage();
  const now = () => Date.now();
  // /kitchen/settings, on a phone or a computer: the settings alone, and no
  // part in the kitchen itself.
  const managing = app.dataset.manage === "true";

  // ---- data ---------------------------------------------------------------

  // The page's own data, or the last saved on the device when that's newer: a
  // kept copy of the page carries whatever it held when it was kept.
  function startingBoard() {
    let rendered = {};
    try {
      rendered = JSON.parse(document.getElementById("kitchen-bootstrap")?.textContent || "{}");
    } catch (_) {}
    const saved = readJson(storage, BOARD_KEY, null);
    if (saved && Date.parse(saved.saved_at) > Date.parse(rendered.saved_at || 0)) return saved;
    return rendered;
  }

  let board = startingBoard();
  storage.setItem(BOARD_KEY, JSON.stringify(board));

  function keepBoard(changes) {
    board = { ...board, ...changes, saved_at: new Date().toISOString() };
    storage.setItem(BOARD_KEY, JSON.stringify(board));
  }

  // The server answers every change to the pad with the whole of it.
  function keepPad(saved) {
    keepBoard({ quick_timers: saved.quick_timers, buttons: saved.buttons, pad_order: saved.pad_order });
  }

  // Quick timers and buttons in the one order they were dragged into; a copy
  // of the board from before there was one has the timers first.
  function padItems() {
    const order = board.pad_order || [];
    const rank = (key) => (order.includes(key) ? order.indexOf(key) : order.length);
    return [
      ...(board.quick_timers || []).map((quick) => ({ key: `quick:${quick.id}`, quick })),
      ...(board.buttons || []).map((button) => ({ key: `button:${button.id}`, button })),
    ].sort((a, b) => rank(a.key) - rank(b.key));
  }

  async function refreshBoard() {
    try {
      const res = await fetch(app.dataset.dataUrl, {
        credentials: "same-origin",
        headers:     { Accept: "application/json" },
      });
      if (!res.ok) return;
      board = await res.json();
      storage.setItem(BOARD_KEY, JSON.stringify(board));
      deckCursors = {};
      settleWhose();
      if (!managing) timers.adopt(board.timers);
      renderAll();
      watchButtons();
      repaintSettings();
      (board.sent || []).forEach(receiveSent);
    } catch (_) {}
  }

  // Each change to the kitchen, from this screen or any other, is broadcast;
  // a burst of them is fetched once.
  let refreshTimer = null;
  function refreshSoon() {
    clearTimeout(refreshTimer);
    refreshTimer = setTimeout(refreshBoard, 250);
  }

  // ---- whose timer --------------------------------------------------------
  //
  // A sliding switch: the thumb sits under the choice and slides to the next.

  let whose = readJson(storage, WHOSE_KEY, "device");

  function settleWhose() {
    const members = board.members || [];
    if (whose !== "device" && !members.some((member) => String(member.id) === String(whose))) {
      whose = "device";
    }
  }
  settleWhose();

  const whoseEl = app.querySelector("[data-kb-whose]");

  function renderWhose() {
    const choices = [{ id: "device", name: "This tablet" }].concat(board.members || []);
    const thumb = el("span", { class: "kb-whose-thumb", "aria-hidden": "true" });
    whoseEl.replaceChildren(thumb, ...choices.map((choice) => el("button", {
      type:           "button",
      class:          "kb-whose-choice",
      role:           "radio",
      "aria-checked": String(String(choice.id) === String(whose)),
      title:          choice.id === "device"
        ? "Timers you start stay on this tablet"
        : `Timers you start are also ${choice.name}'s, in the Familiar`,
      text:           choice.name,
      onclick:        () => {
        whose = choice.id;
        storage.setItem(WHOSE_KEY, JSON.stringify(whose));
        whoseEl.querySelectorAll(".kb-whose-choice").forEach((node, index) => {
          node.setAttribute("aria-checked", String(String(choices[index].id) === String(whose)));
        });
        placeThumb();
      },
    })));
    whoseEl.hidden = choices.length < 2;
    requestAnimationFrame(() => placeThumb(false));
  }

  function placeThumb(animate = true) {
    const thumb = whoseEl.querySelector(".kb-whose-thumb");
    const chosen = whoseEl.querySelector('[aria-checked="true"]');
    if (!thumb || !chosen) return;
    thumb.style.transition = animate ? "" : "none";
    thumb.style.width = `${chosen.offsetWidth}px`;
    thumb.style.transform = `translateX(${chosen.offsetLeft - 4}px)`;
  }
  window.addEventListener("resize", () => placeThumb(false));

  // ---- the pad: timers and buttons ------------------------------------------
  //
  // One grid of Hearth circles: the + for a timer of any length, running
  // timers soonest done first, the pinned recipes' timers, then the quick
  // timers and buttons in the order they were arranged in. Each cell is kept
  // and repainted in place, so a tap is never lost to a redraw under the
  // finger.

  const timers = createKitchenTimers({
    timersUrl: app.dataset.timersUrl,
    me:        board.me,
    onChange:  () => {
      renderPad();
      renderQueue();
    },
  });

  const padEl = app.querySelector("[data-kb-pad]");
  const cells = new Map();
  const ringing = new Set();

  function ownerName(owner) {
    if (owner === "device") return null;
    return (board.household || board.members || []).find((member) => String(member.id) === String(owner))?.name;
  }

  function startTimer({ name, seconds, temperature }, from = null) {
    timers.start({ name, seconds, temperature, owner: whose, from });
  }

  // A tap and a hold on the same circle mean different things, and a scroll
  // that starts on one means neither.
  function pressable(node, { onTap, onHold }) {
    let timer = null;
    let held = false;
    let startX = 0;
    let startY = 0;
    node.addEventListener("pointerdown", (e) => {
      held = false;
      startX = e.clientX;
      startY = e.clientY;
      clearTimeout(timer);
      if (onHold) {
        timer = setTimeout(() => {
          held = true;
          onHold();
        }, HOLD_MS);
      }
    });
    node.addEventListener("pointermove", (e) => {
      if (Math.hypot(e.clientX - startX, e.clientY - startY) > 12) clearTimeout(timer);
    });
    ["pointerup", "pointercancel", "pointerleave"].forEach((type) => {
      node.addEventListener(type, () => clearTimeout(timer));
    });
    node.addEventListener("click", (e) => {
      e.preventDefault();
      if (held) return;
      onTap?.();
    });
    node.addEventListener("contextmenu", (e) => e.preventDefault());
  }

  // The Hearth's cell: a disc with the circle in it, and the title under.
  function cell({ kind, title, color, face, badge = null }) {
    const circle = el("button", { type: "button", class: "familiar-hearth-circle", "aria-label": title }, face);
    const node = el("div", { class: "familiar-hearth-cell kb-cell", role: "listitem", "data-kind": kind }, [
      el("div", { class: "familiar-hearth-disc" }, [
        circle,
        badge ? el("span", { class: "kb-cell-badge", text: badge }) : null,
      ]),
      el("span", { class: "familiar-hearth-title", text: title }),
      el("span", { class: "kb-cell-note" }),
    ]);
    node.style.setProperty("--actor-color", color);
    return { node, circle };
  }

  function words(text, className = "") {
    return el("span", {
      class:        `familiar-hearth-icon familiar-hearth-face-text ${className}`.trim(),
      "data-words": "true",
      text,
    });
  }

  function ring() {
    const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
    svg.setAttribute("class", "familiar-hearth-ring");
    svg.setAttribute("viewBox", "0 0 100 100");
    svg.setAttribute("aria-hidden", "true");
    const circle = document.createElementNS("http://www.w3.org/2000/svg", "circle");
    circle.setAttribute("cx", "50");
    circle.setAttribute("cy", "50");
    circle.setAttribute("r", "48");
    circle.setAttribute("pathLength", "100");
    svg.appendChild(circle);
    return svg;
  }

  function runningCell(timer) {
    const built = cell({
      kind:  "timer",
      title: timer.name,
      color: TIMER_COLOR,
      face:  [ring(), words("", "kb-face-time")],
    });
    pressable(built.circle, {
      onTap:  () => {
        const current = timers.all().find((other) => other.key === timer.key);
        if (current && timerState(current, now()) === "ringing") timers.stop(timer.key);
        else openTimerSheet(timer.key);
      },
      onHold: () => openTimerSheet(timer.key),
    });
    return built.node;
  }

  function paintRunning(node, timer) {
    const state = timerState(timer, now());
    const left = remainingMs(timer, now());
    node.dataset.state = state;
    node.querySelector(".kb-face-time").textContent = state === "ringing" ? "Stop" : clock(left);
    node.querySelector(".kb-cell-note").textContent = [
      state === "paused" ? "Paused" : null,
      timer.temperature,
      ownerName(timer.owner),
    ].filter(Boolean).join(" · ");
    const done = timer.duration_ms ? 100 - (Math.max(0, left) / timer.duration_ms) * 100 : 100;
    const arc = node.querySelector(".familiar-hearth-ring circle");
    arc.style.opacity = "1";
    arc.style.strokeDashoffset = String(100 - Math.min(100, Math.max(0, done)));
  }

  function quickCell(quick) {
    const built = cell({
      kind:  "quick",
      title: quick.name,
      color: quick.color || QUICK_COLOR,
      face:  words(lengthLabel(quick.seconds), "kb-face-length"),
      badge: quick.temperature || null,
    });
    pressable(built.circle, { onTap: () => startTimer(quick) });
    return built.node;
  }

  function addCell() {
    const built = cell({
      kind:  "add",
      title: "Timer",
      color: TIMER_COLOR,
      face:  el("span", { class: "familiar-hearth-icon" }, icon("ti-mdi-plus")),
    });
    pressable(built.circle, { onTap: openCustomSheet });
    return built.node;
  }

  // A pinned recipe's timer, in its pin's color, there only while it's pinned.
  function pinnedCell({ key, timer, color, recipe }) {
    const built = cell({
      kind:  "quick",
      title: timer.name,
      color,
      face:  words(lengthLabel(timer.seconds), "kb-face-length"),
      badge: timer.temperature || null,
    });
    built.node.querySelector(".kb-cell-note").textContent = recipe;
    pressable(built.circle, { onTap: () => startTimer(timer, key) });
    return built.node;
  }

  function buttonCell(button) {
    const face = button.icon
      ? iconNode(button)
      : el("span", { class: "familiar-hearth-icon" }, icon(DOMAIN_ICONS[button.entity_id.split(".")[0]] || "ti-mdi-flash"));
    const built = cell({ kind: "button", title: button.name, color: button.color, face });
    pressable(built.circle, { onTap: () => pressButton(button.id) });
    return built.node;
  }

  function paintButton(node, button) {
    const state = shownState(button);
    node.dataset.on = String(button.toggles && state === "on");
    node.dataset.unavailable = String(state === "unavailable");
    node.dataset.sending = String(pressing.has(button.id));
    node.dataset.syncPending = String(failed.has(button.id));
    node.querySelector(".kb-cell-note").textContent = failed.has(button.id) ? "Didn't go through" : "";
  }

  // Each kind's cell is built once per thing it shows and rebuilt only when
  // what it's built from changes.
  function keep(key, built, make) {
    const existing = cells.get(key);
    if (existing && existing.built === built) return existing.node;
    const node = make();
    node.dataset.key = key;
    existing?.node.remove();
    cells.set(key, { node, built });
    return node;
  }

  function renderPad() {
    const list = timers.all().sort((a, b) => remainingMs(a, now()) - remainingMs(b, now()));
    const wanted = [keep("add", "add", addCell)];
    list.forEach((timer) => {
      const node = keep(`timer:${timer.key}`, `${timer.name}`, () => runningCell(timer));
      paintRunning(node, timer);
      wanted.push(node);
    });
    idlePinned(pinnedTimers(), list).forEach((pinned) => {
      wanted.push(keep(pinned.key, JSON.stringify(pinned), () => pinnedCell(pinned)));
    });
    padItems().forEach(({ key, quick, button }) => {
      if (quick) {
        wanted.push(keep(key, JSON.stringify(quick), () => quickCell(quick)));
        return;
      }
      const node = keep(key, JSON.stringify(button), () => buttonCell(button));
      paintButton(node, button);
      wanted.push(node);
    });

    const keys = new Set(wanted.map((node) => node.dataset.key));
    cells.forEach((entry, key) => {
      if (keys.has(key)) return;
      entry.node.remove();
      cells.delete(key);
    });
    // Only moved when the order really changed: a node moved under a finger
    // loses the tap.
    const current = Array.from(padEl.children);
    if (current.length !== wanted.length || current.some((node, index) => node !== wanted[index])) {
      padEl.replaceChildren(...wanted);
    }
    padEl.dataset.empty = String(!wanted.length);
    ringAsNeeded(list);
  }

  function ringAsNeeded(list) {
    const ringingNow = new Set(
      list.filter((timer) => timerState(timer, now()) === "ringing").map((timer) => timer.key),
    );
    ringingNow.forEach((key) => {
      if (ringing.has(key)) return;
      ringing.add(key);
      startTimerSound(key, { chime: "soft", cadence: "5s" });
      wake();
    });
    ringing.forEach((key) => {
      if (ringingNow.has(key)) return;
      ringing.delete(key);
      stopTimerSound(key);
    });
  }

  // ---- sheets ---------------------------------------------------------------

  const timerSheet = app.querySelector("[data-kb-timer-sheet]");
  const settingsSheet = app.querySelector("[data-kb-settings-sheet]");
  const queueSheet = app.querySelector("[data-kb-queue-sheet]");
  let sheetKey = null;

  function closeSheet(sheet) {
    sheet.hidden = true;
    if (sheet === timerSheet) sheetKey = null;
    if (sheet !== editorSheet) sheet.replaceChildren();
  }

  function closeOnBackdrop(sheet, close) {
    const dismiss = backdropDismiss(sheet, close);
    sheet.addEventListener("pointerdown", dismiss.pointerdown);
    sheet.addEventListener("click", dismiss.click);
  }

  function sheetHead(title, extra = null) {
    return el("div", { class: "kb-sheet-head" }, [el("span", { class: "kb-sheet-title", text: title }), extra]);
  }

  function doneButton(sheet) {
    return el("button", { type: "button", class: "kb-btn kb-btn-primary kb-sheet-done", text: "Done", onclick: () => closeSheet(sheet) });
  }

  // ---- a running timer's settings ------------------------------------------

  function openTimerSheet(key) {
    const timer = timers.all().find((other) => other.key === key);
    if (!timer) return;
    sheetKey = key;
    const state = timerState(timer, now());
    const adjust = (seconds) => () => {
      const current = timers.all().find((other) => other.key === key);
      if (current) timers.setRemaining(key, Math.max(0, remainingMs(current, now())) + seconds * 1000);
    };
    timerSheet.replaceChildren(el("div", { class: "kb-sheet" }, [
      sheetHead(timer.name, el("span", { class: "kb-sheet-time", "data-kb-sheet-time": true })),
      el("div", { class: "kb-adjust" }, ADJUSTMENTS.map((step) => repeatButton(step.label, adjust(step.seconds)))),
      el("div", { class: "kb-sheet-actions" }, [
        state === "paused"
          ? el("button", { type: "button", class: "kb-btn", onclick: () => timers.resume(key) }, [icon("ti-mdi-play"), "Resume"])
          : el("button", { type: "button", class: "kb-btn", onclick: () => timers.pause(key) }, [icon("ti-mdi-pause"), "Pause"]),
        el("button", { type: "button", class: "kb-btn", onclick: () => timers.restart(key) }, [icon("ti-mdi-restart"), "Restart"]),
        el("button", {
          type:    "button",
          class:   "kb-btn kb-btn-danger",
          onclick: () => {
            timers.stop(key);
            closeSheet(timerSheet);
          },
        }, [icon("ti-mdi-close"), "Cancel timer"]),
      ]),
      doneButton(timerSheet),
    ]));
    timerSheet.hidden = false;
    paintSheet();
  }

  // A step button that goes again and again while it's held, so a long
  // timer is a few seconds' hold rather than dozens of taps.
  function repeatButton(label, onStep) {
    const node = el("button", { type: "button", class: "kb-btn kb-repeat", text: label });
    let wait = null;
    let again = null;
    let pressed = false;
    const stop = () => {
      clearTimeout(wait);
      clearInterval(again);
    };
    node.addEventListener("pointerdown", (e) => {
      e.preventDefault();
      stop();
      pressed = true;
      onStep();
      wait = setTimeout(() => {
        again = setInterval(onStep, REPEAT_EVERY_MS);
      }, REPEAT_AFTER_MS);
    });
    ["pointerup", "pointercancel", "pointerleave"].forEach((type) => node.addEventListener(type, stop));
    // The click after a press has already stepped; one without a press (a
    // keyboard, a switch) steps once.
    node.addEventListener("click", () => {
      if (!pressed) onStep();
      pressed = false;
    });
    node.addEventListener("contextmenu", (e) => e.preventDefault());
    return node;
  }

  // ---- a timer of any length ----------------------------------------------

  function openCustomSheet() {
    let seconds = 0;
    const readout = el("span", { class: "kb-custom-time" });
    const start = el("button", {
      type:    "button",
      class:   "kb-btn kb-btn-primary",
      onclick: () => {
        if (!seconds) return;
        startTimer({ name: lengthLabel(seconds), seconds });
        closeSheet(timerSheet);
      },
    }, [icon("ti-mdi-play"), "Start"]);
    const paint = () => {
      readout.textContent = clock(seconds * 1000);
      start.disabled = !seconds;
    };
    const change = (delta) => () => {
      seconds = Math.min(CUSTOM_MOST, Math.max(0, seconds + delta));
      paint();
    };
    const row = (sign) => el("div", { class: "kb-custom-steps" }, CUSTOM_STEPS.map((step) =>
      repeatButton(`${sign > 0 ? "+" : "−"}${step.label}`, change(sign * step.seconds)),
    ));
    sheetKey = null;
    timerSheet.replaceChildren(el("div", { class: "kb-sheet kb-custom" }, [
      sheetHead("New timer"),
      readout,
      row(1),
      row(-1),
      el("div", { class: "kb-sheet-actions" }, [
        el("button", { type: "button", class: "kb-btn", text: "Cancel", onclick: () => closeSheet(timerSheet) }),
        start,
      ]),
    ]));
    paint();
    timerSheet.hidden = false;
  }

  function paintSheet() {
    if (!sheetKey) return;
    const timer = timers.all().find((other) => other.key === sheetKey);
    if (!timer) return closeSheet(timerSheet);
    const time = timerSheet.querySelector("[data-kb-sheet-time]");
    if (time) time.textContent = clock(remainingMs(timer, now()));
  }

  // ---- recipes ------------------------------------------------------------

  const tabsEl = app.querySelector("[data-kb-tabs]");
  const areaEl = app.querySelector("[data-kb-recipe-area]");
  const savedTabs = readJson(storage, TABS_KEY, { pins: [], current: null });
  let pins = (Array.isArray(savedTabs.pins) ? savedTabs.pins : []).filter((pinned) => pinned?.id != null);
  let current = savedTabs.current ?? null;
  let shownKey = null;

  // Recipes sent from a phone (KitchenSend), marked for the kitchen or not.
  // Kept in this page's session: they stay through reloads and deploys, and go
  // with a restart, a page that lost its memory, or unpinning.
  const session = (() => {
    try {
      return window.sessionStorage;
    } catch (_) {
      return null;
    }
  })();
  const sentRecipes = session ? readJson(session, SENT_KEY, {}) : {};
  // Every send this tablet has taken, kept for good. A kept copy of the page
  // opened after a restart can still carry a send that was taken and closed
  // before it, and that one must not open again.
  let taken = readJson(storage, TAKEN_KEY, []);

  // Where each recipe was left: how far down each column is scrolled, the
  // step or table row marked as the one being worked on, and the ingredients
  // ticked off. Kept through switching recipes and reloads, cleared when the
  // screen goes to sleep.
  let places = session ? readJson(session, PLACES_KEY, {}) : {};
  let placesTimer = null;

  function placeOf(id) {
    places[id] ||= { ingredients: 0, steps: 0, mark: null, struck: [] };
    return places[id];
  }

  function savePlaces() {
    clearTimeout(placesTimer);
    placesTimer = setTimeout(() => {
      try {
        session?.setItem(PLACES_KEY, JSON.stringify(places));
      } catch (_) {}
    }, 200);
  }

  function forgetPlaces() {
    places = {};
    savePlaces();
    shownKey = null;
    showRecipe();
  }

  function saveSent() {
    try {
      session?.setItem(SENT_KEY, JSON.stringify(sentRecipes));
    } catch (_) {}
  }

  // The kitchen's recipes, and any sent one that isn't among them.
  function allRecipes() {
    const listed = board.recipes || [];
    const sent = Object.values(sentRecipes).filter((recipe) => !listed.some((other) => other.id === recipe.id));
    return listed.concat(sent);
  }

  function recipeById(id) {
    return allRecipes().find((recipe) => recipe.id === id) || null;
  }

  const pinOf = (id) => pins.find((pinned) => pinned.id === id) || null;

  // Opens a sent recipe the first time this tablet sees it, then tells the
  // server it's here. Seen again (the server didn't hear the first answer), it
  // only answers again.
  function receiveSent(sentRecipe) {
    if (managing || !sentRecipe?.key) return;
    const took = takeSent(taken, sentRecipe);
    if (took.open) {
      taken = took.taken;
      storage.setItem(TAKEN_KEY, JSON.stringify(taken));
      sentRecipes[took.open.id] = took.open;
      saveSent();
      wake();
      pins = holdPin(pins, took.open.id);
      current = took.open.id;
      renderRecipes({ reveal: true });
    }
    fetch(`/kitchen/sent/${encodeURIComponent(sentRecipe.key)}/taken`, {
      method:      "POST",
      credentials: "same-origin",
      headers:     { Accept: "application/json", "X-CSRF-Token": csrfToken() },
    }).catch(() => {});
  }

  // A sent recipe that isn't one of the kitchen's lives only as long as its
  // pin: unpinned, it's gone from the tablet.
  function saveTabs() {
    storage.setItem(TABS_KEY, JSON.stringify({ pins, current }));
    const unpinned = Object.keys(sentRecipes).filter((id) => !pinOf(Number(id)));
    if (!unpinned.length) return;
    unpinned.forEach((id) => delete sentRecipes[id]);
    saveSent();
  }

  function selectRecipe(id) {
    if (id === current) return;
    current = id;
    saveTabs();
    tabsEl.querySelectorAll(".kb-tab").forEach((tab) => {
      tab.setAttribute("aria-pressed", String(tab.dataset.id === String(id)));
    });
    showRecipe();
  }

  // A recipe's timer, the same from its pinned circle or its recipe card.
  const recipeTimerKey = (recipeId, index) => `pinned:${recipeId}:${index}`;

  // Every timer of every pinned recipe, keyed so each is its own cell.
  function pinnedTimers() {
    return pins.flatMap((pinned) => {
      const recipe = recipeById(pinned.id);
      return (recipe?.timers || []).map((timer, index) => ({
        key:    recipeTimerKey(pinned.id, index),
        timer,
        color:  pinned.color,
        recipe: recipe.title,
      }));
    });
  }

  function flipPin(id) {
    pins = togglePin(pins, id);
    renderRecipes({ reveal: true });
  }

  function facts(recipe) {
    return [
      recipe.sent_from && { icon: "ti-mdi-send", text: `From ${recipe.sent_from}` },
      recipe.servings && { icon: "ti-mdi-account_multiple", text: `Serves ${recipe.servings}` },
      recipe.prep_time && { icon: "ti-mdi-pot_mix", text: `Prep ${recipe.prep_time}` },
      recipe.cook_time && { icon: "ti-mdi-fire", text: `Cook ${recipe.cook_time}` },
      recipe.timers?.length && { icon: "ti-mdi-alarm", text: recipe.timers.length === 1 ? "1 timer" : `${recipe.timers.length} timers` },
    ].filter(Boolean);
  }

  function factRow(recipe, className) {
    const list = facts(recipe);
    if (!list.length) return null;
    return el("div", { class: className }, list.map((fact) => el("span", { class: "kb-fact" }, [icon(fact.icon), fact.text])));
  }

  // Numbered steps with their tips under them, and tables as tables; a
  // heading starts the count again, and a tip before any step stands on its
  // own. Each step and table row carries the mark a tap puts on it. The words
  // come rendered from the server, the way the recipe page shows them.
  function stepNodes(blocks) {
    let number = 0;
    return blocks.map((block, index) => {
      if (block.heading) {
        number = 0;
        return el("h4", { class: "kb-step-heading", html: block.heading });
      }
      if (block.lines) return el("ul", { class: "kb-step-list" }, block.lines.map((line) => el("li", { html: line })));
      if (block.rows) {
        const [first, ...rest] = block.rows;
        const cells = (row, tag) => row.map((cell) => el(tag, { html: cell }));
        const body = block.header ? rest : block.rows;
        return el("div", { class: "kb-step-table" }, el("table", {}, [
          block.header ? el("thead", {}, el("tr", {}, cells(first, "th"))) : null,
          el("tbody", {}, body.map((row, rowIndex) => el("tr", { "data-mark": `${index}:${rowIndex}` }, cells(row, "td")))),
        ]));
      }
      const tips = (block.tips || []).map((tip) => el("p", { class: "kb-tip", html: tip }));
      if (!block.step) return el("div", { class: "kb-step kb-step-tips" }, tips);
      number += 1;
      return el("div", { class: "kb-step", "data-mark": String(index) }, [
        el("span", { class: "kb-step-number", text: String(number) }),
        el("div", { class: "kb-step-text" }, [el("p", { html: block.step }), ...tips]),
      ]);
    });
  }

  function paintMarks(section, place) {
    section.querySelectorAll("[data-mark]").forEach((node) => {
      node.dataset.marked = String(node.dataset.mark === place.mark);
    });
  }

  function ingredientNodes(recipe) {
    const place = placeOf(recipe.id);
    return recipe.ingredients.map((given, index) => {
      // A recipe sent before ingredients came as blocks is a list of lines.
      const block = typeof given === "string" ? { item: given } : given;
      if (block.heading) return el("li", { class: "kb-ingredient-heading", html: block.heading });
      const item = el("li", { "data-struck": String(place.struck.includes(index)) }, [
        el("span", { class: "kb-check", "aria-hidden": "true" }),
        el("span", { class: "kb-ingredient-text", html: block.item }),
      ]);
      item.addEventListener("click", (e) => {
        if (e.target.closest("a")) return;
        place.struck = place.struck.includes(index) ? place.struck.filter((other) => other !== index) : place.struck.concat([index]);
        item.dataset.struck = String(place.struck.includes(index));
        savePlaces();
      });
      return item;
    });
  }

  function recipeView(recipe) {
    const timerButtons = (recipe.timers || []).map((timer, index) => el("button", {
      type:    "button",
      class:   "kb-recipe-timer",
      onclick: () => startTimer(timer, recipeTimerKey(recipe.id, index)),
    }, [
      icon("ti-mdi-alarm"),
      el("span", { class: "kb-recipe-timer-name", text: timer.name }),
      el("span", { class: "kb-recipe-timer-len", text: [timer.temperature, lengthLabel(timer.seconds)].filter(Boolean).join(" · ") }),
    ]));
    return el("article", { class: "kb-recipe", style: `--pin: ${pinOf(recipe.id)?.color || "var(--kb-rule)"}` }, [
      el("header", { class: "kb-recipe-head" }, [
        el("div", { class: "kb-recipe-heading" }, [
          el("h2", { class: "kb-recipe-title", text: recipe.title }),
          factRow(recipe, "kb-recipe-facts"),
        ]),
        el("button", {
          type:           "button",
          class:          "kb-pin",
          "aria-pressed": String(Boolean(pinOf(recipe.id))),
          onclick:        () => flipPin(recipe.id),
        }, [icon(pinOf(recipe.id) ? "ti-mdi-pin_off" : "ti-mdi-pin"), pinOf(recipe.id) ? "Unpin" : "Pin"]),
      ]),
      timerButtons.length ? el("div", { class: "kb-recipe-timers" }, timerButtons) : null,
      // Above both columns, as on the printed card.
      recipe.notes ? el("div", { class: "kb-notes", html: recipe.notes }) : null,
      el("div", { class: "kb-recipe-body" }, [
        recipe.ingredients.length ? el("section", { class: "kb-ingredients", "data-column": "ingredients" }, [
          el("h3", { text: "Ingredients" }),
          el("ul", {}, ingredientNodes(recipe)),
        ]) : null,
        recipe.steps.length ? el("section", { class: "kb-steps", "data-column": "steps" }, [
          el("h3", { text: "Steps" }),
          ...stepNodes(recipe.steps),
        ]) : null,
      ]),
    ]);
  }

  function tabNode(recipe) {
    const pinned = pinOf(recipe.id);
    const tab = el("button", {
      type:           "button",
      class:          "kb-tab",
      "data-id":      String(recipe.id),
      "data-pinned":  String(Boolean(pinned)),
      "aria-pressed": String(recipe.id === current),
      style:          pinned ? `--pin: ${pinned.color}` : null,
    }, [
      pinned ? el("span", { class: "kb-tab-dot", "aria-hidden": "true" }) : null,
      recipe.sent_from && !pinned ? icon("ti-mdi-send") : null,
      el("span", { class: "kb-tab-title", text: recipe.title }),
    ]);
    draggableTab(tab, recipe.id);
    return tab;
  }

  // A tap shows the recipe. A hold lifts the tab, and sliding it moves it
  // among the tabs beside it; letting go saves where it landed. A swipe that
  // starts on a tab before the hold just scrolls.
  function draggableTab(tab, id) {
    let holdTimer = null;
    let dropped = false;
    let startX = 0;
    let startY = 0;
    let pointerId = null;
    // Moving the tab in the strip loses its hold on the finger, so once it's
    // lifted the page follows the finger instead.
    const follow = (e) => {
      if (e.pointerId === pointerId) slideTab(tab, e.clientX);
    };
    const end = (e) => {
      if (e && e.pointerId !== pointerId) return;
      document.removeEventListener("pointermove", follow, true);
      document.removeEventListener("pointerup", end, true);
      document.removeEventListener("pointercancel", end, true);
      pointerId = null;
      dropped = true;
      tab.classList.remove("kb-tab-lifted");
      dropTabs(tab.parentElement);
    };
    tab.addEventListener("pointerdown", (e) => {
      startX = e.clientX;
      startY = e.clientY;
      dropped = false;
      clearTimeout(holdTimer);
      holdTimer = setTimeout(() => {
        pointerId = e.pointerId;
        tab.classList.add("kb-tab-lifted");
        navigator.vibrate?.(15);
        document.addEventListener("pointermove", follow, true);
        document.addEventListener("pointerup", end, true);
        document.addEventListener("pointercancel", end, true);
      }, HOLD_MS);
    });
    tab.addEventListener("pointermove", (e) => {
      if (pointerId == null && Math.hypot(e.clientX - startX, e.clientY - startY) > 12) clearTimeout(holdTimer);
    });
    ["pointerup", "pointercancel"].forEach((type) => {
      tab.addEventListener(type, () => {
        if (pointerId == null) clearTimeout(holdTimer);
      });
    });
    // Once lifted, a drag moves the tab instead of scrolling the strip.
    tab.addEventListener("touchmove", (e) => {
      if (pointerId != null) e.preventDefault();
    }, { passive: false });
    tab.addEventListener("click", (e) => {
      e.preventDefault();
      if (dropped) {
        dropped = false;
        return;
      }
      selectRecipe(id);
    });
    tab.addEventListener("contextmenu", (e) => e.preventDefault());
  }

  // Puts the lifted tab before the first tab whose middle is past the finger,
  // scrolling the strip along when the finger nears an edge.
  function slideTab(tab, x) {
    const strip = tab.parentElement;
    const box = strip.getBoundingClientRect();
    if (x > box.right - 48) strip.scrollLeft += 14;
    if (x < box.left + 48) strip.scrollLeft -= 14;
    const after = Array.from(strip.children).find((other) => {
      if (other === tab) return false;
      const rect = other.getBoundingClientRect();
      return x < rect.left + rect.width / 2;
    });
    if (after && after !== tab.nextSibling) strip.insertBefore(tab, after);
    if (!after && strip.lastElementChild !== tab) strip.appendChild(tab);
  }

  // Pinned tabs keep their order on this tablet; the rest is the kitchen's
  // order, saved for every tablet.
  function dropTabs(strip) {
    const ids = Array.from(strip.querySelectorAll(".kb-tab")).map((tab) => Number(tab.dataset.id));
    if (strip.classList.contains("kb-tabs-pinned")) {
      pins = ids.map(pinOf).filter(Boolean);
      saveTabs();
      return;
    }
    const listed = board.recipes || [];
    const order = reorder(listed.map((recipe) => recipe.id), ids.filter((id) => listed.some((recipe) => recipe.id === id)));
    keepBoard({ recipes: order.map((id) => listed.find((recipe) => recipe.id === id)).filter(Boolean) });
    saveSettings({ recipe_order: order }).catch(() => {});
  }

  // The shown recipe, drawn again only when it changed, so a board refresh
  // keeps the place in a long recipe.
  function showRecipe() {
    if (current === MENU_TAB && hasMenu()) return showMenu();
    const recipe = current == null || current === MENU_TAB ? null : recipeById(current);
    const key = recipe ? JSON.stringify([recipe, pinOf(recipe.id)]) : "empty";
    if (key === shownKey) return;
    shownKey = key;
    areaEl.replaceChildren(recipe ? recipeView(recipe) : el("div", { class: "kb-empty" }, [
      icon("ti-mdi-food"),
      el("p", { class: "kb-empty-title", text: "No recipes here yet" }),
      el("p", { text: "Add one in the kitchen's settings, or tag a recipe \"kitchen\"." }),
    ]));
    if (!recipe) return;

    const place = placeOf(recipe.id);
    areaEl.querySelectorAll("[data-column]").forEach((column) => {
      column.scrollTop = place[column.dataset.column] || 0;
      column.addEventListener("scroll", () => {
        place[column.dataset.column] = column.scrollTop;
        savePlaces();
      }, { passive: true });
    });
    const steps = areaEl.querySelector(".kb-steps");
    if (!steps) return;
    paintMarks(steps, place);
    // A tap marks the step being worked on; the same tap again clears it.
    steps.addEventListener("click", (e) => {
      if (e.target.closest("a")) return;
      const target = e.target.closest("[data-mark]");
      if (!target) return;
      place.mark = place.mark === target.dataset.mark ? null : target.dataset.mark;
      paintMarks(steps, place);
      savePlaces();
    });
  }

  // A link in a recipe opens in a new tab in a browser; inside the app, with
  // nowhere to come back from, it stays text.
  areaEl.addEventListener("click", (e) => {
    const link = e.target.closest("a[href]");
    if (!link) return;
    e.preventDefault();
    if (!inHearthApp()) window.open(link.href, "_blank", "noopener");
  });

  // ---- the menu -----------------------------------------------------------
  //
  // The Menu tab: today's meal for the time of day, its sides, what it needs
  // from the store, and rolls dealt from the deck the board carries (see
  // Menu::Plan#deck). A dealt meal shows the moment it's tapped and waits here
  // until the server has it, so a roll works with the connection down.

  let menuPending = readJson(storage, MENU_PENDING_KEY, {});
  // This tablet's own energy for today, never sent: { date, level }.
  let menuEnergyPick = readJson(storage, MENU_ENERGY_KEY, null);
  // The meal picked from the chips; without one, the time of day decides.
  let menuMeal = null;
  // How far into each deck (meal and energy) this board has dealt.
  let deckCursors = {};
  let menuSending = false;
  let menuRolling = false;
  // Meals already given a first deal, so an empty deck isn't asked twice.
  const preselected = new Set();

  const menuBoard = () => board.menu || null;
  const hasMenu = () => Boolean(menuBoard()?.dishes?.length);
  const menuToday = () => menuBoard()?.today;
  const dishById = (id) => (menuBoard()?.dishes || []).find((dish) => dish.id === id) || null;
  const currentEnergy = () => menuEnergy(menuEnergyPick, menuToday(), menuBoard()?.energy);
  const mealRows = () => shownMeals(menuBoard()?.meals, menuBoard()?.days, menuPending, menuToday());
  const rowFor = (meal) => mealRows().find((row) => row.meal === meal) || null;
  const energyChoices = () => menuBoard()?.energies || ENERGY_CHOICES;
  const deckFor = (meal, energy) => menuBoard()?.deck?.[meal]?.[energyKey(energy)] || [];

  function shownMeal() {
    const meals = menuBoard()?.meals || [];
    if (menuMeal && meals.includes(menuMeal)) return menuMeal;
    return meals.includes(menuBoard()?.meal_now) ? menuBoard().meal_now : meals[0];
  }

  function savePending() {
    storage.setItem(MENU_PENDING_KEY, JSON.stringify(menuPending));
  }

  // The server's answer to a save or a roll: today's plan and a fresh deck.
  function keepMenu(menu) {
    if (!menu?.dishes) return;
    keepBoard({ menu });
    deckCursors = {};
    if (current === MENU_TAB) showRecipe();
  }

  // Deals the next roll for a meal from its deck, or has the server roll one
  // when the deck is used up.
  function dealMeal(meal) {
    const energy = currentEnergy();
    const deckKey = `${meal}:${energyKey(energy)}`;
    const dealt = dealFrom(deckFor(meal, energy), deckCursors[deckKey], rowFor(meal));
    deckCursors[deckKey] = dealt.cursor;
    if (!dealt.pick) {
      rollOnServer(meal, energy);
      return;
    }
    menuPending[`${menuToday()}:${meal}`] = {
      body:    { date: menuToday(), meal, dish_id: dealt.pick.dish_id, side_ids: dealt.pick.side_ids, energy },
      missing: dealt.pick.missing || [],
    };
    savePending();
  }

  async function rollOnServer(meal, energy) {
    if (menuRolling) return;
    menuRolling = true;
    showRecipe();
    try {
      keepMenu(await send("/kitchen/menu/roll", {
        method: "POST",
        body:   { date: menuToday(), meal, scope: "meal", energy, days: 1 },
      }));
    } catch (_) {
    } finally {
      menuRolling = false;
      if (current === MENU_TAB) showRecipe();
    }
  }

  // Sends every dealt meal still waiting, oldest first. A meal dealt again
  // while its save was on the way stays waiting for the next send; one the
  // server refuses (its dish since deleted) is dropped.
  async function flushMenu() {
    if (menuSending || managing) return;
    menuSending = true;
    let answer = null;
    try {
      for (const key of Object.keys(menuPending)) {
        const entry = menuPending[key];
        try {
          answer = await send("/kitchen/menu/meal", { method: "PATCH", body: { ...entry.body, days: 1 } });
        } catch (error) {
          // Not reached, or not taking anything right now: try again later.
          const later = error instanceof TypeError || error.status >= 500 || [401, 403, 408, 429].includes(error.status);
          if (later) break;
          answer = null;
        }
        if (menuPending[key] === entry) delete menuPending[key];
        savePending();
      }
    } finally {
      menuSending = false;
    }
    if (answer) keepMenu(answer);
  }

  function rollMeal(meal) {
    dealMeal(meal);
    showRecipe();
    flushMenu();
  }

  function rollDay() {
    (menuBoard()?.meals || []).forEach(dealMeal);
    showRecipe();
    flushMenu();
  }

  // A meal not planned yet is dealt on first sight, so one is always there.
  function preselect(meal) {
    const key = `${menuToday()}:${meal}`;
    if (managing || preselected.has(key) || rowFor(meal)?.dish_id) return;
    if (!deckFor(meal, currentEnergy()).length) return;
    preselected.add(key);
    dealMeal(meal);
    flushMenu();
  }

  function pickEnergy(level) {
    const same = currentEnergy() === level && menuEnergyPick?.date === menuToday();
    menuEnergyPick = same ? null : { date: menuToday(), level };
    storage.setItem(MENU_ENERGY_KEY, JSON.stringify(menuEnergyPick));
    showRecipe();
  }

  function menuTabNode() {
    return el("button", {
      type:           "button",
      class:          "kb-tab kb-tab-menu",
      "data-id":      MENU_TAB,
      "aria-pressed": String(current === MENU_TAB),
      onclick:        () => selectRecipe(MENU_TAB),
    }, [icon("ti-mdi-food"), el("span", { class: "kb-tab-title", text: "Menu" })]);
  }

  // One dot per energy level, filled up to the dish's.
  function effortDots(effort) {
    const levels = energyChoices();
    const label = levels.find((choice) => choice.level === effort)?.label || "";
    return el("span", { class: "kb-menu-effort", title: `Effort: ${label.toLowerCase()}` },
      levels.map((choice) => el("span", { class: "kb-menu-dot", "data-on": String(choice.level <= effort) })));
  }

  // A dish's name, opening its recipe when the kitchen has that recipe.
  function dishName(dish, className) {
    const recipe = dish.recipe_id ? allRecipes().find((other) => other.id === dish.recipe_id) : null;
    if (!recipe) return el("span", { class: className, text: dish.name });
    return el("button", {
      type:    "button",
      class:   `${className} kb-menu-link`,
      title:   `Open ${recipe.title}`,
      onclick: () => selectRecipe(recipe.id),
    }, [dish.name, icon("ti-mdi-book_open_variant")]);
  }

  function menuView() {
    const meal = shownMeal();
    preselect(meal);
    const rows = mealRows();
    const row = rows.find((other) => other.meal === meal);
    const staysPut = (shown) => Boolean(shown) && rollStaysPut(menuBoard()?.plates?.[shown.meal], shown);
    const onlyOne = staysPut(row) && menuBoard().plates[meal].count === 1;
    const dish = row?.dish_id ? dishById(row.dish_id) : null;
    const sides = (row?.side_ids || []).map(dishById).filter(Boolean);
    const energy = currentEnergy();

    const chips = rows.length > 1 ? el("div", { class: "kb-menu-meals", role: "tablist" }, rows.map((other) => {
      const planned = other.dish_id ? dishById(other.dish_id) : null;
      return el("button", {
        type:           "button",
        class:          "kb-menu-meal",
        "aria-pressed": String(other.meal === meal),
        onclick:        () => {
          menuMeal = other.meal;
          showRecipe();
        },
      }, [
        el("span", { class: "kb-menu-meal-name", text: MEAL_NAMES[other.meal] || other.meal }),
        planned ? el("span", { class: "kb-menu-meal-dish", text: planned.name }) : null,
      ]);
    })) : el("div", { class: "kb-menu-meals" }, el("span", { class: "kb-menu-meal-only", text: MEAL_NAMES[meal] || meal }));

    const energyPicker = el("div", { class: "kb-menu-energy", role: "radiogroup", "aria-label": "Energy" },
      energyChoices().map((choice) => el("button", {
        type:           "button",
        class:          "kb-menu-energy-choice",
        role:           "radio",
        "aria-checked": String(energy === choice.level),
        onclick:        () => pickEnergy(choice.level),
        text:           choice.label,
      })));

    const body = dish ? el("div", { class: "kb-menu-plate" }, [
      el("div", { class: "kb-menu-entree-row" }, [dishName(dish, "kb-menu-entree"), effortDots(dish.effort)]),
      sides.length ? el("ul", { class: "kb-menu-sides" }, sides.map((side) => el("li", {}, dishName(side, "kb-menu-side")))) : null,
      row.missing?.length ? el("p", { class: "kb-menu-missing", text: `Need: ${row.missing.join(", ")}` }) : null,
    ]) : el("div", { class: "kb-menu-plate kb-menu-nothing" }, [
      el("p", { text: menuRolling ? "Rolling…" : `Nothing on the menu for ${(MEAL_NAMES[meal] || meal || "").toLowerCase()}.` }),
    ]);

    return el("article", { class: "kb-recipe kb-menu" }, [
      el("header", { class: "kb-menu-head" }, [chips, energyPicker]),
      body,
      el("div", { class: "kb-menu-actions" }, [
        el("button", {
          type:     "button",
          class:    "kb-btn kb-menu-roll",
          title:    onlyOne ? `Only one ${(MEAL_NAMES[meal] || "meal").toLowerCase()} on the menu` : "Roll this meal",
          disabled: staysPut(row),
          onclick:  () => rollMeal(meal),
        }, [icon("ti-mdi-dice_5"), MEAL_NAMES[meal] || "Meal"]),
        rows.length > 1 ? el("button", {
          type:     "button",
          class:    "kb-btn kb-menu-roll",
          title:    "Roll every meal today",
          disabled: rows.every(staysPut),
          onclick:  rollDay,
        }, [icon("ti-mdi-dice_5"), "Day"]) : null,
      ]),
    ]);
  }

  function showMenu() {
    const key = JSON.stringify([MENU_TAB, menuBoard(), menuPending, currentEnergy(), shownMeal(), menuRolling, (board.recipes || []).map((recipe) => recipe.id)]);
    if (key === shownKey) return;
    shownKey = key;
    areaEl.replaceChildren(menuView());
  }

  function renderRecipes({ reveal = false } = {}) {
    saveTabs();
    const tabs = tabOrder(allRecipes(), pins);
    pins = pins.filter((pinned) => tabs.some((recipe) => recipe.id === pinned.id));
    // The Menu tab is where the tablet opens, and it stays picked while the
    // menu has dishes.
    current = (current == null || current === MENU_TAB) && hasMenu() ? MENU_TAB : shownRecipe(tabs, current);
    saveTabs();

    // Pinned tabs hold still on the left; the rest scroll beside them.
    const strips = tabsEl.querySelectorAll(".kb-tabs-strip");
    const lefts = Array.from(strips).map((strip) => strip.scrollLeft);
    const pinned = tabs.filter((recipe) => pinOf(recipe.id));
    const rest = tabs.filter((recipe) => !pinOf(recipe.id));
    tabsEl.replaceChildren(
      hasMenu() ? el("div", { class: "kb-tabs-strip kb-tabs-menu" }, menuTabNode()) : "",
      pinned.length ? el("div", { class: "kb-tabs-strip kb-tabs-pinned" }, pinned.map(tabNode)) : "",
      rest.length ? el("div", { class: "kb-tabs-strip kb-tabs-rest" }, rest.map(tabNode)) : "",
    );
    tabsEl.querySelectorAll(".kb-tabs-strip").forEach((strip, index) => {
      strip.scrollLeft = strips.length === tabsEl.children.length ? lefts[index] || 0 : 0;
    });
    tabsEl.hidden = !tabs.length && !hasMenu();
    if (reveal) {
      tabsEl.querySelector('[aria-pressed="true"]')?.scrollIntoView({ inline: "nearest", block: "nearest", behavior: "smooth" });
    }
    showRecipe();
    renderPad();
  }

  // ---- buttons ------------------------------------------------------------

  // Each button's last state from Home Assistant, the state a press expects
  // until Home Assistant says so, which are in flight, and which failed.
  let states = {};
  const expected = new Map();
  const pressing = new Map();
  const failed = new Set();

  function shownState(button) {
    return expected.get(button.entity_id) ?? states[button.entity_id]?.state ?? null;
  }

  // Straight to Home Assistant from the tablet's app when it's connected.
  function appHass() {
    return inHearthApp() && !!appInfo()?.hass && hassConnected();
  }

  function watchButtons() {
    if (!inHearthApp()) return;
    hassWatch({ entities: (board.buttons || []).map((button) => button.entity_id) });
    states = { ...states, ...hassStates() };
    renderPad();
  }

  function settlePress(buttonId, ok) {
    const press = pressing.get(buttonId);
    if (!press) return;
    clearTimeout(press.timeout);
    pressing.delete(buttonId);
    if (ok) {
      failed.delete(buttonId);
    } else {
      expected.delete(press.entity);
      failed.add(buttonId);
    }
    renderPad();
  }

  function pressButton(id) {
    const button = (board.buttons || []).find((candidate) => candidate.id === id);
    if (!button || pressing.has(id)) return;
    const [domain, service] = button.service;
    if (button.toggles) expected.set(button.entity_id, shownState(button) === "on" ? "off" : "on");
    failed.delete(id);
    const press = {
      entity:  button.entity_id,
      callId:  null,
      timeout: setTimeout(() => settlePress(id, false), PRESS_TIMEOUT_MS),
    };
    pressing.set(id, press);
    press.callId = appHass() ? hassCall(domain, service, { entity_id: button.entity_id, ...(button.data || {}) }) : null;
    if (!press.callId) {
      send(`${app.dataset.buttonsUrl}/${encodeURIComponent(id)}/press`, { method: "POST" })
        .then(() => settlePress(id, true))
        .catch(() => settlePress(id, false));
    }
    renderPad();
  }

  onApp("hass-result", (detail) => {
    pressing.forEach((press, buttonId) => {
      if (press.callId === detail.id) settlePress(buttonId, !!detail.ok);
    });
  });

  onApp("hass-state", (detail) => {
    if (!detail.entity_id) return;
    states = { ...states, [detail.entity_id]: detail };
    expected.delete(detail.entity_id);
    renderPad();
  });
  onApp("hass-connection", () => watchButtons());

  // ---- settings -----------------------------------------------------------

  closeOnBackdrop(settingsSheet, () => {
    if (!managing) closeSheet(settingsSheet);
  });

  // On /kitchen/settings the settings are the page, so an editor opens over
  // them rather than in their place.
  function hideSettings() {
    if (!managing) closeSheet(settingsSheet);
  }

  // A change that arrives while a row is held waits for it to be let go.
  let settingsHeld = false;
  let settingsStale = false;
  settingsSheet.addEventListener("pointerdown", () => {
    settingsHeld = true;
  });
  ["pointerup", "pointercancel"].forEach((type) => {
    window.addEventListener(type, () => {
      settingsHeld = false;
      if (settingsStale) repaintSettings();
    }, true);
  });

  function repaintSettings() {
    if (settingsSheet.hidden) return;
    settingsStale = settingsHeld;
    if (!settingsHeld) openSettings();
  }

  async function saveSettings(patch) {
    const settings = await send(app.dataset.settingsUrl, { method: "PATCH", body: patch });
    const household = board.household || board.members || [];
    keepBoard({
      settings,
      members: household.filter((member) => (settings.member_ids || []).includes(member.id)),
    });
    settleWhose();
    renderWhose();
  }

  function info(text) {
    return el("span", { class: "kb-info", title: text, "aria-label": text, tabindex: "0" }, icon("ti-mdi-information_outline"));
  }

  function section(title, note, body) {
    return el("section", { class: "kb-settings-section" }, [
      el("h3", { class: "kb-settings-label" }, [title, note ? info(note) : null]),
      body,
    ]);
  }

  // A switch row that saves the moment it's flipped, greyed until the server
  // has it.
  function switchRow(label, on, onFlip) {
    const input = el("input", { type: "checkbox", class: "kb-switch-input", role: "switch" });
    input.checked = on;
    input.addEventListener("change", async () => {
      input.disabled = true;
      try {
        await onFlip(input.checked);
      } catch (_) {
        input.checked = !input.checked;
      } finally {
        input.disabled = false;
      }
    });
    return el("label", { class: "kb-row" }, [
      el("span", { class: "kb-row-label", text: label }),
      el("span", { class: "kb-switch" }, [input, el("span", { class: "kb-switch-track", "aria-hidden": "true" })]),
    ]);
  }

  function softOffSlider() {
    const settings = board.settings || {};
    const choices = settings.soft_off_choices || [0, 5, 10, 15, 30, 45, 60, 120];
    // Never sits at the far end, after the longest wait, where "longer" leads.
    const ordered = choices.filter(Boolean).concat(choices.includes(0) ? [0] : []);
    const label = (minutes) => (minutes ? lengthLabel(minutes * 60) : "Never");
    const index = Math.max(0, ordered.indexOf(settings.soft_off_minutes ?? 30));
    const value = el("span", { class: "kb-slider-value", text: label(ordered[index]) });
    const input = el("input", {
      type:  "range",
      class: "kb-slider",
      min:   "0",
      max:   String(ordered.length - 1),
      step:  "1",
      value: String(index),
      "aria-label": "Screen off after",
    });
    input.addEventListener("input", () => {
      value.textContent = label(ordered[Number(input.value)]);
    });
    input.addEventListener("change", async () => {
      input.disabled = true;
      try {
        await saveSettings({ soft_off_minutes: ordered[Number(input.value)] });
      } catch (_) {
        input.value = String(Math.max(0, ordered.indexOf(board.settings?.soft_off_minutes ?? 30)));
        value.textContent = label(ordered[Number(input.value)]);
      } finally {
        input.disabled = false;
      }
    });
    return el("div", { class: "kb-slider-row" }, [input, value]);
  }

  function editButton(name, onclick) {
    return el("button", { type: "button", class: "kb-icon-btn", title: "Edit", "aria-label": `Edit ${name}`, onclick }, icon("ti-mdi-pencil"));
  }

  // The quick timers and the buttons as one list, in the pad's order, either
  // kind dragged anywhere in it.
  function padRows() {
    const list = el("div", { class: "kb-rows" }, padItems().map(({ key, quick, button }) => {
      if (quick) {
        return el("div", { class: "kb-row kb-button-row", "data-key": key }, [
          rowHandle(),
          el("span", { class: "kb-row-swatch", style: `--swatch:${quick.color || QUICK_COLOR}` }, icon("ti-mdi-timer")),
          el("span", { class: "kb-row-text" }, [
            el("span", { class: "kb-row-label", text: quick.name }),
            el("span", { class: "kb-row-sub", text: [quick.temperature, lengthLabel(quick.seconds)].filter(Boolean).join(" · ") }),
          ]),
          editButton(quick.name, () => openQuickEditor(quick)),
        ]);
      }
      return el("div", { class: "kb-row kb-button-row", "data-key": key }, [
        rowHandle(),
        el("span", { class: "kb-row-swatch", style: `--swatch:${button.color}` }, button.icon
          ? iconNode(button)
          : icon(DOMAIN_ICONS[button.entity_id.split(".")[0]] || "ti-mdi-flash")),
        el("span", { class: "kb-row-text" }, [
          el("span", { class: "kb-row-label", text: button.name }),
          el("span", { class: "kb-row-sub", text: button.entity_id }),
        ]),
        editButton(button.name, () => openEditor(button)),
      ]);
    }));
    sortableRows(list, ".kb-button-row", async (rows) => {
      const keys = rows.map((row) => row.dataset.key);
      try {
        keepPad(await send(app.dataset.padOrderUrl, { method: "POST", body: { keys } }));
        renderPad();
      } catch (_) {
        openSettings();
      }
    });
    return el("div", {}, [
      list,
      el("div", { class: "kb-add-row" }, [
        el("button", { type: "button", class: "kb-btn kb-add", onclick: () => openQuickEditor(null) }, [icon("ti-mdi-timer"), "Add a timer"]),
        el("button", { type: "button", class: "kb-btn kb-add", onclick: () => openEditor(null) }, [icon("ti-mdi-plus"), "Add a button"]),
      ]),
    ]);
  }

  // Drawn again in place, where it was scrolled to, when the board changes.
  function openSettings() {
    const scroller = () => (managing ? settingsSheet : settingsSheet.querySelector(".kb-sheet"));
    const top = scroller()?.scrollTop || 0;
    const household = board.household || board.members || [];
    const chosen = new Set(board.settings?.member_ids ?? household.map((member) => member.id));
    settingsSheet.replaceChildren(el("div", { class: "kb-sheet kb-settings" }, [
      sheetHead(managing ? "Kitchen settings" : "Kitchen"),
      section(
        "Recipes",
        "The recipes on the kitchen's tabs, in their order. Hold the grip to move one. A recipe is on the kitchen by its \"kitchen\" tag.",
        recipeRows(),
      ),
      section(
        "Buttons",
        "Quick timers, and buttons that run something in Home Assistant straight from this tablet, in the order they sit on the pad. Hold the grip to move one.",
        padRows(),
      ),
      household.length > 1 ? section(
        "Timers can go to",
        "Who shows on the switch along the top. A timer started for someone is also theirs, in their Familiar.",
        el("div", { class: "kb-rows" }, household.map((member) => switchRow(member.name, chosen.has(member.id), (on) => {
          const next = new Set(board.settings?.member_ids ?? household.map((other) => other.id));
          if (on) next.add(member.id);
          else next.delete(member.id);
          return saveSettings({ member_ids: household.map((other) => other.id).filter((other) => next.has(other)) });
        }))),
      ) : null,
      section(
        "Screen off after",
        "With nothing touched and no timer running, the screen goes black. Nothing stops; a tap brings it back.",
        softOffSlider(),
      ),
      managing ? null : doneButton(settingsSheet),
    ]));
    settingsSheet.hidden = false;
    scroller().scrollTop = top;
  }

  // ---- the kitchen's recipes ------------------------------------------------

  // The recipes the kitchen shows, in its tabs' order, each one taken off with
  // its ×.
  function recipeRows() {
    const recipes = board.recipes || [];
    const list = el("div", { class: "kb-rows" }, recipes.map((recipe) => {
      const row = el("div", { class: "kb-row kb-button-row", "data-id": String(recipe.id) }, [
        rowHandle(),
        el("span", { class: "kb-row-text" }, [
          el("span", { class: "kb-row-label", text: recipe.title }),
          recipe.tags?.length ? el("span", { class: "kb-row-sub", text: recipe.tags.join(" · ") }) : null,
        ]),
      ]);
      row.append(el("button", {
        type:         "button",
        class:        "kb-icon-btn",
        title:        "Take off the kitchen",
        "aria-label": `Take ${recipe.title} off the kitchen`,
        onclick:      async (e) => {
          const button = e.currentTarget;
          button.disabled = true;
          try {
            await showOnKitchen(recipe.id, false);
          } catch (_) {
            row.dataset.failed = "true";
            button.disabled = false;
          }
        },
      }, icon("ti-mdi-close")));
      return row;
    }));
    sortableRows(list, ".kb-button-row", (rows) => {
      const ids = rows.map((row) => Number(row.dataset.id));
      keepBoard({ recipes: ids.map((id) => recipes.find((recipe) => recipe.id === id)).filter(Boolean) });
      renderRecipes();
      saveSettings({ recipe_order: ids }).catch(() => refreshBoard());
    });
    return el("div", {}, [
      list,
      el("div", { class: "kb-add-row" }, [
        el("button", { type: "button", class: "kb-btn kb-add", onclick: openRecipePicker }, [icon("ti-mdi-plus"), "Add a recipe"]),
      ]),
    ]);
  }

  async function showOnKitchen(id, shown) {
    const saved = await send(`${app.dataset.recipesUrl}/${encodeURIComponent(id)}`, { method: "PATCH", body: { shown } });
    keepBoard({ recipes: saved.recipes });
    renderRecipes();
    repaintSettings();
  }

  // Every household recipe the kitchen doesn't show yet; a tap puts it on.
  // The search narrows a long list where there's a keyboard worth using.
  const pickerSheet = app.querySelector("[data-kb-recipe-picker]");

  function closeRecipePicker() {
    pickerSheet.hidden = true;
    pickerSheet.replaceChildren();
    openSettings();
  }

  closeOnBackdrop(pickerSheet, () => closeRecipePicker());

  async function openRecipePicker() {
    const search = el("input", {
      type:        "search",
      class:       "kb-input basic",
      placeholder: "Search recipes…",
      "data-1p-ignore": "true",
      "data-lpignore":  "true",
    });
    const list = el("div", { class: "kb-rows kb-picker-list" }, el("p", { class: "kb-picker-note", text: "Loading…" }));
    const error = el("p", { class: "kb-error", hidden: true });
    let choices = [];
    const paint = () => {
      const words = search.value.toLowerCase().split(/\s+/).filter(Boolean);
      const shown = choices.filter((choice) => words.every((word) => choice.title.toLowerCase().includes(word)));
      list.replaceChildren(...(shown.length ? shown.map((choice) => el("button", {
        type:    "button",
        class:   "kb-row kb-picker-row",
        onclick: async (e) => {
          const button = e.currentTarget;
          button.disabled = true;
          try {
            await showOnKitchen(choice.id, true);
            closeRecipePicker();
          } catch (problem) {
            error.textContent = problem.message;
            error.hidden = false;
            button.disabled = false;
          }
        },
      }, [
        el("span", { class: "kb-row-text" }, [
          el("span", { class: "kb-row-label", text: choice.title }),
          choice.from ? el("span", { class: "kb-row-sub", text: choice.from }) : null,
        ]),
        icon("ti-mdi-plus"),
      ])) : [el("p", { class: "kb-picker-note", text: choices.length ? "Nothing matches." : "Every recipe is on the kitchen already." })]));
    };
    search.addEventListener("input", paint);
    pickerSheet.replaceChildren(el("div", { class: "kb-sheet kb-picker" }, [
      sheetHead("Add a recipe"),
      search,
      error,
      list,
      el("div", { class: "kb-sheet-actions" }, [
        el("button", { type: "button", class: "kb-btn", text: "Cancel", onclick: closeRecipePicker }),
      ]),
    ]));
    hideSettings();
    pickerSheet.hidden = false;
    try {
      choices = (await send(app.dataset.recipesUrl)).recipes || [];
      paint();
    } catch (problem) {
      list.replaceChildren();
      error.textContent = problem.message;
      error.hidden = false;
    }
  }

  app.querySelector("[data-kb-settings]").addEventListener("click", openSettings);

  // ---- a button's editor --------------------------------------------------

  const editorSheet = app.querySelector("[data-kb-editor]");
  const editorForm = editorSheet.querySelector("[data-kb-editor-form]");
  const editorName = editorSheet.querySelector("[data-kb-editor-name]");
  const editorStack = editorSheet.querySelector("[data-icon-stack]");
  const editorIcon = editorStack.querySelector("[data-icon-hidden]");
  const editorColors = editorSheet.querySelector("[data-kb-editor-colors]");
  const editorSearch = editorSheet.querySelector("[data-kb-editor-search]");
  const editorResults = editorSheet.querySelector("[data-kb-editor-results]");
  const editorChosen = editorSheet.querySelector("[data-kb-editor-chosen]");
  const editorError = editorSheet.querySelector("[data-kb-editor-error]");
  const editorLevelField = editorSheet.querySelector("[data-kb-editor-level-field]");
  const editorLevel = editorSheet.querySelector("[data-kb-editor-level]");
  const editorDelete = editorSheet.querySelector("[data-kb-editor-delete]");
  bindIconStack(editorStack);
  IconPool.load?.();
  let editing = null;
  let entity = null;
  let color = BUTTON_COLORS[0];
  let searchToken = 0;
  let searchTimer = null;

  function paintColors() {
    editorColors.replaceChildren(...BUTTON_COLORS.map((swatch) => el("button", {
      type:           "button",
      class:          "kb-swatch",
      role:           "radio",
      "aria-checked": String(swatch === color),
      "aria-label":   swatch,
      style:          `--swatch:${swatch}`,
      onclick:        () => {
        color = swatch;
        paintColors();
      },
    })));
  }

  function paintChosen() {
    editorChosen.hidden = !entity;
    editorSearch.hidden = !!entity;
    editorResults.hidden = !!entity;
    // Only a light can be set to a brightness.
    editorLevelField.hidden = !entity?.entity_id?.startsWith("light.");
    if (!entity) return;
    editorChosen.replaceChildren(
      el("span", { class: "kb-row-text" }, [
        el("span", { class: "kb-row-label", text: entity.name }),
        el("span", { class: "kb-row-sub", text: entity.entity_id }),
      ]),
      el("button", {
        type:    "button",
        class:   "kb-btn",
        text:    "Change",
        onclick: () => {
          entity = null;
          paintChosen();
          editorSearch.focus();
        },
      }),
    );
  }

  async function search() {
    const query = editorSearch.value.trim();
    const token = ++searchToken;
    if (!query) {
      editorResults.replaceChildren();
      return;
    }
    editorResults.replaceChildren(el("p", { class: "kb-muted", text: "Looking…" }));
    let found = [];
    let failedSearch = false;
    try {
      found = (await send(`${app.dataset.entitiesUrl}?q=${encodeURIComponent(query)}`)).entities || [];
    } catch (_) {
      failedSearch = true;
    }
    if (token !== searchToken) return;
    if (!found.length) {
      editorResults.replaceChildren(el("p", {
        class: "kb-muted",
        text:  failedSearch ? "Home Assistant can't be reached right now." : "Nothing in Home Assistant matches that.",
      }));
      return;
    }
    editorResults.replaceChildren(...found.map((match) => el("button", {
      type:    "button",
      class:   "kb-row kb-entity",
      onclick: () => {
        entity = match;
        if (!editorName.value.trim()) editorName.value = match.name;
        paintChosen();
      },
    }, [
      el("span", { class: "kb-row-text" }, [
        el("span", { class: "kb-row-label", text: match.name }),
        el("span", { class: "kb-row-sub", text: match.entity_id }),
      ]),
      match.state ? el("span", { class: "kb-entity-state", text: match.state }) : null,
    ])));
  }

  editorSearch.addEventListener("input", () => {
    clearTimeout(searchTimer);
    searchTimer = setTimeout(search, 250);
  });

  function openEditor(button) {
    editing = button;
    entity = button ? { entity_id: button.entity_id, name: button.name } : null;
    color = button?.color || BUTTON_COLORS[0];
    editorSheet.querySelector("[data-kb-editor-title]").textContent = button ? "Edit button" : "New button";
    editorName.value = button?.name || "";
    editorLevel.value = button?.level ?? "";
    editorStack.__setIconValue?.(button?.icon_ref || "", { silent: true });
    if (!editorStack.__setIconValue) editorIcon.value = "";
    editorSearch.value = "";
    editorResults.replaceChildren();
    editorError.hidden = true;
    editorDelete.hidden = !button;
    paintColors();
    paintChosen();
    hideSettings();
    editorSheet.hidden = false;
  }

  function closeEditor() {
    editorSheet.hidden = true;
    openSettings();
  }

  editorSheet.querySelector("[data-kb-editor-cancel]").addEventListener("click", closeEditor);
  closeOnBackdrop(editorSheet, () => closeEditor());

  editorForm.addEventListener("submit", async (e) => {
    e.preventDefault();
    if (!entity) {
      editorError.textContent = "Pick something in Home Assistant for this button.";
      editorError.hidden = false;
      return;
    }
    const save = editorSheet.querySelector("[data-kb-editor-save]");
    save.disabled = true;
    try {
      const url = editing ? `${app.dataset.buttonsUrl}/${encodeURIComponent(editing.id)}` : app.dataset.buttonsUrl;
      const saved = await send(url, {
        method: editing ? "PATCH" : "POST",
        body:   {
          button: {
            name:      editorName.value.trim(),
            icon:      editorIcon.value,
            color,
            entity_id: entity.entity_id,
            level:     editorLevelField.hidden ? "" : editorLevel.value.trim(),
          },
        },
      });
      keepPad(saved);
      watchButtons();
      renderPad();
      closeEditor();
    } catch (error) {
      editorError.textContent = error.message;
      editorError.hidden = false;
    } finally {
      save.disabled = false;
    }
  });

  editorDelete.addEventListener("click", async () => {
    if (!editing) return;
    try {
      const saved = await send(`${app.dataset.buttonsUrl}/${encodeURIComponent(editing.id)}`, { method: "DELETE" });
      keepPad(saved);
      renderPad();
      closeEditor();
    } catch (error) {
      editorError.textContent = error.message;
      editorError.hidden = false;
    }
  });

  // ---- a quick timer's editor ---------------------------------------------

  const quickSheet = app.querySelector("[data-kb-quick-editor]");

  function closeQuickEditor() {
    quickSheet.hidden = true;
    openSettings();
  }

  closeOnBackdrop(quickSheet, () => closeQuickEditor());

  function openQuickEditor(quick) {
    const name = el("input", { type: "text", class: "kb-input basic", maxlength: "40", placeholder: "Pizza 425°" });
    name.value = quick ? quick.label || "" : "";
    const length = el("input", { type: "text", class: "kb-input basic", placeholder: DURATION_PLACEHOLDER });
    length.value = quick ? formatDurationShort(quick.seconds) : "";
    const read = el("span", { class: "familiar-arg-read" });
    const paintRead = () => {
      read.textContent = durationRead(length.value);
      read.dataset.unreadable = String(!!length.value.trim() && parseDuration(length.value.trim()) == null);
    };
    length.addEventListener("input", paintRead);
    paintRead();
    const error = el("p", { class: "kb-error", hidden: true });
    const save = el("button", { type: "submit", class: "kb-btn kb-btn-primary", text: "Save" });
    const fail = (message) => {
      error.textContent = message;
      error.hidden = false;
    };
    const remove = async () => {
      try {
        keepPad(await send(`${app.dataset.quickTimersUrl}/${encodeURIComponent(quick.id)}`, { method: "DELETE" }));
        renderPad();
        closeQuickEditor();
      } catch (problem) {
        fail(problem.message);
      }
    };
    const form = el("form", { class: "kb-sheet kb-editor basic", autocomplete: "off" }, [
      el("div", { class: "kb-sheet-head" }, el("span", { class: "kb-sheet-title", text: quick ? "Edit timer" : "New timer" })),
      el("label", { class: "kb-field" }, [
        el("span", { class: "kb-field-label" }, ["Name", info("A temperature in the name, like \"Pizza 425°\", shows on the circle.")]),
        name,
      ]),
      el("label", { class: "kb-field" }, [el("span", { class: "kb-field-label", text: "Length" }), length, read]),
      error,
      el("div", { class: "kb-sheet-actions" }, [
        quick ? el("button", { type: "button", class: "kb-btn kb-btn-danger", text: "Delete", onclick: remove }) : null,
        el("button", { type: "button", class: "kb-btn", text: "Cancel", onclick: closeQuickEditor }),
        save,
      ]),
    ]);
    form.addEventListener("submit", async (e) => {
      e.preventDefault();
      const seconds = parseDuration(length.value.trim());
      if (!seconds) {
        fail("Give the timer a length, like 12m.");
        return;
      }
      save.disabled = true;
      try {
        const url = quick ? `${app.dataset.quickTimersUrl}/${encodeURIComponent(quick.id)}` : app.dataset.quickTimersUrl;
        keepPad(await send(url, { method: quick ? "PATCH" : "POST", body: { name: name.value.trim(), seconds } }));
        renderPad();
        closeQuickEditor();
      } catch (problem) {
        fail(problem.message);
      } finally {
        save.disabled = false;
      }
    });
    quickSheet.replaceChildren(form);
    hideSettings();
    quickSheet.hidden = false;
  }

  // ---- the queue ----------------------------------------------------------

  const queueBadge = app.querySelector("[data-kb-queue]");
  closeOnBackdrop(queueSheet, () => closeSheet(queueSheet));
  closeOnBackdrop(timerSheet, () => closeSheet(timerSheet));

  function renderQueue() {
    const entries = timers.waiting();
    queueBadge.hidden = !entries.length;
    queueBadge.textContent = String(entries.length);
    queueBadge.dataset.loud = String(entries.some((entry) => entry.loud || entry.failed));
    if (!queueSheet.hidden) openQueue();
  }

  // Waiting taps, oldest first, and any the server turned down with its reason.
  // Removing a refused one dismisses it.
  function openQueue() {
    const entries = timers.waiting();
    if (!entries.length) return closeSheet(queueSheet);
    queueSheet.replaceChildren(el("div", { class: "kb-sheet" }, [
      sheetHead("Waiting to send"),
      el("div", { class: "kb-rows" }, entries.map((entry) => el("div", {
        class:         "kb-row",
        "data-failed": String(!!entry.failed),
      }, [
        el("span", { class: "kb-row-text" }, [
          el("span", { class: "kb-row-label", text: entry.failed ? `${entry.label || entry.kind}: ${entry.reason || "refused"}` : entry.label || entry.kind }),
          el("span", {
            class: "kb-row-sub",
            text:  new Date(entry.queued_at).toLocaleTimeString([], { hour: "numeric", minute: "2-digit" }),
          }),
        ]),
        el("button", {
          type:    "button",
          class:   "kb-btn",
          text:    "Remove",
          onclick: () => {
            timers.forget(entry.qid);
            renderQueue();
          },
        }),
      ]))),
      doneButton(queueSheet),
    ]));
    queueSheet.hidden = false;
  }

  queueBadge.addEventListener("click", openQueue);

  // ---- soft-off -----------------------------------------------------------

  const cover = app.querySelector("[data-kb-cover]");
  let lastTouchAt = now();
  let lastTimerAt = 0;
  let softOff = false;
  let idleReported = null;

  function goSoftOff() {
    if (softOff) return;
    softOff = true;
    cover.hidden = false;
    cover.dataset.waking = "false";
    setSoftOff(true);
    pins = pinsAfterSleep(pins);
    renderRecipes();
    forgetPlaces();
  }

  // Back on at once. The cover stays a moment, see-through, so the tap that
  // woke it can't also press whatever is under the finger.
  function wake() {
    lastTouchAt = now();
    if (!softOff) return;
    softOff = false;
    setSoftOff(false);
    cover.dataset.waking = "true";
    setTimeout(() => {
      if (!softOff) cover.hidden = true;
    }, 450);
  }

  cover.addEventListener("pointerdown", (e) => {
    e.preventDefault();
    e.stopPropagation();
    wake();
  });
  cover.addEventListener("click", (e) => {
    e.preventDefault();
    e.stopPropagation();
  });

  // The tablet's Screen switch in Home Assistant blanks and wakes this one too.
  onApp("screen", (detail) => (detail?.on ? wake() : goSoftOff()));

  app.querySelector("[data-kb-soft-off]").addEventListener("click", (e) => {
    e.stopPropagation();
    goSoftOff();
  });

  // A touch on the cover only wakes the screen, so it isn't the tablet being
  // used: held pins stay held through it.
  ["pointerdown", "keydown", "wheel"].forEach((type) => {
    window.addEventListener(type, (e) => {
      lastTouchAt = now();
      if (softOff || cover.contains(e.target)) return;
      const released = releasePins(pins);
      if (released === pins) return;
      pins = released;
      saveTabs();
    }, { capture: true, passive: true });
  });

  function idleNow() {
    return isIdle({ now: now(), lastTouchAt, lastTimerAt, softOff });
  }

  // ---- deploys ------------------------------------------------------------

  if (new URLSearchParams(location.search).has("_bust")) {
    const clean = new URL(location.href);
    clean.searchParams.delete("_bust");
    history.replaceState(history.state, "", clean.toString());
  }

  async function reload() {
    const url = new URL(location.href);
    url.searchParams.set("_bust", Date.now().toString(36));
    if (!(await pageReady(url.toString()))) throw new Error("server not ready");
    location.replace(url.toString());
  }

  // Held until nobody's cooking: never out from under someone mid-recipe.
  const countdown = initReloadCountdown({
    el:     app.querySelector("[data-reload-countdown]"),
    reload,
    held:   () => !idleNow(),
  });

  async function checkDeploy() {
    const mine = document.querySelector('meta[name="familiar-version"]')?.content;
    if (!mine || !app.dataset.versionUrl) return;
    try {
      const res = await fetch(app.dataset.versionUrl, {
        credentials: "same-origin",
        cache:       "no-store",
        headers:     { Accept: "application/json" },
      });
      if (!res.ok) return;
      const version = (await res.json())?.version;
      if (updateWanted(version, mine)) countdown.start();
    } catch (_) {}
  }

  // ---- the clock ----------------------------------------------------------

  function tick() {
    if (managing) return;
    const list = timers.all();
    if (list.length) lastTimerAt = now();
    list.forEach((timer) => {
      const entry = cells.get(`timer:${timer.key}`);
      if (entry) paintRunning(entry.node, timer);
    });
    ringAsNeeded(list);
    paintSheet();

    const minutes = board.settings?.soft_off_minutes ?? 30;
    if (!softOff && !ringing.size && softOffDue({ now: now(), lastTouchAt, lastTimerAt, minutes })) {
      goSoftOff();
    }
    const idle = idleNow();
    if (idle !== idleReported) {
      idleReported = idle;
      setIdle(idle);
    }
  }

  // ---- going ----------------------------------------------------------------

  function renderAll() {
    renderWhose();
    renderPad();
    renderRecipes();
    renderQueue();
  }

  // Inside the Hearth app the app keeps the offline copy; elsewhere the
  // Familiar worker does.
  if (!inHearthApp() && "serviceWorker" in navigator) {
    navigator.serviceWorker.register("/familiar_worker.js", { scope: "/" }).catch(() => {});
  }

  if (!managing) armAudioWarmup();
  // Adopting repaints the pad, so it waits until everything the pad draws with
  // has been set up.
  if (!managing) timers.adopt(board.timers);
  renderAll();
  if (managing) openSettings();
  // Opening on a recipe whose tab is off along the strip brings the tab in.
  tabsEl.querySelector('[aria-pressed="true"]')?.scrollIntoView({ inline: "nearest", block: "nearest" });
  watchButtons();
  setInterval(tick, TICK_MS);

  const reconnect = () => {
    timers.flush();
    flushMenu();
    timers.refresh();
    refreshBoard();
    checkDeploy();
  };
  Monitor.subscribe("kitchen", {
    received: (message) => {
      const data = message?.data ?? message;
      receiveSent(data?.sent);
      if (data?.changed) refreshSoon();
    },
  });
  (board.sent || []).forEach(receiveSent);
  Monitor.subscribe("timers", {
    connected: reconnect,
    received:  () => timers.refresh(),
  });
  window.addEventListener("online", reconnect);
  onApp("resume", reconnect);
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "visible") reconnect();
  });
  reconnect();
}

if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", boot);
else boot();

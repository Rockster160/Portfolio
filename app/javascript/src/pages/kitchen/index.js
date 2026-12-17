// The kitchen wall tablet (/kitchen): quick timers, the recipes marked for the
// kitchen, the lights, and a screen that looks off when nobody's cooking.
//
// Everything is a tap: browsing recipes is tags then titles, a recipe opens
// pinned to a tab, and the settings are lists of choices. It opens from the
// kept copy with no connection, drawing from the newer of the page's own data
// and the last data saved on the device, and its timers never need the server
// (see ./timers.js).
import {
  appInfo,
  durableStorage,
  hassCall,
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
import { createKitchenTimers } from "./timers";
import {
  clock,
  groupRecipes,
  isIdle,
  lengthLabel,
  nearerHalf,
  pin,
  remainingMs,
  settle,
  show,
  softOffDue,
  takeSent,
  timerState,
  unpin,
} from "./logic";

const BOARD_KEY = "kitchen.board";
const WHOSE_KEY = "kitchen.whose";
const PINS_KEY = "kitchen.pins";
const SENT_KEY = "kitchen.sent";
const TAKEN_KEY = "kitchen.sent_taken";
const HOLD_MS = 550;
const TICK_MS = 500;
const ADJUSTMENTS = [
  { label: "−5m", seconds: -300 },
  { label: "−1m", seconds: -60 },
  { label: "−30s", seconds: -30 },
  { label: "+30s", seconds: 30 },
  { label: "+1m", seconds: 60 },
  { label: "+5m", seconds: 300 },
];

function el(tag, attrs = {}, children = []) {
  const node = document.createElement(tag);
  Object.entries(attrs).forEach(([key, value]) => {
    if (value == null || value === false) return;
    if (key === "text") node.textContent = value;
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

function readJson(storage, key, fallback) {
  try {
    const value = JSON.parse(storage.getItem(key) || "null");
    return value ?? fallback;
  } catch (_) {
    return fallback;
  }
}

function boot() {
  const app = document.querySelector("[data-kitchen]");
  if (!app) return;

  const storage = durableStorage();
  const now = () => Date.now();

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

  async function refreshBoard() {
    try {
      const res = await fetch(app.dataset.dataUrl, {
        credentials: "same-origin",
        headers:     { Accept: "application/json" },
      });
      if (!res.ok) return;
      board = await res.json();
      storage.setItem(BOARD_KEY, JSON.stringify(board));
      settleWhose();
      renderAll();
      (board.sent || []).forEach(receiveSent);
    } catch (_) {}
  }

  // ---- whose timer --------------------------------------------------------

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
    whoseEl.replaceChildren(...choices.map((choice) => el("button", {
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
        renderWhose();
      },
    })));
  }

  // ---- timers -------------------------------------------------------------

  const timers = createKitchenTimers({
    timersUrl: app.dataset.timersUrl,
    me:        board.me,
    onChange:  () => {
      renderTimers();
      renderQueue();
    },
  });

  const runningEl = app.querySelector("[data-kb-running]");
  const quickEl = app.querySelector("[data-kb-quick]");
  const tiles = new Map();
  const ringing = new Set();

  function ownerName(owner) {
    if (owner === "device") return null;
    return (board.members || []).find((member) => String(member.id) === String(owner))?.name;
  }

  function startTimer({ name, seconds, temperature }) {
    timers.start({ name, seconds, temperature, owner: whose });
  }

  // A tap and a hold on the same tile mean different things, and a scroll that
  // starts on one means neither.
  function pressable(node, { onTap, onHold }) {
    let timer = null;
    let held = false;
    let startY = 0;
    node.addEventListener("pointerdown", (e) => {
      held = false;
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
      if (Math.abs(e.clientY - startY) > 12) clearTimeout(timer);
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

  function timerTile(timer) {
    const node = el("button", { type: "button", class: "kb-tile kb-run" }, [
      el("span", { class: "kb-tile-name", text: timer.name }),
      el("span", { class: "kb-tile-meta" }),
      el("span", { class: "kb-tile-time" }),
      el("span", { class: "kb-tile-bar" }, el("span")),
    ]);
    pressable(node, {
      onTap:  () => {
        const current = timers.all().find((other) => other.key === timer.key);
        if (current && timerState(current, now()) === "ringing") timers.stop(timer.key);
        else openTimerSheet(timer.key);
      },
      onHold: () => openTimerSheet(timer.key),
    });
    return node;
  }

  function paintTile(node, timer) {
    const state = timerState(timer, now());
    const left = remainingMs(timer, now());
    node.dataset.state = state;
    const owner = ownerName(timer.owner);
    node.querySelector(".kb-tile-meta").textContent =
      [timer.temperature, owner].filter(Boolean).join(" · ");
    node.querySelector(".kb-tile-time").textContent = clock(left);
    const done = timer.duration_ms ? 100 - (Math.max(0, left) / timer.duration_ms) * 100 : 100;
    node.querySelector(".kb-tile-bar span").style.width = `${Math.min(100, Math.max(0, done))}%`;
  }

  function renderTimers() {
    const list = timers.all().sort((a, b) => remainingMs(a, now()) - remainingMs(b, now()));
    const keys = new Set(list.map((timer) => timer.key));
    tiles.forEach((node, key) => {
      if (keys.has(key)) return;
      node.remove();
      tiles.delete(key);
    });
    list.forEach((timer) => {
      let node = tiles.get(timer.key);
      if (!node) {
        node = timerTile(timer);
        tiles.set(timer.key, node);
      }
      paintTile(node, timer);
      runningEl.appendChild(node);
    });
    runningEl.hidden = !list.length;
    ringAsNeeded(list);
  }

  function ringAsNeeded(list) {
    const ringingNow = new Set(
      list.filter((timer) => timerState(timer, now()) === "ringing").map((timer) => timer.key),
    );
    ringingNow.forEach((key) => {
      if (ringing.has(key)) return;
      ringing.add(key);
      startTimerSound(key, { chime: "soft", cadence: "10s" });
      wake();
    });
    ringing.forEach((key) => {
      if (ringingNow.has(key)) return;
      ringing.delete(key);
      stopTimerSound(key);
    });
  }

  function quickTile(quick) {
    const node = el("button", { type: "button", class: "kb-tile kb-quick-tile" }, [
      el("span", { class: "kb-tile-name", text: quick.name }),
      el("span", { class: "kb-tile-meta", text: quick.temperature || "" }),
      el("span", { class: "kb-tile-time", text: lengthLabel(quick.seconds) }),
    ]);
    if (quick.color) node.style.setProperty("--kb-tile-accent", quick.color);
    pressable(node, { onTap: () => startTimer(quick) });
    return node;
  }

  function renderQuick() {
    quickEl.replaceChildren(...(board.quick_timers || []).map(quickTile));
  }

  // ---- a running timer's settings ------------------------------------------

  const timerSheet = app.querySelector("[data-kb-timer-sheet]");
  let sheetKey = null;

  function closeSheet(sheet) {
    sheet.hidden = true;
    sheet.replaceChildren();
    if (sheet === timerSheet) sheetKey = null;
  }

  [timerSheet].forEach((sheet) => {
    sheet.addEventListener("click", (e) => {
      if (e.target === sheet) closeSheet(sheet);
    });
  });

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
      el("div", { class: "kb-sheet-head" }, [
        el("span", { class: "kb-sheet-title", text: timer.name }),
        el("span", { class: "kb-sheet-time", "data-kb-sheet-time": true }),
      ]),
      el("div", { class: "kb-sheet-row" }, ADJUSTMENTS.map((step) =>
        el("button", { type: "button", class: "kb-chip", text: step.label, onclick: adjust(step.seconds) }),
      )),
      el("div", { class: "kb-sheet-row" }, [
        state === "paused"
          ? el("button", { type: "button", class: "kb-chip", text: "Resume", onclick: () => timers.resume(key) })
          : el("button", { type: "button", class: "kb-chip", text: "Pause", onclick: () => timers.pause(key) }),
        el("button", { type: "button", class: "kb-chip", text: "Restart", onclick: () => timers.restart(key) }),
        el("button", {
          type:    "button",
          class:   "kb-chip kb-chip-stop",
          text:    "Cancel timer",
          onclick: () => {
            timers.stop(key);
            closeSheet(timerSheet);
          },
        }),
      ]),
      el("button", { type: "button", class: "kb-sheet-done", text: "Done", onclick: () => closeSheet(timerSheet) }),
    ]));
    timerSheet.hidden = false;
    paintSheet();
  }

  function paintSheet() {
    if (!sheetKey) return;
    const timer = timers.all().find((other) => other.key === sheetKey);
    if (!timer) return closeSheet(timerSheet);
    const time = timerSheet.querySelector("[data-kb-sheet-time]");
    if (time) time.textContent = clock(remainingMs(timer, now()));
  }

  // ---- recipes ------------------------------------------------------------

  const panesEl = app.querySelector("[data-kb-panes]");
  const tabsEl = app.querySelector("[data-kb-tabs]");
  const saved = readJson(storage, PINS_KEY, { pins: [], view: { left: null, right: null } });
  let pins = saved.pins || [];
  let view = saved.view || { left: null, right: null };
  let browsing = { open: false, group: null };
  const struck = new Set();

  // Recipes sent from a phone (KitchenSend), marked for the kitchen or not.
  // Kept in this page's session: they stay through reloads and deploys, and go
  // with a restart, a page that lost its memory, or the × on the recipe.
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

  function saveSent() {
    try {
      session?.setItem(SENT_KEY, JSON.stringify(sentRecipes));
    } catch (_) {}
  }

  function recipeById(id) {
    return (board.recipes || []).find((recipe) => recipe.id === id) || sentRecipes[id] || null;
  }

  // Opens a sent recipe the first time this tablet sees it, then tells the
  // server it's here. Seen again (the server didn't hear the first answer), it
  // only answers again.
  function receiveSent(sent) {
    if (!sent?.key) return;
    const took = takeSent(taken, sent);
    if (took.open) {
      taken = took.taken;
      storage.setItem(TAKEN_KEY, JSON.stringify(taken));
      sentRecipes[took.open.id] = took.open;
      saveSent();
      wake();
      openRecipe(took.open.id);
    }
    fetch(`/kitchen/sent/${encodeURIComponent(sent.key)}/taken`, {
      method:      "POST",
      credentials: "same-origin",
      headers:     { Accept: "application/json", "X-CSRF-Token": csrfToken() },
    }).catch(() => {});
  }

  // A sent recipe lives only as long as its pin: closed with its ×, or pushed
  // out by newer pins, it's gone from the tablet.
  function savePins() {
    storage.setItem(PINS_KEY, JSON.stringify({ pins, view }));
    const unpinned = Object.keys(sentRecipes).filter((id) => !pins.includes(Number(id)));
    if (!unpinned.length) return;
    unpinned.forEach((id) => delete sentRecipes[id]);
    saveSent();
  }

  // Recipes un-marked since they were pinned drop off their tabs.
  function settlePins() {
    pins = pins.filter((id) => recipeById(id));
    view = settle(pins, view);
    savePins();
  }

  function openRecipe(id) {
    ({ pins, view } = pin(pins, view, id));
    browsing = { open: false, group: null };
    savePins();
    renderRecipes();
  }

  function closeRecipe(id) {
    ({ pins, view } = unpin(pins, view, id));
    savePins();
    renderRecipes();
  }

  function browser() {
    const groups = groupRecipes(board.recipes || []);
    const flat = groups.length === 1 && groups[0].tag === null;
    const open = flat ? groups[0] : groups.find((group) => group.tag === browsing.group);
    const head = el("div", { class: "kb-browse-head" }, [
      el("span", { class: "kb-browse-title", text: open?.tag || "Recipes" }),
      !flat && open ? el("button", {
        type:    "button",
        class:   "kb-chip",
        text:    "All groups",
        onclick: () => {
          browsing.group = null;
          renderRecipes();
        },
      }) : null,
      pins.length ? el("button", {
        type:    "button",
        class:   "kb-chip",
        text:    "Close",
        onclick: () => {
          browsing = { open: false, group: null };
          renderRecipes();
        },
      }) : null,
    ]);
    if (!(board.recipes || []).length) {
      return el("div", { class: "kb-browse" }, [
        head,
        el("p", { class: "kb-empty", text: "Tag a recipe “kitchen” to have it here." }),
      ]);
    }
    const grid = open
      ? open.recipes.map((recipe) => el("button", {
        type:    "button",
        class:   "kb-tile kb-recipe-tile",
        onclick: () => openRecipe(recipe.id),
      }, [
        el("span", { class: "kb-tile-name", text: recipe.title }),
        el("span", { class: "kb-tile-meta", text: [recipe.cook_time, recipe.servings].filter(Boolean).join(" · ") }),
      ]))
      : groups.map((group) => el("button", {
        type:    "button",
        class:   "kb-tile kb-group-tile",
        onclick: () => {
          browsing.group = group.tag;
          renderRecipes();
        },
      }, [
        el("span", { class: "kb-tile-name", text: group.tag }),
        el("span", { class: "kb-tile-meta", text: `${group.recipes.length}` }),
      ]));
    return el("div", { class: "kb-browse" }, [head, el("div", { class: "kb-grid" }, grid)]);
  }

  function recipePane(recipe) {
    const facts = [
      recipe.sent_from && `Sent by ${recipe.sent_from}`,
      recipe.servings && `Serves ${recipe.servings}`,
      recipe.prep_time && `Prep ${recipe.prep_time}`,
      recipe.cook_time && `Cook ${recipe.cook_time}`,
    ].filter(Boolean);
    return el("article", { class: "kb-pane" }, [
      el("header", { class: "kb-pane-head" }, [
        el("h2", { class: "kb-pane-title", text: recipe.title }),
        el("button", {
          type:         "button",
          class:        "kb-icon-btn kb-faint",
          title:        "Unpin",
          "aria-label": `Unpin ${recipe.title}`,
          text:         "×",
          onclick:      () => closeRecipe(recipe.id),
        }),
      ]),
      facts.length ? el("div", { class: "kb-pane-facts", text: facts.join(" · ") }) : null,
      recipe.timers.length ? el("div", { class: "kb-pane-timers" }, recipe.timers.map((timer) => {
        const node = el("button", { type: "button", class: "kb-tile kb-quick-tile kb-small" }, [
          el("span", { class: "kb-tile-name", text: timer.name }),
          el("span", { class: "kb-tile-meta", text: timer.temperature || "" }),
          el("span", { class: "kb-tile-time", text: lengthLabel(timer.seconds) }),
        ]);
        pressable(node, { onTap: () => startTimer(timer) });
        return node;
      })) : null,
      el("div", { class: "kb-pane-body" }, [
        recipe.ingredients.length ? el("section", {}, [
          el("h3", { text: "Ingredients" }),
          el("ul", { class: "kb-ingredients" }, recipe.ingredients.map((line, index) => {
            const id = `${recipe.id}-${index}`;
            const item = el("li", { text: line, "data-struck": String(struck.has(id)) });
            item.addEventListener("click", () => {
              if (struck.has(id)) struck.delete(id);
              else struck.add(id);
              item.dataset.struck = String(struck.has(id));
            });
            return item;
          })),
        ]) : null,
        recipe.steps.length ? el("section", {}, [
          el("h3", { text: "Steps" }),
          el("ol", { class: "kb-steps" }, recipe.steps.map((step) => el("li", { text: step }))),
        ]) : null,
        recipe.notes ? el("section", {}, [el("h3", { text: "Notes" }), el("p", { text: recipe.notes })]) : null,
      ]),
    ]);
  }

  function renderRecipes() {
    settlePins();
    const showing = [view.left, view.right].filter(Boolean).map(recipeById).filter(Boolean);
    if (browsing.open || !showing.length) {
      panesEl.replaceChildren(browser());
      panesEl.dataset.count = "browse";
    } else {
      panesEl.replaceChildren(...showing.map(recipePane));
      panesEl.dataset.count = String(showing.length);
    }

    tabsEl.replaceChildren(...pins.map((id) => {
      const recipe = recipeById(id);
      const tab = el("button", {
        type:           "button",
        class:          "kb-tab",
        "aria-pressed": String(!browsing.open && (view.left === id || view.right === id)),
        text:           recipe.title,
      });
      tab.addEventListener("click", () => {
        const area = panesEl.getBoundingClientRect();
        const box = tab.getBoundingClientRect();
        view = show(view, id, nearerHalf(box.left + box.width / 2, area.left, area.width));
        browsing = { open: false, group: null };
        savePins();
        renderRecipes();
      });
      return tab;
    }));
    tabsEl.hidden = !pins.length;
  }

  app.querySelector("[data-kb-browse]").addEventListener("click", () => {
    browsing = { open: !browsing.open || !pins.length, group: null };
    renderRecipes();
  });

  // ---- lights -------------------------------------------------------------

  const lightsEl = app.querySelector("[data-kb-lights]");
  let lightStates = {};

  function hasHass() {
    return inHearthApp() && !!appInfo()?.hass;
  }

  function renderLights() {
    const lights = board.settings?.lights || [];
    if (!hasHass() || !lights.length) {
      lightsEl.hidden = true;
      return;
    }
    lightsEl.hidden = false;
    lightsEl.replaceChildren(...lights.map((entity) => {
      const state = lightStates[entity];
      return el("button", {
        type:           "button",
        class:          "kb-light",
        "aria-pressed": String(state?.state === "on"),
        "data-state":   state?.state || "unknown",
        title:          entity,
        text:           state?.attributes?.friendly_name || entity.split(".")[1].replace(/_/g, " "),
        onclick:        () => hassCall("homeassistant", "toggle", { entity_id: entity }),
      });
    }));
  }

  function watchLights() {
    if (!hasHass()) return;
    hassWatch({ entities: board.settings?.lights || [] });
    lightStates = { ...hassStates() };
    renderLights();
  }

  onApp("hass-state", (detail) => {
    if (!detail.entity_id) return;
    lightStates = { ...lightStates, [detail.entity_id]: detail };
    renderLights();
  });
  onApp("hass-connection", () => watchLights());

  // ---- settings -----------------------------------------------------------

  const settingsSheet = app.querySelector("[data-kb-settings-sheet]");
  settingsSheet.addEventListener("click", (e) => {
    if (e.target === settingsSheet) closeSheet(settingsSheet);
  });

  function csrfToken() {
    return document.querySelector("meta[name='csrf-token']")?.content || "";
  }

  async function saveSettings(patch, control) {
    control?.setAttribute("aria-busy", "true");
    try {
      const res = await fetch(app.dataset.settingsUrl, {
        method:      "PATCH",
        credentials: "same-origin",
        headers:     {
          "Accept":       "application/json",
          "Content-Type": "application/json",
          "X-CSRF-Token": csrfToken(),
        },
        body: JSON.stringify(patch),
      });
      if (!res.ok) throw new Error(String(res.status));
      board = { ...board, settings: await res.json(), saved_at: new Date().toISOString() };
      storage.setItem(BOARD_KEY, JSON.stringify(board));
      renderLights();
      watchLights();
      openSettings();
    } catch (_) {
      control?.setAttribute("data-failed", "true");
    } finally {
      control?.removeAttribute("aria-busy");
    }
  }

  function info(text) {
    return el("span", { class: "kb-info", title: text, "aria-label": text, text: "ⓘ" });
  }

  async function openSettings() {
    const settings = board.settings || {};
    const minutes = settings.soft_off_minutes ?? 30;
    const choices = settings.soft_off_choices || [0, 5, 10, 15, 30, 45, 60, 120];
    const lights = new Set(settings.lights || []);
    const lightList = el("div", { class: "kb-sheet-row kb-sheet-wrap" }, [
      el("span", { class: "kb-muted", text: "Looking for lights…" }),
    ]);

    settingsSheet.replaceChildren(el("div", { class: "kb-sheet" }, [
      el("div", { class: "kb-sheet-head" }, [el("span", { class: "kb-sheet-title", text: "Kitchen" })]),
      el("div", { class: "kb-field-label" }, [
        "Screen off after",
        info("With nothing touched and no timer running, the screen goes black. Nothing stops; a tap brings it back."),
      ]),
      el("div", { class: "kb-sheet-row kb-sheet-wrap" }, choices.map((choice) => el("button", {
        type:           "button",
        class:          "kb-chip",
        "aria-pressed": String(choice === minutes),
        text:           choice ? lengthLabel(choice * 60) : "Never",
        onclick:        (e) => saveSettings({ soft_off_minutes: choice }, e.currentTarget),
      }))),
      el("div", { class: "kb-field-label" }, [
        "Lights",
        info("Shown along the top while this tablet's app is connected to Home Assistant."),
      ]),
      lightList,
      el("div", { class: "kb-field-label" }, [
        "Quick timers",
        info("Edited on the Kitchen timer page. A temperature in the name, like “Pizza 425°”, shows on the tile."),
      ]),
      el("div", { class: "kb-sheet-row" }, [
        el("a", { class: "kb-chip", href: board.edit_url || "/timers", text: "Edit quick timers" }),
      ]),
      el("button", { type: "button", class: "kb-sheet-done", text: "Done", onclick: () => closeSheet(settingsSheet) }),
    ]));
    settingsSheet.hidden = false;

    let entities = [];
    try {
      const res = await fetch(app.dataset.entitiesUrl, {
        credentials: "same-origin",
        headers:     { Accept: "application/json" },
      });
      if (res.ok) entities = (await res.json()).entities || [];
    } catch (_) {}
    // Chosen lights stay listed even when Home Assistant can't say what's there.
    lights.forEach((entity) => {
      if (!entities.some((other) => other.entity_id === entity)) entities.unshift({ entity_id: entity, name: entity });
    });
    lightList.replaceChildren(...(entities.length ? entities.map((entity) => el("button", {
      type:           "button",
      class:          "kb-chip",
      "aria-pressed": String(lights.has(entity.entity_id)),
      text:           entity.name,
      title:          entity.entity_id,
      onclick:        (e) => {
        const next = new Set(lights);
        if (next.has(entity.entity_id)) next.delete(entity.entity_id);
        else next.add(entity.entity_id);
        saveSettings({ lights: Array.from(next) }, e.currentTarget);
      },
    })) : [el("span", { class: "kb-muted", text: "Home Assistant can't be reached right now." })]));
  }

  app.querySelector("[data-kb-settings]").addEventListener("click", openSettings);

  // ---- the queue ----------------------------------------------------------

  const queueBadge = app.querySelector("[data-kb-queue]");
  const queueSheet = app.querySelector("[data-kb-queue-sheet]");
  queueSheet.addEventListener("click", (e) => {
    if (e.target === queueSheet) closeSheet(queueSheet);
  });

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
      el("div", { class: "kb-sheet-head" }, [el("span", { class: "kb-sheet-title", text: "Waiting to send" })]),
      el("ul", { class: "kb-queue-list" }, entries.map((entry) => el("li", {
        "data-failed": String(!!entry.failed),
      }, [
        el("span", { text: entry.failed ? `${entry.label || entry.kind}: ${entry.reason || "refused"}` : entry.label || entry.kind }),
        el("span", {
          class: "kb-muted",
          text:  new Date(entry.queued_at).toLocaleTimeString([], { hour: "numeric", minute: "2-digit" }),
        }),
        el("button", {
          type:    "button",
          class:   "kb-chip",
          text:    "Remove",
          onclick: () => {
            timers.forget(entry.qid);
            renderQueue();
          },
        }),
      ]))),
      el("button", { type: "button", class: "kb-sheet-done", text: "Done", onclick: () => closeSheet(queueSheet) }),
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

  ["pointerdown", "keydown", "wheel"].forEach((type) => {
    window.addEventListener(type, () => {
      lastTouchAt = now();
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
    const list = timers.all();
    if (list.length) lastTimerAt = now();
    tiles.forEach((node, key) => {
      const timer = list.find((other) => other.key === key);
      if (timer) paintTile(node, timer);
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
    renderQuick();
    renderTimers();
    renderRecipes();
    renderLights();
    renderQueue();
  }

  // Inside the Hearth app the app keeps the offline copy; elsewhere the
  // Familiar worker does.
  if (!inHearthApp() && "serviceWorker" in navigator) {
    navigator.serviceWorker.register("/familiar_worker.js", { scope: "/" }).catch(() => {});
  }

  armAudioWarmup();
  renderAll();
  watchLights();
  setInterval(tick, TICK_MS);

  const reconnect = () => {
    timers.flush();
    timers.refresh();
    refreshBoard();
    checkDeploy();
  };
  Monitor.subscribe("kitchen", {
    received: (message) => receiveSent(message?.data?.sent ?? message?.sent),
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

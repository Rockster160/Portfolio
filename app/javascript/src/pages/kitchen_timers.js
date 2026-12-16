// The timers drawer on the recipes pages, and the small timers beside each
// recipe on the list.
//
// Closed, the drawer shows a row for each running timer, filling as its time
// passes. Open, it shows the timers board's own countdown cards: a recipe's
// timers waiting at their full length, then anything else that's running.
//
// Timers live in this browser's localStorage, so they show on these pages
// alone. With "Sync to Familiar" checked, new ones are Familiar timers instead,
// which ring on every device and show in the chat, and the drawer lists every
// Familiar timer that's running.
//
// A started timer's ± corner changes how long is left, for one started late.
// Its length stays what it was started at, so a 15 minute timer set to 20 shows
// a full ring until it's back under 15.
import { renderCountdownCard, computeRemaining } from "./timers/renderers";
import { armAudioWarmup, stopTimerSound } from "./timers/audio";
import { autoColor } from "./timers/colors";
import { formatRingTime, formatElapsedTime, parseDuration } from "./timers/duration";
import { Monitor } from "./dashboard/cells/monitor";

// Chimes every ten seconds once it's done, until it's stopped.
const DONE_SOUND = [{
  id:   "kitchen-done",
  when: { type: "complete" },
  then: { type: "sound", chime: "soft", cadence: "10s" },
}];
const STORE_KEY = "kitchen-timers";
const SYNC_KEY = "kitchen-timers-sync";
const OPEN_KEY = "kitchen-timers-open";
const TICK_MS = 250;
// The longest a Familiar timer can run, and so the most time left can be set to.
const MAX_SECONDS = 24 * 60 * 60;
const ADJUSTMENTS = [
  { label: "\u22125m",  seconds: -300 },
  { label: "\u22121m",  seconds: -60 },
  { label: "\u221230s", seconds: -30 },
  { label: "\u221215s", seconds: -15 },
  { label: "+15s", seconds: 15 },
  { label: "+30s", seconds: 30 },
  { label: "+1m",  seconds: 60 },
  { label: "+5m",  seconds: 300 },
];

$(document).ready(function() {
  const root = document.querySelector("[data-kitchen-timers]");
  if (!root) return;

  const url = root.dataset.url;
  const body = root.querySelector(".kitchen-timers-body");
  const board = root.querySelector("[data-kitchen-timers-board]");
  const preview = root.querySelector("[data-kitchen-timers-preview]");
  const count = root.querySelector("[data-kitchen-timers-count]");
  const syncBox = root.querySelector("[data-kitchen-timers-sync]");
  const chips = Array.from(document.querySelectorAll("[data-kitchen-timer-chip]"));
  // A recipe's own timers, which stay in the drawer when they aren't running.
  const slots = JSON.parse(root.dataset.slots || "[]");

  // Each running timer carries `source`: "local" or "familiar".
  let running = [];
  const cards = new Map();
  const rows = new Map();

  // ---- reading a timer ----------------------------------------------------

  function keyOf(timer) {
    return timer.source + "-" + timer.id;
  }

  function isDone(timer) {
    if (timer.fired_at && !timer.confirmed_at) return true;
    return !!(timer.started_at && !timer.paused_at && computeRemaining(timer) <= 0);
  }

  function stateOf(timer) {
    if (!timer) return "idle";
    if (isDone(timer)) return "done";
    return timer.paused_at ? "paused" : "running";
  }

  function readout(timer) {
    if (!isDone(timer)) return formatRingTime(computeRemaining(timer));
    const firedAt = timer.fired_at ? Date.parse(timer.fired_at) : Date.parse(timer.end_at);
    return formatElapsedTime(Date.now() - firedAt);
  }

  // Time left can be set past the length, which holds the bar empty until
  // it's back under.
  function elapsedPercent(timer) {
    if (!timer.duration_ms) return 100;
    const percent = 100 - (computeRemaining(timer) / timer.duration_ms) * 100;
    return Math.min(100, Math.max(0, percent));
  }

  function remainingOf(timer) {
    return isDone(timer) ? 0 : computeRemaining(timer);
  }

  function matches(timer, name, seconds) {
    return timer.name === name && timer.duration_ms === seconds * 1000;
  }

  function waiting(slot, index) {
    return {
      id:          "slot-" + index,
      kind:        "countdown",
      name:        slot.name,
      duration_ms: slot.seconds * 1000,
      callbacks:   DONE_SOUND,
    };
  }

  // ---- where timers are kept ----------------------------------------------

  function syncing() {
    return !!(syncBox && syncBox.checked);
  }

  function csrfToken() {
    const meta = document.querySelector("meta[name='csrf-token']");
    return meta ? meta.content : "";
  }

  function request(method, path, body) {
    return fetch(path, {
      method: method,
      credentials: "same-origin",
      headers: {
        "Accept": "application/json",
        "Content-Type": "application/json",
        "X-CSRF-Token": csrfToken(),
      },
      body: body ? JSON.stringify(body) : undefined,
    }).then(function(res) {
      if (!res.ok) throw new Error("Timer request failed: " + res.status);
      return res.status === 204 ? null : res.json();
    });
  }

  function fromFamiliar(timer) {
    const callbacks = (timer.callbacks || []).length ? timer.callbacks : DONE_SOUND;
    return Object.assign({}, timer, { callbacks: callbacks, source: "familiar" });
  }

  function loadLocal() {
    try {
      const stored = JSON.parse(localStorage.getItem(STORE_KEY)) || [];
      return stored.map(function(timer) { return Object.assign({}, timer, { source: "local" }); });
    } catch (_error) {
      return [];
    }
  }

  function saveLocal() {
    const local = running.filter(function(timer) { return timer.source === "local"; });
    localStorage.setItem(STORE_KEY, JSON.stringify(local));
  }

  function hydrate() {
    const local = loadLocal();
    if (!syncing()) {
      running = local;
      render();
      return;
    }
    request("GET", url).then(function(json) {
      const familiar = json.timers.filter(function(timer) {
        return timer.kind === "countdown" && (timer.started_at || timer.paused_at);
      });
      running = local.concat(familiar.map(fromFamiliar));
      render();
    }).catch(function() {
      running = local;
      render();
    });
  }

  function upsert(timer) {
    const key = keyOf(timer);
    const index = running.findIndex(function(other) { return keyOf(other) === key; });
    if (index === -1) running.push(timer);
    else running[index] = timer;
    if (timer.source === "local") saveLocal();
    render();
  }

  // ---- what a tap does ----------------------------------------------------

  function find(id) {
    return running.find(function(timer) { return String(timer.id) === String(id); });
  }

  function start(name, seconds) {
    if (syncing()) {
      request("POST", url, { seconds: seconds, name: name }).then(function(timer) {
        upsert(fromFamiliar(timer));
      }).catch(hydrate);
      return;
    }
    const now = Date.now();
    upsert({
      id:          now,
      source:      "local",
      kind:        "countdown",
      name:        name,
      duration_ms: seconds * 1000,
      started_at:  new Date(now).toISOString(),
      end_at:      new Date(now + seconds * 1000).toISOString(),
      callbacks:   DONE_SOUND,
    });
  }

  function change(timer, path, local) {
    if (timer.source === "familiar") {
      request("POST", url + "/" + timer.id + "/" + path).then(function(updated) {
        upsert(fromFamiliar(updated));
      }).catch(hydrate);
      return;
    }
    upsert(Object.assign({}, timer, local));
  }

  function pause(timer) {
    change(timer, "pause", {
      paused_at:           new Date().toISOString(),
      paused_remaining_ms: computeRemaining(timer),
    });
  }

  function resume(timer) {
    change(timer, "resume", {
      paused_at:           null,
      paused_remaining_ms: null,
      end_at:              new Date(Date.now() + timer.paused_remaining_ms).toISOString(),
    });
  }

  function stop(timer) {
    stopTimerSound(timer.id);
    running = running.filter(function(other) { return keyOf(other) !== keyOf(timer); });
    if (timer.source === "local") saveLocal();
    else request("DELETE", url + "/" + timer.id).catch(hydrate);
    render();
  }

  // A paused timer stays paused with the new time left; a running one, or one
  // that's done, runs on from now. Whole seconds, the same the Familiar takes.
  function setRemaining(timer, ms) {
    const seconds = Math.min(Math.max(Math.round(ms / 1000), 1), MAX_SECONDS);
    if (timer.source === "familiar") {
      return request("POST", url + "/" + timer.id + "/remaining", { seconds: seconds }).then(
        function(updated) { upsert(fromFamiliar(updated)); },
      ).catch(hydrate);
    }
    const now = Date.now();
    const local = timer.paused_at ? { paused_remaining_ms: seconds * 1000 } : {
      started_at: timer.started_at || new Date(now).toISOString(),
      end_at:     new Date(now + seconds * 1000).toISOString(),
    };
    upsert(Object.assign({}, timer, local));
    return Promise.resolve();
  }

  // The same tap a countdown card takes: start, pause, resume, or stop one
  // that's done.
  function tap(timer, name, seconds) {
    const state = stateOf(timer);
    if (state === "idle") start(name, seconds);
    else if (state === "done") stop(timer);
    else if (state === "paused") resume(timer);
    else pause(timer);
  }

  const actions = {
    start: function(id) {
      const slot = slots[parseInt(String(id).replace("slot-", ""), 10)];
      if (slot) start(slot.name, slot.seconds);
    },
    pause:   function(id) { const timer = find(id); if (timer) pause(timer); },
    resume:  function(id) { const timer = find(id); if (timer) resume(timer); },
    confirm: function(id) { const timer = find(id); if (timer) stop(timer); },
    destroy: function(id) { const timer = find(id); if (timer) stop(timer); },
    // A recipe's own timer goes back to waiting at its full length rather than
    // disappearing, so the card's × asks about stopping, not deleting.
    destroyPrompt: "Stop this timer?",
  };

  // ---- drawing it ---------------------------------------------------------

  // Each recipe timer shows the running timer with its name and length, if
  // there is one, so a timer started anywhere shows up where it belongs.
  function layout() {
    const taken = new Set();
    const slotted = slots.map(function(slot, index) {
      const match = running.find(function(timer) {
        return !taken.has(keyOf(timer)) && matches(timer, slot.name, slot.seconds);
      });
      if (!match) return { key: "slot-" + index, timer: waiting(slot, index) };
      taken.add(keyOf(match));
      return { key: "slot-" + index, timer: match };
    });
    const others = running.filter(function(timer) { return !taken.has(keyOf(timer)); });
    return slotted.concat(others.map(function(timer) { return { key: keyOf(timer), timer: timer }; }));
  }

  function drawCards() {
    const wanted = layout();
    const keys = new Set(wanted.map(function(entry) { return entry.key; }));

    cards.forEach(function(card, key) {
      if (keys.has(key)) return;
      card.view.dispose();
      card.view.node.remove();
      cards.delete(key);
    });

    wanted.forEach(function(entry) {
      const card = cards.get(entry.key);
      if (card && card.timer.id === entry.timer.id && card.timer.source === entry.timer.source) {
        card.timer = entry.timer;
        card.view.update(entry.timer);
        board.appendChild(card.view.node);
        return;
      }
      const view = renderCountdownCard(entry.timer, actions);
      view.node.dataset.size = "s";
      view.node.classList.add("on-home");
      view.node.appendChild(adjustButton(entry.key));
      if (card) {
        card.view.dispose();
        card.view.node.remove();
      }
      board.appendChild(view.node);
      cards.set(entry.key, { view: view, timer: entry.timer });
    });
  }

  function drawRows() {
    const keys = new Set(running.map(keyOf));
    rows.forEach(function(row, key) {
      if (keys.has(key)) return;
      row.remove();
      rows.delete(key);
    });

    running.forEach(function(timer) {
      let row = rows.get(keyOf(timer));
      if (!row) {
        row = document.createElement("span");
        row.className = "kitchen-timer-row";
        row.innerHTML = "<span class='kitchen-timer-row-name'></span>" +
          "<span class='kitchen-timer-row-time'></span>" +
          "<span class='kitchen-timer-row-bar'><span></span></span>";
        row.querySelector(".kitchen-timer-row-name").textContent = timer.name || "Timer";
        row.style.setProperty("--timer-color", autoColor(timer));
        rows.set(keyOf(timer), row);
      }
      row.dataset.key = keyOf(timer);
      preview.appendChild(row);
    });
  }

  function tick() {
    cards.forEach(function(card) { card.view.update(card.timer); });

    running.forEach(function(timer) {
      const row = rows.get(keyOf(timer));
      if (!row) return;
      row.dataset.state = stateOf(timer);
      row.querySelector(".kitchen-timer-row-time").textContent = readout(timer);
      row.querySelector(".kitchen-timer-row-bar span").style.width = elapsedPercent(timer) + "%";
    });

    const taken = new Set();
    chips.forEach(function(chip) {
      const seconds = parseInt(chip.dataset.seconds, 10);
      const timer = running.find(function(other) {
        return !taken.has(keyOf(other)) && matches(other, chip.dataset.name, seconds);
      });
      if (timer) taken.add(keyOf(timer));
      chip.dataset.state = stateOf(timer);
      chip.style.setProperty("--timer-color", timer ? autoColor(timer) : "");
      const time = chip.querySelector("[data-chip-time]");
      if (!time.dataset.idle) time.dataset.idle = time.textContent.trim();
      time.textContent = timer ? readout(timer) : time.dataset.idle;
      const left = timer && !isDone(timer) ? computeRemaining(timer) / timer.duration_ms : 0;
      const ring = 100 - Math.min(1, left) * 100;
      chip.querySelector("[data-chip-ring]").style.strokeDashoffset = String(ring);
    });

    if (adjusting) tickAdjust();

    const live = running.length;
    count.textContent = live ? live + " running" : "";
    root.classList.toggle("has-running", live > 0);
  }

  function render() {
    root.hidden = !slots.length && !running.length;
    drawCards();
    drawRows();
    tick();
  }

  // ---- changing the time left ---------------------------------------------

  // The card the popover is open for, by its key in `cards`.
  let adjusting = null;

  const popover = document.createElement("div");
  popover.className = "kitchen-timer-adjust-popover";
  popover.hidden = true;
  popover.setAttribute("role", "dialog");
  popover.setAttribute("aria-label", "Adjust time left");
  popover.innerHTML = "<div class='kitchen-timer-adjust-moves'></div>" +
    "<form class='kitchen-timer-adjust-custom basic'>" +
    "<label for='kitchen-timer-adjust-input'>Time left</label>" +
    "<input type='text' class='basic' id='kitchen-timer-adjust-input' autocomplete='off' placeholder='4:30'>" +
    "<button type='submit'>Set</button>" +
    "</form>";
  body.appendChild(popover);

  const moves = popover.querySelector(".kitchen-timer-adjust-moves");
  const customForm = popover.querySelector("form");
  const customInput = popover.querySelector("input");

  ADJUSTMENTS.forEach(function(move) {
    const button = document.createElement("button");
    button.type = "button";
    button.textContent = move.label;
    button.dataset.seconds = move.seconds;
    moves.appendChild(button);
  });

  function adjustButton(key) {
    const button = document.createElement("button");
    button.type = "button";
    button.className = "kitchen-timer-adjust";
    button.setAttribute("aria-label", "Adjust time left");
    button.textContent = "\u00b1";
    button.addEventListener("click", function(event) {
      event.stopPropagation();
      if (adjusting === key) closeAdjust();
      else openAdjust(key);
    });
    return button;
  }

  // A waiting recipe timer has no time left to change, so the popover closes
  // once its timer is stopped.
  function adjustingTimer() {
    const card = adjusting && cards.get(adjusting);
    return card && stateOf(card.timer) !== "idle" ? card.timer : null;
  }

  function fillAdjust() {
    const timer = adjustingTimer();
    if (!timer) return;
    customInput.value = formatRingTime(remainingOf(timer));
    customInput.classList.remove("is-invalid");
  }

  function openAdjust(key) {
    adjusting = key;
    popover.hidden = false;
    fillAdjust();
    tickAdjust();
  }

  function closeAdjust() {
    adjusting = null;
    popover.hidden = true;
  }

  // Follows the card's ± as the board reflows, and greys out a move that would
  // take it past zero: stopping it is the ×.
  function tickAdjust() {
    const timer = adjustingTimer();
    const card = adjusting && cards.get(adjusting);
    if (!timer || !card) {
      closeAdjust();
      return;
    }
    const remaining = remainingOf(timer);
    moves.querySelectorAll("button").forEach(function(button) {
      button.disabled = remaining + parseInt(button.dataset.seconds, 10) * 1000 < 1000;
    });

    const spot = card.view.node.querySelector(".kitchen-timer-adjust").getBoundingClientRect();
    const area = body.getBoundingClientRect();
    const width = popover.offsetWidth;
    const left = Math.max(0, Math.min(spot.right - area.left - width, area.width - width));
    popover.style.left = left + "px";
    popover.style.top = (spot.bottom - area.top + 6) + "px";
  }

  moves.addEventListener("click", function(event) {
    const button = event.target.closest("button");
    const timer = adjustingTimer();
    if (!button || button.disabled || !timer) return;
    const seconds = parseInt(button.dataset.seconds, 10);
    setRemaining(timer, remainingOf(timer) + seconds * 1000).then(fillAdjust);
  });

  customForm.addEventListener("submit", function(event) {
    event.preventDefault();
    const timer = adjustingTimer();
    const seconds = parseDuration(customInput.value);
    if (!timer) return;
    if (!seconds) {
      customInput.classList.add("is-invalid");
      return;
    }
    setRemaining(timer, seconds * 1000).then(closeAdjust);
  });

  customInput.addEventListener("input", function() {
    customInput.classList.remove("is-invalid");
  });

  document.addEventListener("click", function(event) {
    if (!adjusting || popover.contains(event.target)) return;
    if (event.target.closest(".kitchen-timer-adjust")) return;
    closeAdjust();
  });

  document.addEventListener("keydown", function(event) {
    if (adjusting && event.key === "Escape") closeAdjust();
  });

  root.addEventListener("toggle", function() {
    if (!root.open) closeAdjust();
  });

  // ---- input --------------------------------------------------------------

  // A row in the closed drawer opens it, except one that's done, which stops.
  preview.addEventListener("click", function(event) {
    const row = event.target.closest(".kitchen-timer-row");
    const timer = row && running.find(function(other) { return keyOf(other) === row.dataset.key; });
    if (!timer || !isDone(timer)) return;
    event.preventDefault();
    stop(timer);
  });

  function chipTap(event) {
    const chip = event.target.closest("[data-kitchen-timer-chip]");
    if (!chip) return;
    event.preventDefault();
    event.stopPropagation();
    const seconds = parseInt(chip.dataset.seconds, 10);
    const timer = running.find(function(other) { return matches(other, chip.dataset.name, seconds); });
    tap(timer, chip.dataset.name, seconds);
  }

  chips.forEach(function(chip) {
    chip.addEventListener("click", chipTap);
    chip.addEventListener("keydown", function(event) {
      if (event.key === "Enter" || event.key === " ") chipTap(event);
    });
  });

  root.open = localStorage.getItem(OPEN_KEY) === "1";
  root.addEventListener("toggle", function() {
    localStorage.setItem(OPEN_KEY, root.open ? "1" : "0");
  });

  if (syncBox) {
    syncBox.checked = localStorage.getItem(SYNC_KEY) === "1";
    syncBox.addEventListener("change", function() {
      localStorage.setItem(SYNC_KEY, syncBox.checked ? "1" : "0");
      hydrate();
    });
    Monitor.subscribe("timers", {
      connected: function() { if (syncing()) hydrate(); },
      received:  function() { if (syncing()) hydrate(); },
    });
  }

  document.addEventListener("visibilitychange", function() {
    if (document.visibilityState === "visible") hydrate();
  });
  window.addEventListener("storage", function(event) {
    if (event.key === STORE_KEY) hydrate();
  });

  armAudioWarmup();
  hydrate();
  setInterval(tick, TICK_MS);
});

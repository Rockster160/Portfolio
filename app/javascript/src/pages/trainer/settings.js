// Board settings and History. Everything but the name and the home screen
// icon lives in the board blob; those two are the server's, since the board
// list and the installed app read them.

import TrainerRules from "./rules";
import { formControls, wireDismiss, numberField } from "./forms";
import { setupAppIcon } from "../../app_icon";

function request(path, method, body) {
  return fetch(path, {
    method,
    credentials: "same-origin",
    headers: {
      "Content-Type": "application/json",
      Accept:         "application/json",
      "X-CSRF-Token": document.querySelector('meta[name="csrf-token"]')?.content || "",
    },
    body: body === undefined ? undefined : JSON.stringify(body),
  }).catch(() => null);
}

export function setupSettings({ root, getBoard, commit, flash }) {
  const modal = root.querySelector("[data-settings-modal]");
  const form = modal.querySelector("[data-settings-form]");
  const controls = formControls(form);
  const nameInput = modal.querySelector("[data-settings-name]");
  const nameEl = root.querySelector("[data-trainer-name]");
  const boardPath = `/quests/${root.dataset.boardId}`;
  const appIcon = setupAppIcon(modal.querySelector("[data-settings-app-icon]"));
  const input = name => form.querySelector(`[data-settings-field="${name}"]`);
  const close = () => modal.classList.add("hidden");
  wireDismiss(modal, close);

  root.querySelector("[data-settings-open]").addEventListener("click", () => {
    const settings = TrainerRules.settingsOf(getBoard());
    nameInput.value = nameEl.textContent.trim();
    controls.setPills("unit", settings.unit);
    input("rest").value = settings.rest;
    controls.setPills("sound", settings.sound ? "on" : "off");
    controls.setPills("autoFinish", settings.autoFinish ? "on" : "off");
    controls.setPills("logEvent", settings.log.event ? "on" : "off");
    input("eventName").value = settings.log.name || "";
    input("invoke").value = settings.log.invoke || "";
    input("sets").value = settings.defaults.sets;
    input("reps").value = settings.defaults.reps;
    controls.setPills("load", settings.defaults.load);
    input("resetHour").value = String(settings.resetHour);
    appIcon.reset();
    modal.classList.remove("hidden");
  });

  form.addEventListener("submit", e => {
    e.preventDefault();
    const name = nameInput.value.trim();
    if (!name) { nameInput.focus(); return; }
    const board = getBoard();
    const current = TrainerRules.settingsOf(board);
    board.settings = {
      ...(board.settings || {}),
      unit:       controls.getPills("unit") || current.unit,
      rest:       Math.max(0, numberField(input("rest")) ?? current.rest),
      autoFinish: controls.getPills("autoFinish") === "on",
      sound:      controls.getPills("sound") !== "off",
      resetHour:  parseInt(input("resetHour").value, 10),
      defaults:   {
        ...current.defaults,
        sets: Math.max(1, Math.min(20, numberField(input("sets")) || current.defaults.sets)),
        reps: input("reps").value.trim() || current.defaults.reps,
        load: controls.getPills("load") || current.defaults.load,
      },
      log:        {
        event:   controls.getPills("logEvent") !== "off",
        name:    input("eventName").value.trim() || "Workout",
        invoke:  input("invoke").value.trim(),
      },
    };
    commit();
    close();
    if (name !== nameEl.textContent.trim()) rename(name);
    if (appIcon.changed()) saveAppIcon();
  });

  async function rename(name) {
    const res = await request(boardPath, "PATCH", { name });
    if (!res?.ok) { flash("Couldn't rename the board", "error"); return; }
    nameEl.textContent = name;
    document.title = name;
  }

  async function saveAppIcon() {
    const payload = await appIcon.payload();
    if (!payload) { flash("Couldn't draw that icon", "error"); return; }
    const res = await request(boardPath, "PATCH", payload);
    if (!res?.ok) { flash("Couldn't save the icon", "error"); return; }
    appIcon.saved(await res.json());
  }

  modal.querySelector("[data-settings-delete]").addEventListener("click", async () => {
    if (!window.confirm(`Delete "${nameEl.textContent.trim()}" with every workout and its history?`)) return;
    const res = await request(boardPath, "DELETE");
    if (!res?.ok) { flash("Couldn't delete the board", "error"); return; }
    window.location.href = "/quests";
  });
}

// Every session with a set done, newest first: when, what, how long, and
// each exercise as it was done.
export function setupHistory({ root, getBoard }) {
  const modal = root.querySelector("[data-history-modal]");
  const list = modal.querySelector("[data-history-list]");
  wireDismiss(modal, () => modal.classList.add("hidden"));

  function row(session) {
    const board = getBoard();
    const workout = TrainerRules.findWorkout(board, session.workout);
    const finish = TrainerRules.finishOf(session);
    const summary = finish?.summary ?? (workout ? TrainerRules.summary(board, workout, session) : "");
    const sets = Object.values(session.done || {}).flat().filter(Boolean).length;
    const [y, m, d] = session.date.split("-").map(Number);
    const day = new Date(y, m - 1, d).toLocaleDateString(undefined, {
      weekday: "short",
      month:   "short",
      day:     "numeric",
    });

    const node = document.createElement("div");
    node.className = "trainer-history-row";
    const head = document.createElement("div");
    head.className = "trainer-history-head";
    const title = document.createElement("strong");
    title.textContent = workout?.name || session.name || "Workout";
    const meta = document.createElement("span");
    meta.className = "trainer-history-meta";
    meta.textContent = [
      day,
      finish ? (finish.minutes && `${finish.minutes} min`) : "not finished",
      sets ? `${sets} ${sets === 1 ? "set" : "sets"}` : "",
    ].filter(Boolean).join(" · ");
    head.append(title, meta);
    const lines = document.createElement("div");
    lines.className = "trainer-history-lines";
    lines.textContent = summary;
    node.append(head, lines);
    return node;
  }

  root.querySelector("[data-history-open]").addEventListener("click", () => {
    const sessions = (getBoard().sessions || []).filter(s => Object.keys(s.done || {}).length || TrainerRules.isFinished(s));
    const newest = (a, b) => b.date.localeCompare(a.date) || ((b.startedAt || 0) - (a.startedAt || 0));
    const sorted = [...sessions].sort(newest);
    if (!sorted.length) {
      const empty = document.createElement("p");
      empty.className = "quests-empty";
      empty.textContent = "Nothing done yet.";
      list.replaceChildren(empty);
    } else {
      list.replaceChildren(...sorted.map(row));
    }
    modal.classList.remove("hidden");
  });
}

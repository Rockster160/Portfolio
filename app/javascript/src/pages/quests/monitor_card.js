// A monitor quest's card: whatever a Jil task broadcasts on the item's
// monitor channel (a task listening on `monitor::<channel>`), its content as
// markdown and its data's `chart` drawn underneath. Opening the board asks the
// task to run, and every broadcast after that repaints the card. The last one
// is kept on the device, so the card isn't blank while the task works or the
// board is offline.
//
// The item: { kind: "monitor", name, icon, section, channel }

import { Monitor } from "../dashboard/cells/monitor";
import { renderMarkdown } from "../byte/markdown";
import { renderIconValue } from "../../icon_picker";
import { drawPanelChart } from "../../support/panel_chart";

const STORE_PREFIX = "quests-monitor:";

function isMonitor(item) {
  return item?.kind === "monitor";
}

function newMonitor(id, attrs = {}) {
  return { id, kind: "monitor", name: "", icon: "", section: "", channel: "", ...attrs };
}

function el(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text != null) node.textContent = text;
  return node;
}

function remembered(channel) {
  try {
    return JSON.parse(localStorage.getItem(STORE_PREFIX + channel) || "null");
  } catch (_err) {
    return null;
  }
}

function remember(channel, frame) {
  try {
    localStorage.setItem(STORE_PREFIX + channel, JSON.stringify(frame));
  } catch (_err) {
    // Storage full or blocked: the card still shows it until the page closes.
  }
}

export function createMonitorCard({ item, onEdit }) {
  let current = item;
  let channel = null;
  let monitor = null;
  let frame = null;

  const card = el("section", "quests-rotation quests-monitor");
  card.dataset.monitorId = item.id;
  const head = el("button", "qr-head");
  head.type = "button";
  const headIcon = el("span", "qr-head-icon");
  const headName = el("span", "qr-head-name");
  head.append(headIcon, headName);
  const body = el("div", "qm-text");
  const chart = el("div", "qm-chart hidden");
  card.append(head, body, chart);

  head.addEventListener("click", () => onEdit(current));

  function paint() {
    card.classList.toggle("loading", !!frame?.loading);
    const text = frame?.result ?? "";
    if (!frame) body.replaceChildren(el("p", "qm-empty", channel ? "Waiting for the task…" : "No channel yet — tap the title to set one."));
    else body.innerHTML = renderMarkdown(String(text));
    drawPanelChart(chart, frame?.data?.chart);
  }

  function received(data) {
    // A loading frame only says the task is working; the last result stays up.
    if (data.loading) {
      card.classList.add("loading");
      return;
    }
    frame = { result: data.result, data: data.data };
    remember(channel, frame);
    paint();
  }

  function listen(next) {
    if (next === channel) return;
    monitor?.unsubscribe();
    monitor = null;
    channel = next;
    frame = channel ? remembered(channel) : null;
    paint();
    if (!channel) return;
    monitor = Monitor.subscribe(channel, {
      connected() { this.refresh(); },
      received,
    });
  }

  function render(next) {
    current = next;
    headIcon.dataset.value = current.icon || "";
    renderIconValue(headIcon, current.icon || "");
    headName.textContent = current.name || current.channel || "Monitor";
    listen(String(current.channel || "").trim());
  }

  return {
    node: card,
    render,
    refresh: () => monitor?.refresh(),
    destroy() {
      monitor?.unsubscribe();
      monitor = null;
    },
  };
}

const QuestMonitor = { isMonitor, newMonitor };
export default QuestMonitor;

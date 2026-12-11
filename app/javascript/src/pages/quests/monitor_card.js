// A monitor quest's card: whatever a spell broadcasts on the item's
// monitor channel (a spell attuned to `monitor::<channel>`). Opening the
// board asks the spell to cast, and every broadcast after that repaints the
// card. The last one is kept on the device, so the card isn't blank while the
// spell works or the board is offline.
//
// The broadcast's content is drawn as markdown. Its data can carry:
//   nav       { title, prev: {…}, next: {…} }: arrows either side of the
//             title, each sending its hash back to the spell
//   chart     see support/panel_chart.js
//   buttons   a row of buttons under the chart
//   sections  grouped rows with boxes, switches and buttons; see
//             monitor_controls.js
//   state     a hash sent back with everything the card sends, so the spell
//             knows what the card was showing (which week, which page)
// What the card sends goes to the spell as a monitor execute, the same as a
// dashboard button press.
//
// Each card is its own view of the channel. It sends a `view` id with every
// ask, and Monitor.broadcast hands that id back on the answer, so flipping
// to last week here leaves every other screen where it was: a card takes an
// answer addressed to it, and lets one addressed to another card go by. A
// broadcast addressed to no one (the spell woken by something else) is still
// news: a card already on the state it carries draws it, and a card somewhere
// else asks again from where it is, so it stays there with fresh numbers.
//
// The item: { kind: "monitor", name, icon, section, channel }

import { Monitor } from "../dashboard/cells/monitor";
import { renderMarkdown } from "../familiar/markdown";
import { renderIconValue } from "../../icon_picker";
import { drawPanelChart } from "../../support/panel_chart";
import { bindControls, buttonsFor, renderSections } from "./monitor_controls";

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

const isHash = value => !!value && typeof value === "object" && !Array.isArray(value);
const sameState = (a, b) => JSON.stringify(a ?? null) === JSON.stringify(b ?? null);

function newView() {
  return window.crypto?.randomUUID?.() || `v${Date.now().toString(36)}${Math.random().toString(36).slice(2)}`;
}

export function createMonitorCard({ item, onEdit }) {
  const view = newView();
  let current = item;
  let channel = null;
  let monitor = null;
  let frame = null;
  // The state of the last answer addressed to this card: where it is. Null
  // until the spell has answered it, which leaves it on the spell's own default.
  let state = null;

  const card = el("section", "quests-rotation quests-monitor");
  card.dataset.monitorId = item.id;
  const head = el("button", "qr-head");
  head.type = "button";
  const headIcon = el("span", "qr-head-icon");
  const headName = el("span", "qr-head-name");
  head.append(headIcon, headName);
  const nav = el("div", "qm-nav hidden");
  const body = el("div", "qm-text");
  const chart = el("div", "qm-chart hidden");
  const buttons = el("div", "qm-top-buttons");
  const sections = el("div", "qm-sections");
  card.append(head, nav, body, chart, buttons, sections);

  head.addEventListener("click", () => onEdit(current));

  // `target` is for the subscription's own first ask, which comes before
  // `monitor` is assigned when the socket is already open.
  function ask(data = {}, target = monitor) {
    target?.refresh({ ...(state || {}), ...data, view });
  }

  function send(data) {
    if (!monitor) return;
    card.classList.add("loading");
    monitor.execute({ ...(state || {}), ...data, view });
  }

  bindControls(card, send);
  nav.addEventListener("click", (e) => {
    const arrow = e.target.closest("[data-nav]");
    const target = arrow && frame?.data?.nav?.[arrow.dataset.nav];
    if (isHash(target)) send(target);
  });

  function paintNav(data) {
    const shown = data?.nav;
    nav.classList.toggle("hidden", !shown);
    if (!shown) return;
    const arrow = (side, glyph) => {
      const button = el("button", "qm-arrow", glyph);
      button.type = "button";
      button.dataset.nav = side;
      button.disabled = !isHash(shown[side]) || !Object.keys(shown[side]).length;
      button.setAttribute("aria-label", side === "prev" ? "Earlier" : "Later");
      return button;
    };
    nav.replaceChildren(arrow("prev", "‹"), el("span", "qm-nav-title", shown.title || ""), arrow("next", "›"));
  }

  function paint() {
    card.classList.toggle("loading", !!frame?.loading);
    const data = isHash(frame?.data) ? frame.data : null;
    paintNav(data);
    const text = String(frame?.result ?? "");
    if (!frame) {
      body.replaceChildren(el("p", "qm-empty", channel ? "Waiting for the spell…" : "No channel yet — tap the title to set one."));
    } else {
      body.innerHTML = renderMarkdown(text);
    }
    body.classList.toggle("hidden", !!frame && !text.trim());
    drawPanelChart(chart, data?.chart);
    const top = buttonsFor(data?.buttons);
    buttons.replaceChildren(...(top ? [top] : []));
    renderSections(sections, data?.sections);
  }

  function received(data) {
    if (data.view && data.view !== view) return;
    // A loading frame only says the spell is working; the last result stays up.
    if (data.loading) {
      card.classList.add("loading");
      return;
    }
    const nextState = isHash(data.data?.state) ? data.data.state : null;
    if (!data.view && state && !sameState(state, nextState)) {
      ask();
      return;
    }
    if (data.view) state = nextState;
    frame = { result: data.result, data: data.data };
    remember(channel, frame);
    paint();
  }

  function listen(next) {
    if (next === channel) return;
    monitor?.unsubscribe();
    monitor = null;
    channel = next;
    state = null;
    frame = channel ? remembered(channel) : null;
    paint();
    if (!channel) return;
    monitor = Monitor.subscribe(channel, {
      connected() { ask({}, this); },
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
    refresh: () => ask(),
    destroy() {
      monitor?.unsubscribe();
      monitor = null;
    },
  };
}

const QuestMonitor = { isMonitor, newMonitor };
export default QuestMonitor;

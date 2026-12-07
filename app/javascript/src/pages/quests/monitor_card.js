// A monitor quest's card: whatever a Jil task broadcasts on the item's
// monitor channel (a task listening on `monitor::<channel>`). Opening the
// board asks the task to run, and every broadcast after that repaints the
// card. The last one is kept on the device, so the card isn't blank while the
// task works or the board is offline.
//
// The broadcast's content is drawn as markdown. Its data can carry:
//   nav       { title, prev: {…}, next: {…} }: arrows either side of the
//             title, each sending its hash back to the task
//   chart     see support/panel_chart.js
//   sections  [{ title, rows: [{ label, detail, value, inputs }] }], grouped
//             rows; an input is { key, value, placeholder } and sends
//             { input: key, value } back when it's changed
//   state     a hash sent back with everything the card sends, so the task
//             knows what the card was showing (which week, which page)
// What the card sends goes to the task as a monitor execute, the same as a
// dashboard button press.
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

const present = value => value !== null && value !== undefined && value !== "";
const isHash = value => value && typeof value === "object" && !Array.isArray(value);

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
  const nav = el("div", "qm-nav hidden");
  const body = el("div", "qm-text");
  const chart = el("div", "qm-chart hidden");
  const sections = el("div", "qm-sections");
  card.append(head, nav, body, chart, sections);

  head.addEventListener("click", () => onEdit(current));

  function send(data) {
    if (!monitor) return;
    card.classList.add("loading");
    monitor.execute({ ...(isHash(frame?.data?.state) ? frame.data.state : {}), ...data });
  }

  nav.addEventListener("click", (e) => {
    const arrow = e.target.closest("[data-nav]");
    const target = arrow && frame?.data?.nav?.[arrow.dataset.nav];
    if (isHash(target)) send(target);
  });

  // A box sends once it's left or Enter is pressed, and only when it changed.
  // It greys until the task's answer repaints the card.
  sections.addEventListener("change", (e) => {
    const input = e.target.closest("[data-input]");
    if (!input || input.value === input.dataset.sent) return;
    input.dataset.sent = input.value;
    input.classList.add("sending");
    send({ input: input.dataset.input, value: input.value.trim() });
  });
  sections.addEventListener("keydown", (e) => {
    if (e.key === "Enter" && e.target.matches("[data-input]")) e.target.blur();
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

  function inputFor(spec) {
    // `basic` keeps the site-wide input look (full width, bordered) off it.
    const input = el("input", "qm-input basic");
    input.type = spec.type === "text" ? "text" : "number";
    input.inputMode = spec.type === "text" ? "text" : "numeric";
    input.placeholder = spec.placeholder || "";
    input.value = present(spec.value) ? String(spec.value) : "";
    input.dataset.input = spec.key;
    input.dataset.sent = input.value;
    input.autocomplete = "off";
    input.setAttribute("aria-label", spec.placeholder || spec.key);
    return input;
  }

  function rowFor(row) {
    const node = el("div", "qm-row");
    const text = el("div", "qm-row-text");
    text.appendChild(el("div", "qm-row-label", row.label ?? ""));
    if (present(row.detail)) text.appendChild(el("div", "qm-row-detail", row.detail));
    node.appendChild(text);
    if (Array.isArray(row.inputs) && row.inputs.length) {
      const inputs = el("div", "qm-row-inputs");
      row.inputs.forEach(spec => inputs.appendChild(inputFor(spec)));
      node.appendChild(inputs);
    } else if (present(row.value)) {
      node.appendChild(el("div", "qm-row-value", row.value));
    }
    return node;
  }

  // A box being typed in keeps what's typed and its focus through a repaint,
  // so an answer to the box before it doesn't take the next one away.
  function paintSections(data) {
    const focused = sections.contains(document.activeElement) ? document.activeElement : null;
    const typing = focused?.dataset.input;
    const typed = focused?.value;
    const list = Array.isArray(data?.sections) ? data.sections : [];
    sections.replaceChildren(...list.map((section) => {
      const node = el("div", "qm-section");
      if (present(section.title)) node.appendChild(el("div", "qm-section-title", section.title));
      const rows = el("div", "qm-rows");
      (section.rows || []).forEach(row => rows.appendChild(rowFor(row)));
      node.appendChild(rows);
      if (present(section.note)) node.appendChild(el("div", "qm-section-note", section.note));
      return node;
    }));
    if (!typing) return;
    const again = [...sections.querySelectorAll("[data-input]")].find(input => input.dataset.input === typing);
    if (!again) return;
    if (typed !== again.dataset.sent) again.value = typed;
    again.focus();
  }

  function paint() {
    card.classList.toggle("loading", !!frame?.loading);
    const data = isHash(frame?.data) ? frame.data : null;
    paintNav(data);
    const text = String(frame?.result ?? "");
    if (!frame) {
      body.replaceChildren(el("p", "qm-empty", channel ? "Waiting for the task…" : "No channel yet — tap the title to set one."));
    } else {
      body.innerHTML = renderMarkdown(text);
    }
    body.classList.toggle("hidden", !!frame && !text.trim());
    drawPanelChart(chart, data?.chart);
    paintSections(data);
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

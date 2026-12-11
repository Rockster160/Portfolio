// What a monitor card draws from its spell's data below the text and chart, and
// everything on it that sends something back to the spell.
//
//   sections  [{ title, rows, buttons, note }], grouped rows
//   row       { label, detail, value, inputs, buttons }
//   input     { key, type, value, placeholder, options }, sending
//             { input: key, value } when it's changed. `type` is number (the
//             default), text, select (`options` as values, or { label, value })
//             or toggle (a switch, sending true or false the moment it's
//             flipped)
//   button    { label, send, url, on, state, style, styles }: `send` is the
//             hash it sends back, `url` a page it opens instead. The look is
//             the phone widget's: `style` is { icon, color, background }, and
//             `styles` picks one by `state`, or by "on" / "off" from `on`.
// A box keeps its focus and what's typed in it through a repaint, so the
// answer to one box doesn't take the next one away.

import { renderIconValue } from "../../icon_picker";

const present = value => value !== null && value !== undefined && value !== "";
const isHash = value => !!value && typeof value === "object" && !Array.isArray(value);

function el(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text != null) node.textContent = text;
  return node;
}

// `basic` keeps the site-wide input look (full width, bordered) off a box.
function inputFor(spec) {
  const type = String(spec.type || "number");
  if (type === "toggle") return toggleFor(spec);

  const input = type === "select" ? selectFor(spec) : el("input", "qm-input basic");
  if (type !== "select") {
    input.type = type === "text" ? "text" : "number";
    input.inputMode = type === "text" ? "text" : "numeric";
    input.placeholder = spec.placeholder || "";
    input.autocomplete = "off";
    input.value = present(spec.value) ? String(spec.value) : "";
  }
  input.dataset.input = spec.key;
  input.dataset.sent = input.value;
  input.setAttribute("aria-label", spec.placeholder || spec.key);
  return input;
}

function selectFor(spec) {
  const select = el("select", "qm-input qm-select basic");
  const options = (Array.isArray(spec.options) ? spec.options : []).map(opt => (isHash(opt) ? opt : { label: opt, value: opt }));
  if (present(spec.placeholder)) options.unshift({ label: spec.placeholder, value: "" });
  options.forEach((opt) => {
    const node = el("option", null, String(opt.label ?? opt.value ?? ""));
    node.value = String(opt.value ?? "");
    select.appendChild(node);
  });
  select.value = present(spec.value) ? String(spec.value) : "";
  return select;
}

function toggleFor(spec) {
  const wrap = el("label", "qm-toggle");
  const box = el("input", "basic");
  box.type = "checkbox";
  box.checked = spec.value === true || spec.value === "true";
  box.dataset.input = spec.key;
  box.dataset.toggle = "";
  box.setAttribute("aria-label", spec.placeholder || spec.key);
  wrap.append(box, el("span", "qm-toggle-track"));
  return wrap;
}

function styleOf(button) {
  const styles = isHash(button.styles) ? button.styles : {};
  if (present(button.state) && isHash(styles[button.state])) return styles[button.state];
  if (typeof button.on === "boolean" && isHash(styles[button.on ? "on" : "off"])) return styles[button.on ? "on" : "off"];
  return isHash(button.style) ? button.style : {};
}

export function buttonsFor(buttons) {
  const list = Array.isArray(buttons) ? buttons.filter(isHash) : [];
  if (!list.length) return null;
  const row = el("div", "qm-buttons");
  list.forEach((button) => {
    const style = styleOf(button);
    const node = el("button", "qm-button");
    node.type = "button";
    node.classList.toggle("on", button.on === true);
    // Important, or the site-wide button colors win over the spell's.
    if (style.color) node.style.setProperty("color", style.color, "important");
    if (style.background) node.style.setProperty("background", style.background, "important");
    if (present(style.icon)) {
      const icon = el("span", "qm-button-icon");
      renderIconValue(icon, String(style.icon));
      node.appendChild(icon);
    }
    if (present(button.label)) node.appendChild(el("span", null, String(button.label)));
    if (isHash(button.send)) node.dataset.send = JSON.stringify(button.send);
    // Only a web page or one on this site: a spell's data never runs as script.
    else if (/^(https?:\/\/|\/)/.test(String(button.url || ""))) node.dataset.url = String(button.url);
    else node.disabled = true;
    row.appendChild(node);
  });
  return row;
}

function rowFor(row) {
  const node = el("div", "qm-row");
  const text = el("div", "qm-row-text");
  text.appendChild(el("div", "qm-row-label", row.label ?? ""));
  if (present(row.detail)) text.appendChild(el("div", "qm-row-detail", row.detail));
  node.appendChild(text);
  const side = el("div", "qm-row-side");
  if (present(row.value)) side.appendChild(el("div", "qm-row-value", row.value));
  if (Array.isArray(row.inputs) && row.inputs.length) {
    const inputs = el("div", "qm-row-inputs");
    row.inputs.filter(isHash).forEach(spec => inputs.appendChild(inputFor(spec)));
    side.appendChild(inputs);
  }
  const buttons = buttonsFor(row.buttons);
  if (buttons) side.appendChild(buttons);
  if (side.children.length) node.appendChild(side);
  return node;
}

export function renderSections(container, sections) {
  const focused = container.contains(document.activeElement) ? document.activeElement : null;
  const typing = focused?.dataset.input;
  const typed = focused?.value;
  const list = (Array.isArray(sections) ? sections : []).filter(isHash);
  container.replaceChildren(...list.map((section) => {
    const node = el("div", "qm-section");
    if (present(section.title)) node.appendChild(el("div", "qm-section-title", section.title));
    const rows = (section.rows || []).filter(isHash);
    if (rows.length) {
      const box = el("div", "qm-rows");
      rows.forEach(row => box.appendChild(rowFor(row)));
      node.appendChild(box);
    }
    const buttons = buttonsFor(section.buttons);
    if (buttons) node.appendChild(buttons);
    if (present(section.note)) node.appendChild(el("div", "qm-section-note", section.note));
    return node;
  }));
  if (!typing || focused?.dataset.toggle !== undefined || focused?.tagName === "SELECT") return;
  const again = [...container.querySelectorAll("[data-input]")].find(input => input.dataset.input === typing);
  if (!again) return;
  if (typed !== again.dataset.sent) again.value = typed;
  again.focus();
}

// Listens on `root` for every control inside it, now and after any repaint.
// `send` gets the hash to send; what was pressed greys until the next frame.
export function bindControls(root, send) {
  root.addEventListener("change", (e) => {
    const input = e.target.closest("[data-input]");
    if (!input) return;
    if (input.dataset.toggle !== undefined) {
      input.closest(".qm-toggle")?.classList.add("sending");
      send({ input: input.dataset.input, value: input.checked });
      return;
    }
    if (input.value === input.dataset.sent) return;
    input.dataset.sent = input.value;
    input.classList.add("sending");
    send({ input: input.dataset.input, value: input.value.trim() });
  });
  root.addEventListener("keydown", (e) => {
    if (e.key === "Enter" && e.target.matches("input[data-input]")) e.target.blur();
  });
  root.addEventListener("click", (e) => {
    const button = e.target.closest(".qm-button");
    if (!button || button.disabled) return;
    if (button.dataset.url) {
      window.open(button.dataset.url, "_blank", "noopener");
      return;
    }
    try {
      const data = JSON.parse(button.dataset.send || "null");
      if (!isHash(data)) return;
      button.classList.add("sending");
      send(data);
    } catch (_err) {
      // A hash that didn't survive the round trip sends nothing.
    }
  });
}

// Drives the people picker through a press on a button under its list of names, and prints
// whether the names were still up at each step, as JSON for people_picker_spec.rb.

import { createPeoplePicker } from "../../app/javascript/src/agenda/people_picker.js";

function target() {
  const handlers = [];
  return {
    addEventListener(type, fn, options) { handlers.push({ type, fn, once: !!options?.once }); },
    fire(type, event = {}) {
      handlers.filter((h) => h.type === type).forEach((h) => {
        if (h.once) handlers.splice(handlers.indexOf(h), 1);
        h.fn({ preventDefault() {}, stopPropagation() {}, ...event });
      });
    },
  };
}

function node(tag) {
  const classes = new Set();
  const el = Object.assign(target(), {
    tag,
    value:    "",
    children: [],
    setAttribute() {},
    append(...kids) { el.children.push(...kids); },
    insertBefore(kid) { el.children.push(kid); },
    replaceChildren(...kids) { el.children = kids; },
    querySelectorAll: () => [],
    focus() { document.activeElement = el; el.fire("focus"); },
    classList: {
      add:      (name) => classes.add(name),
      contains: (name) => classes.has(name),
      toggle:   (name, on) => (on ? classes.add(name) : classes.delete(name)),
    },
  });
  Object.defineProperty(el, "className", { set: (names) => names.split(" ").forEach((name) => classes.add(name)) });
  return el;
}

globalThis.document = Object.assign(target(), { activeElement: null, createElement: node });

const picker = createPeoplePicker({ people: () => [{ id: 1, name: "Ana" }, { id: 2, name: "Ben" }] });
const list = picker.el.children[1];
const open = () => !list.classList.contains("hidden");
const leave = () => { document.activeElement = null; picker.input.fire("blur"); };
const out = {};

picker.input.focus();
out.focused = open();

document.fire("mousedown");
leave();
out.pressing = open();
document.fire("mouseup");
out.letGo = open();
await new Promise((resolve) => { setTimeout(resolve, 5); });
out.afterPress = open();

picker.input.focus();
leave();
out.leftWithoutAPress = open();

picker.input.focus();
list.children[0].fire("click");
out.afterPicking = open();
out.picked = picker.value().map((person) => person.name);
picker.input.fire("click");
out.tappedAgain = open();

console.log(JSON.stringify(out));

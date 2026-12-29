// Drives the real quick add modal through being closed, opened again, added and handed to the full
// form, and prints what its text field holds after each, as JSON for agenda_quick_add_spec.rb.
const path = require("path");
const { pathToFileURL } = require("url");

const SRC = path.resolve(__dirname, "..", "..", "app", "javascript", "src", "agenda");

function node() {
  const classes = new Set();
  const found = {};
  const el = {
    dataset: {}, style: {}, handlers: {}, value: "", textContent: "",
    classList: {
      add:      (name) => classes.add(name),
      remove:   (name) => classes.delete(name),
      contains: (name) => classes.has(name),
      toggle:   (name, on = !classes.has(name)) => (on ? classes.add(name) : classes.delete(name)),
    },
    addEventListener: (type, fn) => { el.handlers[type] = fn; },
    querySelector:    (selector) => (found[selector] = found[selector] || node()),
    querySelectorAll: () => [],
    closest:          () => null,
    contains:         () => false,
    append() {}, appendChild() {}, replaceChildren() {}, setAttribute() {}, removeAttribute() {}, focus() {},
  };
  return el;
}

const modal = node();
const form = modal.querySelector(".agenda-quick-form");
const input = form.querySelector(".quick-add-input");
const ready = [];
const page = {};
const shown = {};
global.document = {
  addEventListener: (type, fn) => { if (type === "DOMContentLoaded") ready.push(fn); },
  getElementById:   (id) => (id === "agenda-quick-add" ? modal : null),
  createElement:    node,
  querySelector:    () => null,
  querySelectorAll: () => [],
};
global.CustomEvent = class { constructor(type, opts) { this.type = type; this.detail = opts?.detail; } };
global.window = {
  addEventListener:       (type, fn) => { page[type] = fn; },
  location:               { search: "" },
  jQuery:                 () => ({ on: (type, fn) => { shown[type] = fn; } }),
  hideModal:              () => shown["modal.hidden"](),
  __agendaAddModalPrefill: () => {},
  AgendaStore: {
    getAgendas: () => [{ id: 1, name: "Home", editable: true }], getAgenda: () => null, getPreferences: () => null,
    getPeople: () => [], subscribe() {}, upsertItem() {},
  },
  AgendaMutationQueue: { newMutationId: () => "m", newTempId: () => "temp:m", enqueue: () => ({}), flush() {} },
  AgendaOptimisticItem: { buildOptimisticItem: () => ({}) },
};

(async () => {
  window.AgendaQuickAddParser = require(path.join(SRC, "quick_add_parser.js"));
  await import(pathToFileURL(path.join(SRC, "quick_add.js")));
  ready.forEach((fn) => fn());

  const type = (text) => { input.value = text; form.querySelector(".quick-add-input").handlers.input(); };
  const reopen = () => { shown["modal.hidden"](); shown["modal.shown"](); };
  const enqueued = (kind) => page["agenda:mutation-enqueued"]?.({ detail: { op: { kind } } });
  const out = {};

  shown["modal.shown"]();
  type("Dinner tomorrow at 6pm");
  reopen();
  out.reopened = input.value;
  out.can_add = !form.querySelector("[data-quick-submit]").disabled;

  form.handlers.submit({ preventDefault() {} });
  out.added = input.value;

  shown["modal.shown"]();
  type("Lunch tomorrow at noon");
  form.querySelector("[data-quick-advanced]").handlers.click();
  enqueued("update");
  out.handed_over = input.value;
  enqueued("create");
  out.added_there = input.value;

  process.stdout.write(JSON.stringify(out));
  process.exit(0);
})();

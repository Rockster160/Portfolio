// Asks four questions through the real confirmDialog and answers each a
// different way, printing what was drawn and what each resolved to, as JSON for
// familiar_confirm_dialog_spec.rb. The DOM is a small stand-in that does only
// what confirm_dialog.js asks of it.

class El {
  constructor(tag) {
    this.tagName = tag.toUpperCase();
    this.children = [];
    this.parent = null;
    this.listeners = {};
    this.className = "";
    this.textContent = "";
    this.open = false;
  }
  appendChild(child) { child.parent = this; this.children.push(child); return child; }
  append(...nodes) { nodes.forEach((node) => this.appendChild(node)); }
  remove() {
    if (this.parent) this.parent.children = this.parent.children.filter((c) => c !== this);
    this.parent = null;
  }
  addEventListener(type, fn) { (this.listeners[type] ||= []).push(fn); }
  fire(type, target = this) {
    for (let node = this; node; node = node.parent) (node.listeners[type] || []).forEach((fn) => fn({ target }));
  }
  click() { this.fire("click"); }
  focus() { globalThis.focused = this; }
  showModal() { this.open = true; }
  close() {
    if (!this.open) return;
    this.open = false;
    (this.listeners.close || []).forEach((fn) => fn({ target: this }));
  }
  all() { return [this, ...this.children.flatMap((c) => c.all())]; }
  find(tag) { return this.all().find((node) => node.tagName === tag.toUpperCase()); }
}

const body = new El("body");
globalThis.document = { body, createElement: (tag) => new El(tag) };

const { confirmDialog } = await import("../../app/javascript/src/pages/familiar/confirm_dialog.js");

function drawn() {
  const dialog = body.children[body.children.length - 1];
  const buttons = dialog.all().filter((node) => node.tagName === "BUTTON");
  return {
    dialog,
    shape: {
      classes:  dialog.className,
      open:     dialog.open,
      title:    dialog.find("h3")?.textContent ?? null,
      message:  dialog.find("p").textContent,
      buttons:  buttons.map((button) => ({ text: button.textContent, classes: button.className })),
      focused:  globalThis.focused?.textContent,
    },
    buttons,
  };
}

const out = {};

let asked = confirmDialog('Delete "Water plants"?', { ok: "Delete", danger: true });
let seen = drawn();
out.danger = seen.shape;
seen.buttons[1].click();
out.danger.answer = await asked;
out.danger.left_behind = body.children.length;

asked = confirmDialog("Run this in production now?", { title: "Production script", ok: "Run it" });
seen = drawn();
out.titled = seen.shape;
seen.buttons[0].click();
out.titled.answer = await asked;

asked = confirmDialog("Sure?");
seen = drawn();
out.backdrop = seen.shape;
seen.dialog.find("p").fire("click");
out.backdrop.open_after_inside_tap = seen.dialog.open;
seen.dialog.fire("click");
out.backdrop.answer = await asked;

asked = confirmDialog("Sure?");
seen = drawn();
seen.dialog.close();
out.escape = { answer: await asked };

console.log(JSON.stringify(out));

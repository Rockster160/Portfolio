// Paints the editor card a shell command opens, through the real
// renderEditorCard, then types, repaints and taps the way a person would.
// Prints what each step left on screen and what was sent, as JSON for
// familiar_editor_card_spec.rb. The DOM is a small stand-in that does only
// what editor_card.js asks of it.

class El {
  constructor(tag) {
    this.tagName = tag.toUpperCase();
    this.children = [];
    this.dataset = {};
    this.listeners = {};
    this.className = "";
    this.textContent = "";
    this.value = "";
    this.disabled = false;
  }
  setAttribute() {}
  append(...nodes) { nodes.forEach((node) => this.appendChild(node)); }
  appendChild(node) { this.children.push(node); return node; }
  replaceChildren(...nodes) { this.children = nodes; }
  addEventListener(type, fn) { (this.listeners[type] ||= []).push(fn); }
  fire(type) { (this.listeners[type] || []).forEach((fn) => fn({ target: this })); }
  all() { return [this, ...this.children.flatMap((child) => child.all())]; }
  querySelector(selector) {
    const wanted = selector.match(/data-editor-request="([^"]+)"/)?.[1];
    return this.all().slice(1).find((node) => node.tagName === "TEXTAREA" && node.dataset.editorRequest === wanted) || null;
  }
}

globalThis.CSS = { escape: (value) => value };
globalThis.document = { activeElement: null, createElement: (tag) => new El(tag) };

const { renderEditorCard } = await import("../../app/javascript/src/pages/familiar/editor_card.js");

const sent = [];
const submit = (requestId, value) => sent.push({ requestId, value });
const message = (id, extra = {}) => ({
  metadata: {
    action_request_id: id,
    action_state: "pending",
    title: "deploy-queue",
    editor: { path: "~/code/scripts/deploy-queue", text: "Fixed the thing\n" },
    ...extra,
  },
});
const box = (container) => container.all().find((node) => node.tagName === "TEXTAREA") || null;
const button = (container, label) => container.all().find((node) => node.tagName === "BUTTON" && node.textContent === label);
const text = (container) => container.all().map((node) => node.textContent).filter(Boolean);

const out = {};

const saving = new El("div");
renderEditorCard(saving, message("a"), submit);
out.opened = { box: box(saving).value, buttons: ["Cancel", "Save"].filter((label) => button(saving, label)) };
box(saving).value = "Fixed the thing\nAnd another\n";
box(saving).fire("input");
renderEditorCard(saving, message("a"), submit);
out.after_repaint = box(saving).value;
button(saving, "Save").fire("click");

const cancelling = new El("div");
renderEditorCard(cancelling, message("b"), submit);
button(cancelling, "Cancel").fire("click");
out.sent = sent;

const saved = new El("div");
renderEditorCard(saved, message("a", { action_state: "decided", action_decision: { value: "x" } }), submit);
const cancelled = new El("div");
renderEditorCard(cancelled, message("b", { action_state: "decided", action_decision: { value: null } }), submit);
out.settled = { saved: text(saved), cancelled: text(cancelled), box_after: box(saved) };

console.log(JSON.stringify(out));

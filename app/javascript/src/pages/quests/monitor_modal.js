// The monitor form: a name, icon and section for the card, and the monitor
// channel of the Jil task it shows.

import { bindIconStack } from "../../icon_stack";
import { bindShownPills } from "./shown_pills";

function option(value) {
  const node = document.createElement("option");
  node.value = value;
  return node;
}

export function setupMonitorModal({ getBoard, onSave, onDelete }) {
  const modal = document.querySelector("[data-monitor-modal]");
  const form = modal.querySelector("[data-monitor-form]");
  const title = modal.querySelector("[data-monitor-title]");
  const field = name => form.querySelector(`[data-monitor-field="${name}"]`);
  const deleteBtn = form.querySelector("[data-monitor-delete]");
  const iconStack = form.querySelector("[data-monitor-icon] [data-icon-stack]");
  bindIconStack(iconStack);
  const shown = bindShownPills(form.querySelector("[data-monitor-shown]"));
  let editing = null;
  let isNew = false;

  function open(item, { isNew: fresh = false } = {}) {
    editing = item;
    isNew = fresh;
    title.textContent = fresh ? "Add Monitor" : "Edit Monitor";
    deleteBtn.classList.toggle("hidden", fresh);
    field("name").value = item.name || "";
    field("section").value = item.section || "";
    field("channel").value = item.channel || "";
    iconStack.__setIconValue(item.icon || "", { silent: true });
    shown.set(!!item.hidden);
    const sections = [...new Set(getBoard().items.map(i => i.section).filter(Boolean))];
    modal.querySelector("[data-monitor-sections]").replaceChildren(...sections.map(option));
    modal.classList.remove("hidden");
    (fresh && !item.channel ? field("channel") : field("name")).focus();
  }

  function close() {
    modal.classList.add("hidden");
    editing = null;
  }

  form.addEventListener("submit", e => {
    e.preventDefault();
    const channel = field("channel").value.trim().replace(/^monitor::?/i, "");
    if (!channel) { field("channel").focus(); return; }
    onSave({
      ...editing,
      name:    field("name").value.trim(),
      icon:    iconStack.__iconValue().trim(),
      section: field("section").value.trim(),
      hidden:  shown.hidden(),
      channel,
    }, { isNew });
    close();
  });

  deleteBtn.addEventListener("click", () => {
    if (!editing || !window.confirm(`Delete "${editing.name || editing.channel || "this monitor"}"?`)) return;
    onDelete(editing);
    close();
  });

  modal.addEventListener("click", e => {
    if (e.target === modal || e.target.closest('[data-action="cancel"]')) close();
  });

  return { open, close };
}

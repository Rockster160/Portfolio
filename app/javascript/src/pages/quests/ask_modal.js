// The question a quest asks when it's tapped: one field per placeholder in
// its `ask`, and Save hands back what was typed — `values` by label and
// `text`, the question filled in. Cancel hands back nothing and the tap never
// happens.

import QuestAsk from "./ask";

function fieldFor(field, index) {
  const id = `quests-ask-${index}`;
  const section = document.createElement("div");
  section.className = "form-section";
  const label = document.createElement("label");
  label.className = "field-label";
  label.htmlFor = id;
  label.textContent = field.label;

  let input;
  if (field.type === "select") {
    input = document.createElement("select");
    input.appendChild(new Option("", ""));
    field.options.forEach(o => input.appendChild(new Option(o, o)));
  } else {
    input = document.createElement("input");
    input.type = field.type === "number" ? "number" : field.type === "date" ? "date" : "text";
    if (field.type === "number") {
      input.inputMode = "decimal";
      input.step = "any";
    }
    input.autocomplete = "off";
  }
  input.id = id;
  input.dataset.askLabel = field.label;
  input.dataset.askType = field.type;
  section.append(label, input);
  return section;
}

export function setupAskModal(modal) {
  const form = modal.querySelector("[data-ask-form]");
  const fields = modal.querySelector("[data-ask-fields]");
  const title = modal.querySelector("[data-ask-title]");
  let pending = null;

  function close() {
    modal.classList.add("hidden");
    fields.replaceChildren();
    pending = null;
  }

  function open(item, name, onAnswer) {
    const parsed = QuestAsk.parse(item.ask);
    pending = { parsed, onAnswer };
    title.textContent = name || item.name || "Quest";
    fields.replaceChildren(...parsed.fields.map(fieldFor));
    modal.classList.remove("hidden");
    fields.querySelector("input, select")?.focus();
  }

  form.addEventListener("submit", e => {
    e.preventDefault();
    if (!pending) { close(); return; }
    const { parsed, onAnswer } = pending;
    const values = {};
    fields.querySelectorAll("[data-ask-label]").forEach(input => {
      values[input.dataset.askLabel] = QuestAsk.coerce(input.value, input.dataset.askType);
    });
    close();
    onAnswer({ values, text: QuestAsk.fill(parsed, values) });
  });

  modal.addEventListener("click", e => {
    if (e.target === modal || e.target.closest('[data-action="cancel"]')) close();
  });

  return { open, close };
}

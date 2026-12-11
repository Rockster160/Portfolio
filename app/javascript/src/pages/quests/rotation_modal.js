// The rotation form: a name and icon for the whole thing, whether an option
// comes once a week or any day, then one row per option — its own icon, a
// name, whether it's a daily pick (on any day or a fixed one) or an extra that
// can turn up alongside, what it means, and the rules it holds while it's here.

import QuestRules from "./rules";
import QuestRotation from "./rotation";
import { bindIconStack } from "../../icon_stack";
import { bindShownPills } from "./shown_pills";
import { loadIconPool } from "../../icon_picker";
import { createSearchPicker } from "../../summons_search";

// "Shovel counts ×2" or "Rock logs nothing".
const RULE_KINDS = [["scale", "counts ×"], ["quiet", "logs and fires nothing"]];
const DAYS = [["", "Any day"], ["1", "Mon"], ["2", "Tue"], ["3", "Wed"], ["4", "Thu"], ["5", "Fri"], ["6", "Sat"], ["0", "Sun"]];

function el(tag, attrs = {}) {
  const node = document.createElement(tag);
  Object.entries(attrs).forEach(([k, v]) => {
    if (k === "text") node.textContent = v;
    else node.setAttribute(k, v);
  });
  return node;
}

function select(key, options, value) {
  const node = el("select", { "data-k": key });
  options.forEach(([v, label]) => node.appendChild(el("option", { value: v, text: label })));
  node.value = String(value ?? "");
  return node;
}

export function setupRotationModal({ getBoard, onSave, onDelete }) {
  const modal = document.querySelector("[data-rotation-modal]");
  const form = modal.querySelector("[data-rotation-form]");
  const title = modal.querySelector("[data-rotation-title]");
  const nameInput = form.querySelector('[data-rotation-field="name"]');
  const sectionInput = form.querySelector('[data-rotation-field="section"]');
  const rowsEl = form.querySelector("[data-rotation-options]");
  const deleteBtn = form.querySelector("[data-rotation-delete]");
  const iconStack = form.querySelector("[data-rotation-icon] [data-icon-stack]");
  const rowTemplate = modal.querySelector('[data-template="rotation-option"]');
  bindIconStack(iconStack);
  const shown = bindShownPills(form.querySelector("[data-rotation-shown]"));
  const repeatPills = form.querySelector("[data-rotation-repeat]");
  let editing = null;
  let isNew = false;

  function setRepeat(value) {
    repeatPills.querySelectorAll(".pill").forEach(p => p.classList.toggle("active", p.dataset.value === value));
    form.querySelectorAll("[data-repeat-hint]").forEach(h => h.classList.toggle("hidden", h.dataset.repeatHint !== value));
  }
  const repeat = () => repeatPills.querySelector(".pill.active")?.dataset.value || "weekly";
  repeatPills.addEventListener("click", e => {
    const pill = e.target.closest(".pill");
    if (pill) setRepeat(pill.dataset.value);
  });

  // Every quest a rule can name: rotations and monitors don't count.
  function questOptions() {
    const board = getBoard();
    const date = QuestRules.gameDate(new Date(), QuestRules.resetHourOf(board));
    return board.items.filter(i => i.kind !== "rotation" && i.kind !== "monitor").map(i => {
      const title = QuestRules.displayName(i, QuestRules.resolveTarget(board, i, date)) || "(unnamed)";
      return { id: i.id, title, icon: i.icon };
    });
  }

  function addRule(list, rule) {
    const item = el("input", { type: "hidden", "data-r": "item", value: rule.item || "" });
    const picker = createSearchPicker({
      config:   { options: questOptions(), placeholder: "Search quests…" },
      value:    rule.item ? { id: rule.item } : null,
      onChange: pick => { item.value = pick?.id ?? ""; },
    });
    const pick = el("div", { class: "quests-pick" });
    pick.append(item, picker);
    const kind = select("kind", RULE_KINDS, rule.kind || "scale");
    kind.removeAttribute("data-k");
    kind.dataset.r = "kind";
    const factor = el("input", {
      type: "number", min: "0", step: "any", inputmode: "decimal", class: "quests-num", "data-r": "factor",
      "aria-label": "Times over",
    });
    factor.value = rule.factor ?? 2;
    const syncKind = () => factor.classList.toggle("hidden", kind.value !== "scale");
    kind.addEventListener("change", syncKind);
    syncKind();
    const remove = el("button", { type: "button", class: "quests-row-remove", "data-remove-rule": "", "aria-label": "Remove", text: "×" });
    const row = el("div", { class: "quests-row" });
    row.append(pick, kind, factor, remove);
    list.appendChild(row);
  }

  function readRules(row) {
    return Array.from(row.querySelectorAll("[data-option-rules] .quests-row")).map(rule => {
      const v = k => rule.querySelector(`[data-r="${k}"]`)?.value ?? "";
      const kind = v("kind") === "quiet" ? "quiet" : "scale";
      if (kind === "quiet") return { item: v("item"), kind };
      const typed = v("factor").trim();
      const factor = typed === "" ? 1 : Math.max(0, Number(typed));
      return { item: v("item"), kind, factor: Number.isFinite(factor) ? factor : 1 };
    }).filter(rule => rule.item);
  }

  function addRow(option) {
    const row = rowTemplate.content.firstElementChild.cloneNode(true);
    row.dataset.optionId = option.id;
    const stack = row.querySelector("[data-icon-stack]");
    const bound = bindIconStack(stack);
    stack.__setIconValue(option.icon || "", { silent: true });
    loadIconPool().then(() => bound?.render?.());

    const name = row.querySelector('[data-k="name"]');
    name.value = option.name || "";
    row.querySelector('[data-k="notes"]').value = option.notes || "";
    const rules = row.querySelector("[data-option-rules]");
    (option.rules || []).forEach(rule => addRule(rules, rule));
    const slot = select("slot", [["main", "Daily pick"], ["extra", "Extra"]], option.slot || "main");
    const day = select("day", DAYS, QuestRotation.fixedDay(option) ?? "");
    const syncDay = () => day.classList.toggle("hidden", slot.value === "extra");
    slot.addEventListener("change", syncDay);
    syncDay();
    row.querySelector("[data-option-settings]").append(slot, day);
    rowsEl.appendChild(row);
    return row;
  }

  function readOptions() {
    return Array.from(rowsEl.querySelectorAll("[data-option-id]")).map(row => {
      const v = k => row.querySelector(`[data-k="${k}"]`)?.value ?? "";
      const slot = v("slot") === "extra" ? "extra" : "main";
      const day = parseInt(v("day"), 10);
      return {
        id:   row.dataset.optionId,
        name: v("name").trim(),
        icon: row.querySelector("[data-icon-stack]").__iconValue().trim(),
        slot,
        day:   slot === "main" && day >= 0 ? day : null,
        notes: v("notes").trim(),
        rules: readRules(row),
      };
    }).filter(o => o.name || o.icon);
  }

  function open(item, { isNew: fresh = false } = {}) {
    editing = item;
    isNew = fresh;
    title.textContent = fresh ? "Add Rotation" : "Edit Rotation";
    deleteBtn.classList.toggle("hidden", fresh);
    nameInput.value = item.name || "";
    sectionInput.value = item.section || "";
    iconStack.__setIconValue(item.icon || "", { silent: true });
    shown.set(!!item.hidden);
    setRepeat(item.repeat === "any" ? "any" : "weekly");
    rowsEl.replaceChildren();
    (item.options || []).forEach(addRow);
    if (!item.options?.length) addRow(QuestRotation.newOption());
    const sections = QuestRules.sectionNames(getBoard());
    modal.querySelector("[data-rotation-sections]").replaceChildren(...sections.map(n => el("option", { value: n })));
    modal.classList.remove("hidden");
    if (fresh) nameInput.focus();
  }

  function close() {
    modal.classList.add("hidden");
    editing = null;
  }

  form.addEventListener("click", e => {
    if (e.target.closest("[data-rotation-add]")) {
      addRow(QuestRotation.newOption()).querySelector('[data-k="name"]').focus();
      return;
    }
    const addRuleButton = e.target.closest("[data-add-option-rule]");
    if (addRuleButton) {
      addRule(addRuleButton.closest("[data-option-id]").querySelector("[data-option-rules]"), {});
      return;
    }
    const removeRule = e.target.closest("[data-remove-rule]");
    if (removeRule) { removeRule.closest(".quests-row")?.remove(); return; }
    const remove = e.target.closest("[data-remove-option]");
    if (remove) remove.closest("[data-option-id]")?.remove();
  });

  form.addEventListener("submit", e => {
    e.preventDefault();
    const name = nameInput.value.trim();
    if (!name) { nameInput.focus(); return; }
    onSave({
      ...editing,
      name,
      icon:    iconStack.__iconValue().trim(),
      section: sectionInput.value.trim(),
      hidden:  shown.hidden(),
      repeat:  repeat(),
      options: readOptions(),
    }, { isNew });
    close();
  });

  deleteBtn.addEventListener("click", () => {
    if (!editing || !window.confirm(`Delete "${editing.name || "this rotation"}" and everything picked on it?`)) return;
    onDelete(editing);
    close();
  });

  modal.addEventListener("click", e => {
    if (e.target === modal || e.target.closest('[data-action="cancel"]')) close();
  });

  return { open, close };
}

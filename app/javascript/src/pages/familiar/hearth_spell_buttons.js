// Spell buttons in a hearth's settings: a circle on the hearth that casts an
// Arcana spell (the Whisper fed/quiet/nap/gone controls). A button is mostly the
// spell it's attached to; its label, icon and colour are how it looks until the
// spell's own tile says otherwise (see chore_hearth.js#followTiles).
//
// The list is kept in place - a row added, changed or removed on its own - and
// every save hands the hearth the circle to put in or take out, so neither the
// list nor the pad is emptied and redrawn.

import { bindIconStack } from "../../icon_stack";
import { renderIconValue } from "../../icon_picker";
import Sortable from "../../../arcana/Sortable.min.js";

const LIST_URL = "/familiar/hearth/spell_buttons";
const ITEM_URL = (id) => `/familiar/hearth/spell_buttons/${id}`;
const DEFAULT_COLOR = "#94A3B8";
const ORDER_URL = "/familiar/hearth/spell_buttons/order";

// A grip at the front of a settings row, for dragging it into place.
export function rowHandle() {
  const grip = document.createElement("span");
  grip.className = "familiar-hearth-row-handle";
  grip.setAttribute("aria-hidden", "true");
  grip.textContent = "⋮⋮";
  return grip;
}

// Drag-to-reorder for a settings list; `onOrder(rows)` gets the rows as they
// now stand.
export function sortableRows(listEl, rowSelector, onOrder) {
  return Sortable.create(listEl, {
    animation: 150,
    draggable: rowSelector,
    handle: ".familiar-hearth-row-handle",
    ghostClass: "familiar-hearth-row-ghost",
    forceFallback: true,
    fallbackOnBody: true,
    fallbackTolerance: 0,
    onEnd: (e) => {
      if (e.oldIndex !== e.newIndex) onOrder(Array.from(listEl.querySelectorAll(rowSelector)));
    },
  });
}

// The picker: every spell this person can cast, searched by name and by the
// tile it answers on, every word having to match.
function initSpellPicker(dialog) {
  if (!dialog) return { open: async () => null };

  const searchEl = dialog.querySelector("[data-btp-search]");
  const listEl = dialog.querySelector("[data-btp-list]");
  const emptyEl = dialog.querySelector("[data-btp-empty]");
  let spells = [];
  let settle = null;

  function finish(spell) {
    const done = settle;
    settle = null;
    if (dialog.open) dialog.close();
    done?.(spell);
  }

  function render() {
    const words = (searchEl?.value || "").toLowerCase().split(/\s+/).filter(Boolean);
    const rows = spells
      .filter((spell) => {
        const hay = `${spell.name} ${spell.monitor || ""}`.toLowerCase();
        return words.every((w) => hay.includes(w));
      })
      .map((spell) => {
        const row = document.createElement("button");
        row.type = "button";
        row.className = "familiar-hearth-spell-option";
        const name = document.createElement("span");
        name.textContent = spell.name;
        row.appendChild(name);
        if (spell.monitor) {
          const tile = document.createElement("span");
          tile.className = "familiar-hearth-spell-option-tile";
          tile.textContent = "live";
          tile.title = `Answers on ${spell.monitor}, so the button can show what it says`;
          row.appendChild(tile);
        }
        row.addEventListener("click", () => finish(spell));
        return row;
      });
    listEl?.replaceChildren(...rows);
    if (emptyEl) emptyEl.hidden = rows.length > 0;
  }

  searchEl?.addEventListener("input", render);
  dialog.querySelector("[data-btp-cancel]")?.addEventListener("click", () => finish(null));
  dialog.addEventListener("close", () => finish(null));
  dialog.addEventListener("click", (e) => {
    if (e.target === dialog) finish(null);
  });

  return {
    open(options) {
      spells = options || [];
      if (searchEl) searchEl.value = "";
      render();
      return new Promise((resolve) => {
        settle = resolve;
        dialog.showModal();
        searchEl?.focus();
      });
    },
  };
}

export function initHearthSpellButtons({
  root, apiCall, tagsFn, conversationIdFn, onSaved, onRemoved, onReordered, flashSaved,
}) {
  const sectionEl = root.querySelector("[data-hearth-spells-section]");
  const listEl = root.querySelector("[data-hearth-spells-list]");
  const dialogEl = root.querySelector("[data-tb-dialog]");
  const formEl = root.querySelector("[data-tb-form]");
  if (!sectionEl || !listEl || !dialogEl || !formEl) return { refresh: () => {}, reset: () => {} };

  const field = (name) => formEl.querySelector(`[data-tb-${name}]`);
  const titleEl = field("title");
  const pickEl = field("spell-pick");
  const hintEl = field("hint");
  const labelEl = field("label");
  // The chores form's icon square: type or paste one, search, or upload.
  const iconStack = formEl.querySelector("[data-icon-stack]");
  bindIconStack(iconStack);
  const setIcon = (value) => iconStack?.__setIconValue?.(value, { silent: true });
  const iconValue = () => iconStack?.__iconValue?.() || "";
  const colorEl = field("color");
  const tagsEl = field("tags");
  const idEl = field("id");
  const spellEl = field("spell");
  const saveEl = field("save");
  const errorEl = field("error");
  const picker = initSpellPicker(root.querySelector("[data-hearth-spell-picker]"));

  let spells = [];
  let dirty = false;

  const tags = () => tagsFn() || [];
  const markDirty = () => {
    dirty = true;
    dialogEl.dataset.dirty = "true";
  };

  function showError(text) {
    if (!errorEl) return;
    errorEl.hidden = !text;
    errorEl.textContent = text || "";
  }

  // What the Casts button says, and what a blank label falls back to.
  function showSpell(spell) {
    if (spellEl) spellEl.value = spell ? String(spell.id) : "";
    if (pickEl) pickEl.textContent = spell ? spell.name : "Pick a spell…";
    if (labelEl) labelEl.placeholder = spell ? spell.name : "The spell's name";
    if (hintEl) {
      hintEl.hidden = !spell?.monitor;
      hintEl.textContent = spell?.monitor
        ? "This spell answers on a live tile, so the button shows what the tile says, as it does on Quick Actions. The label stays underneath."
        : "";
    }
  }

  function reset() {
    if (dialogEl.open) dialogEl.close();
    dirty = false;
    dialogEl.dataset.dirty = "false";
    if (titleEl) titleEl.textContent = "New spell button";
    if (idEl) idEl.value = "";
    if (labelEl) labelEl.value = "";
    setIcon("");
    if (colorEl) colorEl.value = DEFAULT_COLOR;
    if (tagsEl) tagsEl.value = tags().filter((t) => t.toLowerCase() !== "all").join(", ");
    if (saveEl) saveEl.textContent = "Add button";
    showSpell(null);
    showError("");
  }

  function edit(button) {
    reset();
    if (titleEl) titleEl.textContent = "Edit spell button";
    if (idEl) idEl.value = String(button.id);
    if (labelEl) labelEl.value = button.label || "";
    setIcon(button.icon || "");
    if (colorEl) colorEl.value = button.color || DEFAULT_COLOR;
    if (tagsEl) tagsEl.value = (button.tags || []).join(", ");
    if (saveEl) saveEl.textContent = "Save";
    showSpell(spells.find((s) => s.id === button.spell_id) || { id: button.spell_id, name: button.spell_name, monitor: button.monitor });
    dialogEl.showModal();
  }

  function buildRow(button) {
    const row = document.createElement("div");
    row.className = "familiar-hearth-button-row";
    row.dataset.tbRow = String(button.id);

    const open = document.createElement("button");
    open.type = "button";
    open.className = "familiar-hearth-button-edit";
    const swatch = document.createElement("span");
    swatch.className = "familiar-hearth-button-swatch";
    const label = document.createElement("span");
    label.className = "familiar-hearth-button-label";
    const casts = document.createElement("span");
    casts.className = "familiar-hearth-button-who";
    open.append(swatch, label, casts);
    open.addEventListener("click", () => edit(row._button));

    const del = document.createElement("button");
    del.type = "button";
    del.className = "familiar-hearth-button-del";
    del.textContent = "×";
    del.addEventListener("click", () => remove(row._button));

    row.append(rowHandle(), open, del);
    return row;
  }

  function fillRow(row, button) {
    row._button = button;
    const swatch = row.querySelector(".familiar-hearth-button-swatch");
    swatch.replaceChildren();
    swatch.style.background = button.icon ? "" : button.color || "";
    if (button.icon) {
      const glyph = document.createElement("span");
      glyph.className = "familiar-hearth-icon";
      renderIconValue(glyph, button.icon);
      swatch.appendChild(glyph);
    }
    row.querySelector(".familiar-hearth-button-label").textContent = button.label;
    row.querySelector(".familiar-hearth-button-who").textContent = `Casts ${button.spell_name || "a spell you can't see any more"}`;
    row.querySelector(".familiar-hearth-button-del").setAttribute("aria-label", `Delete ${button.label}`);
  }

  function paintEmpty() {
    let none = listEl.querySelector("[data-tb-none]");
    const empty = !listEl.querySelector("[data-tb-row]");
    if (empty && !none) {
      none = document.createElement("p");
      none.className = "familiar-hearth-tag-empty";
      none.dataset.tbNone = "";
      none.textContent = "No spell buttons on this hearth yet.";
      listEl.appendChild(none);
    }
    if (!empty) none?.remove();
  }

  // One row in place: changed, added at the end, or (when it no longer
  // belongs to this hearth's groups) taken out.
  function upsertRow(button, belongs = true) {
    let row = listEl.querySelector(`[data-tb-row="${button.id}"]`);
    if (!belongs) {
      row?.remove();
    } else {
      if (!row) {
        row = buildRow(button);
        listEl.appendChild(row);
      }
      fillRow(row, button);
    }
    paintEmpty();
  }

  // The list as the server has it, matched to the rows already there.
  async function refresh() {
    const named = tags().filter((t) => t.toLowerCase() !== "all");
    sectionEl.hidden = !named.length;
    if (!named.length) return;

    try {
      const data = await apiCall(`${LIST_URL}?tags=${encodeURIComponent(named.join(","))}`, "GET");
      spells = Array.isArray(data?.spells) ? data.spells : [];
      const buttons = Array.isArray(data?.buttons) ? data.buttons : [];
      const keepIds = new Set(buttons.map((b) => String(b.id)));
      listEl.querySelectorAll("[data-tb-row]").forEach((row) => {
        if (!keepIds.has(row.dataset.tbRow)) row.remove();
      });
      buttons.forEach((button) => upsertRow(button));
      // In the server's order, moving the rows that are already there.
      buttons.forEach((button) => listEl.appendChild(listEl.querySelector(`[data-tb-row="${button.id}"]`)));
      paintEmpty();
    } catch (e) {
      // The list stays as it was; the hearth itself still works.
    }
  }

  // On this hearth when it shares one of the groups the hearth watches.
  function belongsHere(button) {
    const mine = tags().map((t) => t.toLowerCase());
    return (button.tags || []).some((t) => mine.includes(String(t).toLowerCase()));
  }

  async function submit(e) {
    e.preventDefault();
    if (!spellEl?.value) return showError("Pick the spell it casts.");

    const id = idEl?.value;
    const payload = {
      conversation_id: conversationIdFn?.(),
      button: {
        spell_id: spellEl.value,
        label: labelEl?.value.trim() || "",
        icon: iconValue().trim(),
        color: colorEl?.value || "",
        tags_csv: tagsEl?.value || "",
      },
    };
    try {
      const data = await apiCall(id ? ITEM_URL(id) : LIST_URL, id ? "PATCH" : "POST", payload);
      const button = data?.button;
      if (!button) throw new Error("no_button");
      const belongs = belongsHere(button);
      upsertRow(button, belongs);
      onSaved?.(data.item, belongs);
      reset();
      flashSaved?.();
    } catch (err) {
      showError(err.body?.errors?.join(", ") || "Couldn't save that button.");
    }
  }

  // Dragged into a new place: the hearth follows once it's stored.
  sortableRows(listEl, "[data-tb-row]", async (rows) => {
    try {
      await apiCall(ORDER_URL, "POST", {
        conversation_id: conversationIdFn?.(), ids: rows.map((row) => Number(row.dataset.tbRow)),
      });
      onReordered?.();
      flashSaved?.();
    } catch (e) {
      // Not stored; the next refresh puts the rows back as they are.
    }
  });

  async function remove(button) {
    if (!button) return;
    try {
      await apiCall(`${ITEM_URL(button.id)}?conversation_id=${encodeURIComponent(conversationIdFn?.() ?? "")}`, "DELETE");
      upsertRow(button, false);
      onRemoved?.(button.id);
      if (idEl?.value === String(button.id)) reset();
      flashSaved?.();
    } catch (e) {
      // Still there to try again.
    }
  }

  root.querySelector("[data-tb-new]")?.addEventListener("click", () => {
    reset();
    dialogEl.showModal();
  });
  field("cancel")?.addEventListener("click", reset);
  pickEl?.addEventListener("click", async () => {
    if (!spells.length) await refresh();
    const spell = await picker.open(spells);
    if (!spell) return;
    showSpell(spell);
    markDirty();
  });
  formEl.addEventListener("submit", submit);
  formEl.addEventListener("input", markDirty);
  formEl.addEventListener("icon-stack-change", markDirty);
  dialogEl.addEventListener("close", () => {
    if (dirty || idEl?.value) reset();
  });

  return { refresh, reset };
}

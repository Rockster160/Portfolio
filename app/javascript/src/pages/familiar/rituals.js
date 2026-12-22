// The saved-rituals manager, opened from the Familiar drawer.
//
// A ritual's STEPS are talent calls with validated arguments, which is a bad
// thing to hand-edit in a TEXT BOX - and that was the whole objection, so this
// isn't one. The builder draws its fields from the talent registry, which already
// declares every argument, its type and whether it's required, so it can only
// offer arguments that exist; and the server runs the same `sanitize` a ritual
// saved in conversation goes through, including each talent's own `confirm`. A
// step naming a chore that isn't there is refused with the talent's own sentence
// rather than saved broken.
//
// The rest is what conversation is bad at: seeing everything at once, fixing a
// name, muting one, throwing one away, dropping a step, dragging them into a
// different order and changing how many times one runs.
//
// Hydrated when the drawer opens rather than at boot — most sessions never
// open it, and the list is only interesting once it's on screen.
//
// Pinning is the one thing here that isn't housekeeping. Every enabled ritual
// is already on the Quick grid and the wall tablet; starring one moves it to
// the front of both, and their order there is the order they drag them into.

import Sortable from "../../../arcana/Sortable.min.js";
import { escapeHtml, escapeAttr, fieldFor, readPayload, stepPhrase, durationRead } from "./ritual_step.js";
import { confirmDialog } from "./confirm_dialog";

async function apiCall(url, method, body) {
  const csrf = document.querySelector('meta[name="csrf-token"]')?.getAttribute("content") || "";
  const options = {
    method,
    credentials: "same-origin",
    headers: { Accept: "application/json", "X-CSRF-Token": csrf },
  };
  if (body != null) {
    options.headers["Content-Type"] = "application/json";
    options.body = JSON.stringify(body);
  }
  const res = await fetch(url, options);
  if (!res.ok) {
    // Carry the server's own sentence up. A refused step is a talent saying why
    // it can't run - "there's no chore called Bins" - and that is strictly
    // better than anything this file could write in its place.
    const said = await res.json().catch(() => null);
    const error = new Error(`http_${res.status}`);
    error.detail = Array.isArray(said?.errors) ? said.errors.join("; ") : (said?.error || null);
    throw error;
  }
  if (res.status === 204) return null;
  return res.json();
}

export function initRituals({
  panel, list, empty, indexUrl, onCount,
  addBtn, picker, pickerList, pickerEmpty, pickerSearch,
  newBtn, builder, builderForm, builderTitle, builderAbout, builderName, builderDesc,
  builderMade, builderSteps, builderNone, builderSave, builderCancel, builderError,
  talentPick, talentSearch, talentList, talentNone, talentArgs,
}) {
  if (!panel || !list) return null;

  let rituals = [];
  let loading  = false;
  let sortable = null;

  // Pinned first, in grid order, so the drawer reads the way the Quick grid
  // looks — dragging one here is only meaningful if you can see the order
  // you're dragging it into.
  function pinned() {
    return rituals
      .filter((r) => r.position != null)
      .sort((a, b) => a.position - b.position);
  }

  function sorted() {
    return pinned().concat(rituals.filter((r) => r.position == null));
  }

  function pinnedIds() {
    return pinned().map((r) => r.id);
  }

  function render() {
    // The panel is a dialog you deliberately opened, so an empty one owes you
    // an explanation rather than hiding itself the way the inline drawer
    // section used to.
    if (empty) empty.hidden = rituals.length > 0;
    onCount?.(rituals.length);
    list.innerHTML = sorted().map((r) => {
      const steps  = stepRowsFor(r);
      const off    = r.enabled ? "" : " familiar-ritual-off";
      const isPin  = r.position != null;
      // Only pinned rows are draggable: the order being dragged into is the
      // Quick grid's, and an unpinned ritual isn't on it.
      const drag   = isPin ? " familiar-ritual-pinned" : "";
      // The grip is separate from the star on purpose: the star is a tap and
      // the grip is a drag, and one element answering to both means every
      // slightly-moved tap is ambiguous.
      const handle = `<span class="familiar-ritual-grip" data-ritual-grip aria-hidden="true">⠿</span>`;
      const grip   = isPin ? handle : "";
      // "Front" rather than "add/remove": every enabled ritual is already on
      // the Quick grid and the wall, and starring is what moves it up.
      const pinTip = isPin ? "Unpin from the front" : "Pin to the front";
      return `
        <li class="familiar-ritual${off}${drag}" data-ritual-id="${r.id}">
          <div class="familiar-ritual-head">
            ${grip}
            <button type="button" class="familiar-ritual-pin" data-ritual-pin aria-pressed="${isPin}" title="${pinTip}" aria-label="${pinTip}">${isPin ? "★" : "☆"}</button>
            <button type="button" class="familiar-ritual-name" data-ritual-rename title="Rename">${escapeHtml(r.name)}</button>
            <button type="button" class="familiar-ritual-group${(r.tags && r.tags.length) ? " familiar-ritual-group-set" : ""}" data-ritual-group title="Hearth groups — which chore hearths this ritual appears on">${(r.tags && r.tags.length) ? escapeHtml(r.tags.join(", ")) : "group"}</button>
            <button type="button" class="familiar-ritual-toggle" data-ritual-toggle aria-label="${r.enabled ? "Turn off" : "Turn on"}">${r.enabled ? "on" : "off"}</button>
            <button type="button" class="familiar-ritual-remove" data-ritual-remove aria-label="Delete">×</button>
          </div>
          ${r.description ? `<p class="familiar-ritual-desc">${escapeHtml(r.description)}</p>` : ""}
          <ol class="familiar-ritual-steps" data-ritual-steps>${steps}</ol>
          <button type="button" class="familiar-ritual-addstep" data-ritual-add-step>＋ step</button>
        </li>
      `;
    }).join("");
    bindSortable();
    bindStepSortables();
  }

  // The count has its own control, so the "×3" step_phrase tacks on would be
  // the same number said twice.
  function phraseOf(step) {
    return step.countable ? step.phrase.replace(/\s*×\d+\s*$/, "") : step.phrase;
  }

  function stepRowsFor(ritual) {
    const rows = ritual.step_rows || [];
    // Removing the last step would leave a ritual that can't run, and the
    // server refuses it - so don't offer the button rather than explaining the
    // refusal afterwards. Deleting the whole ritual is right there.
    const removable = rows.length > 1;

    return rows.map((s) => `
      <li class="familiar-step" data-step-index="${s.index}" data-step-count="${s.count}">
        <span class="familiar-step-grip" data-step-grip aria-hidden="true">⠿</span>
        <span class="familiar-step-phrase">${escapeHtml(phraseOf(s))}</span>
        ${s.countable ? `
          <span class="familiar-step-count">
            <button type="button" class="familiar-step-step" data-step-less aria-label="One fewer">−</button>
            <span class="familiar-step-times">×${s.count}</span>
            <button type="button" class="familiar-step-step" data-step-more aria-label="One more">+</button>
          </span>
        ` : ""}
        ${removable ? `<button type="button" class="familiar-step-remove" data-step-remove aria-label="Remove step">×</button>` : ""}
      </li>
    `).join("");
  }

  // Rebuilt after every render because render() replaces the whole list.
  function bindSortable() {
    sortable?.destroy();
    sortable = Sortable.create(list, {
      animation:     150,
      draggable:     ".familiar-ritual-pinned",
      handle:        ".familiar-ritual-grip",
      ghostClass:    "familiar-ritual-ghost",
      // Matches the timers hearth: the native HTML5 drag is unreliable inside a
      // scrolling drawer on iOS.
      forceFallback:     true,
      fallbackOnBody:    true,
      fallbackTolerance: 0,
      onEnd: () => {
        const ids = Array.from(list.querySelectorAll(".familiar-ritual-pinned"))
          .map((el) => Number(el.dataset.ritualId))
          .filter(Boolean);
        reorder(ids);
      },
    });
  }

  // One Sortable per ritual, because a step belongs to its own ritual and
  // dragging one across into another would be meaningless.
  function bindStepSortables() {
    list.querySelectorAll("[data-ritual-steps]").forEach((ol) => {
      Sortable.create(ol, {
        animation:         150,
        handle:            ".familiar-step-grip",
        ghostClass:        "familiar-step-ghost",
        forceFallback:     true,
        fallbackOnBody:    true,
        fallbackTolerance: 0,
        onEnd: (evt) => {
          const ritual = ritualFor(evt.to);
          if (ritual) saveSteps(ritual, evt.to);
        },
      });
    });
  }

  // The whole step list every time, same as the grid reorder: the order is one
  // fact, and a per-step request would leave it half-applied if one failed.
  //
  // Read off the DOM rather than from state, because after a drag the DOM IS
  // the order - nothing else knows about it yet.
  async function saveSteps(ritual, ol) {
    const steps = Array.from(ol.querySelectorAll("[data-step-index]")).map((li) => ({
      index: Number(li.dataset.stepIndex),
      count: Number(li.dataset.stepCount) || 1,
    }));

    try {
      const updated = await apiCall(`${indexUrl}/${ritual.id}/steps`, "PATCH", { steps });
      if (!updated) return;
      const i = rituals.findIndex((r) => r.id === ritual.id);
      if (i >= 0) rituals[i] = updated;
      render();
    } catch (e) {
      // Put the steps back the way the server still has them, rather than
      // leaving a drag on screen that didn't save.
      render();
    }
  }

  // One request for the whole grid. Positions are rewritten from the list sent,
  // and anything left out is unpinned — so this is pin, unpin and reorder.
  async function reorder(ids) {
    try {
      const data = await apiCall(`${indexUrl}/reorder`, "POST", { ids });
      if (data && Array.isArray(data.rituals)) {
        rituals = data.rituals;
        render();
      }
    } catch (e) {
      // Put the rows back where the server still thinks they are, rather than
      // leaving the drag showing an order that didn't save.
      render();
    }
  }

  async function refresh() {
    if (loading) return;
    loading = true;
    try {
      const data = await apiCall(indexUrl, "GET");
      if (data && Array.isArray(data.rituals)) {
        rituals = data.rituals;
        render();
      }
    } catch (e) {
      // A drawer that can't reach the server just shows what it had. The
      // rituals still run — this panel is not on the path that matters.
    } finally {
      loading = false;
    }
  }

  function ritualFor(el) {
    const row = el.closest?.("[data-ritual-id]");
    if (!row) return null;
    const id = Number(row.dataset.ritualId);
    return rituals.find((r) => r.id === id) || null;
  }

  async function patch(ritual, attrs) {
    try {
      const updated = await apiCall(`${indexUrl}/${ritual.id}`, "PATCH", { ritual: attrs });
      if (!updated) return;
      const i = rituals.findIndex((r) => r.id === ritual.id);
      if (i >= 0) rituals[i] = updated;
      render();
    } catch (e) {}
  }

  // ---- adding an Arcana automation as a one-tap button ----
  //
  // The server only offers the ones firable by name alone. A spell with data
  // filters on its attunement needs a payload built, and there's nowhere on a
  // button to say what that payload is — so those stay conversational rather
  // than becoming a button that looks fine and never fires.

  let arcanaActions = [];

  // Name, description and the raw scope all match, because which one you'd
  // reach for depends on the automation: "Scene: Chill" is findable by name,
  // an ESP button is only findable by what its description says it does, and
  // someone who wrote the attunement will type the scope.
  function matching(term) {
    const q = term.trim().toLowerCase();
    if (!q) return arcanaActions;
    return arcanaActions.filter((a) =>
      `${a.name} ${a.description || ""} ${a.scope || ""}`.toLowerCase().includes(q));
  }

  function paintPicker() {
    if (!pickerList) return;
    const term = pickerSearch?.value || "";
    const shown = matching(term);

    if (pickerEmpty) {
      // Two different nothings: nothing left to add at all, versus nothing
      // matching what they typed. Saying "everything already has a button"
      // to someone mid-search would read as a bug.
      pickerEmpty.hidden = shown.length > 0;
      pickerEmpty.textContent = arcanaActions.length === 0
        ? "Nothing left to add — every automation you can fire by name already has a button."
        : `No automation matches "${term.trim()}".`;
    }

    pickerList.innerHTML = shown.map((a) => `
      <li class="familiar-arcana-action" data-arcana-id="${a.id}" data-arcana-name="${escapeAttr(a.name)}">
        <button type="button" class="familiar-arcana-add" data-arcana-add>
          <span class="familiar-arcana-name">${escapeHtml(a.name)}</span>
          ${a.description ? `<span class="familiar-arcana-desc">${escapeHtml(a.description)}</span>` : ""}
          <span class="familiar-arcana-scope">${escapeHtml(a.scope || "")}</span>
        </button>
      </li>
    `).join("");
  }

  async function togglePicker() {
    if (!picker) return;
    if (!picker.hidden) {
      picker.hidden = true;
      return;
    }
    picker.hidden = false;
    if (pickerSearch) pickerSearch.value = "";
    try {
      const data = await apiCall(`${indexUrl}/arcana_actions`, "GET");
      arcanaActions = Array.isArray(data?.actions) ? data.actions : [];
    } catch (e) {
      arcanaActions = [];
    }
    paintPicker();
    pickerSearch?.focus();
  }

  pickerSearch?.addEventListener("input", paintPicker);

  async function addArcana(id, spellName) {
    // Prefilled with the automation's own name, because that's usually right,
    // and editable because a wall button wants "Preheat" where the spell is
    // called "Printer - Preheat".
    const label = window.prompt("Button label", spellName);
    if (label === null) return;

    try {
      await apiCall(indexUrl, "POST", { spell_id: id, name: label.trim() || spellName });
      if (picker) picker.hidden = true;
      await refresh();
    } catch (e) {
      window.alert("Couldn't add that one.");
    }
  }

  addBtn?.addEventListener("click", togglePicker);
  pickerList?.addEventListener("click", (e) => {
    const row = e.target.closest?.("[data-arcana-id]");
    if (row && e.target.closest("[data-arcana-add]")) addArcana(Number(row.dataset.arcanaId), row.dataset.arcanaName);
  });

  // ---- building one out of the registry's own fields ----
  //
  // Its own dialog rather than a panel unfolding under the list: it is a form
  // you fill in and finish, and three bare fields stacked under the last saved
  // ritual read as part of that ritual.
  //
  // Two modes, one form. With no ritual named it collects steps into a draft
  // and saves them as a new ritual; opened from a row's "＋ step" it appends to
  // that ritual as soon as the step is filled in, because there is nothing to
  // name and nothing left to save.

  let talents    = [];
  let draft    = [];
  let appendTo = null;
  let chosen   = null;

  async function loadTalents() {
    if (talents.length) return;
    try {
      const data = await apiCall(`${indexUrl}/talents`, "GET");
      talents = Array.isArray(data?.talents) ? data.talents : [];
    } catch (e) {
      talents = [];
    }
  }

  function showError(message) {
    if (!builderError) return;
    builderError.textContent = message || "";
    builderError.hidden = !message;
  }

  // Name and description match, because which one you'd search by depends on
  // the talent: "complete chore" is findable by name and "put something on a
  // list" by what the line under it says.
  function matchingTalents() {
    const q = (talentSearch?.value || "").trim().toLowerCase();
    if (!q) return talents;
    return talents.filter((t) => `${t.label} ${t.description || ""}`.toLowerCase().includes(q));
  }

  function paintTalents() {
    if (!talentList) return;
    const shown = matchingTalents();

    if (talentNone) {
      talentNone.hidden = shown.length > 0;
      talentNone.textContent = talents.length
        ? `No action matches "${(talentSearch?.value || "").trim()}".`
        : "Couldn't load the actions.";
    }

    talentList.innerHTML = shown.map((t) => `
      <li class="familiar-talent" data-talent-name="${escapeAttr(t.name)}">
        <button type="button" class="familiar-talent-pick" data-talent-pick>
          <span class="familiar-talent-label">${escapeHtml(t.label)}</span>
          ${t.description ? `<span class="familiar-talent-desc">${escapeHtml(t.description)}</span>` : ""}
        </button>
      </li>
    `).join("");
  }

  function paintArgs() {
    if (!talentArgs) return;

    // The picker hides while an action is being filled in. Picking a second one
    // halfway through would throw away what had been typed with nothing said.
    if (talentPick) talentPick.hidden = chosen != null;

    if (!chosen) {
      talentArgs.hidden = true;
      talentArgs.innerHTML = "";
      return;
    }

    const args  = chosen.args || [];
    const shown = args.filter((a) => !a.advanced).map(fieldFor).join("");
    const rest  = args.filter((a) => a.advanced);

    // Folded rather than dropped. Everything a talent takes is still reachable -
    // the repeating work/break rhythm, the stop condition - but a form opens on
    // the one or two decisions somebody actually came to make.
    const more = rest.length
      ? `<details class="familiar-arg-more">
           <summary>More options (${rest.length})</summary>
           ${rest.map(fieldFor).join("")}
         </details>`
      : "";

    talentArgs.hidden = false;
    talentArgs.innerHTML = `
      <h4 class="familiar-builder-heading">${escapeHtml(chosen.label)}</h4>
      ${chosen.description ? `<p class="familiar-arg-blurb">${escapeHtml(chosen.description)}</p>` : ""}
      ${shown || (more ? "" : `<p class="familiar-builder-none">Nothing to fill in.</p>`)}
      ${more}
      <div class="familiar-modal-actions">
        <button type="button" class="familiar-modal-btn" data-arg-back>Back</button>
        <button type="button" class="familiar-modal-btn familiar-modal-btn-primary" data-arg-add>Add step</button>
      </div>
    `;
    paintReadbacks();
    talentArgs.querySelector(".familiar-modal-input")?.focus();
  }

  // The elements the fields were drawn into, handed to readPayload so it can
  // stay free of the DOM.
  function fieldValue(arg) {
    const el = talentArgs.querySelector(`[data-arg-key="${arg.key}"]`);
    return el && { value: el.value, checked: el.checked };
  }

  // "4m30" is four and a half minutes, which is only obvious once something
  // says so - and a length nothing can read has to say that while it is still
  // being typed rather than on the way out.
  function paintReadbacks() {
    talentArgs?.querySelectorAll('[data-arg-type="duration"]').forEach((el) => {
      const line = talentArgs.querySelector(`[data-arg-read="${el.dataset.argKey}"]`);
      if (!line) return;

      const said = durationRead(el.value);
      line.textContent = said;
      line.dataset.unreadable = said.startsWith("Can't") ? "true" : "false";
    });
  }

  talentArgs?.addEventListener("input", (e) => {
    if (e.target.dataset?.argType === "duration") paintReadbacks();
  });

  function paintDraft() {
    // Nothing to draft when appending: the step lands on save, and the ritual's
    // own steps are on the row behind this dialog.
    if (builderMade) builderMade.hidden = appendTo != null;
    if (builderNone) builderNone.hidden = draft.length > 0;
    if (!builderSteps) return;

    builderSteps.innerHTML = draft.map((step, i) => `
      <li class="familiar-step" data-draft-index="${i}">
        <span class="familiar-step-phrase">${escapeHtml(stepPhrase(step))}</span>
        <button type="button" class="familiar-step-remove" data-draft-remove aria-label="Remove step">×</button>
      </li>
    `).join("");
  }

  function closeBuilder() {
    draft = [];
    appendTo = null;
    chosen = null;
    showError("");
    paintDraft();
    paintArgs();
    if (!builder) return;
    if (typeof builder.close === "function") builder.close();
    else builder.removeAttribute("open");
  }

  async function openBuilder(ritual) {
    if (!builder) return;
    if (picker) picker.hidden = true;

    appendTo = ritual ? ritual.id : null;
    draft = [];
    chosen = null;
    showError("");

    // Appending has nothing to name and nothing to hold back: the step lands
    // the moment it's filled in, so a Save button would be a second press that
    // does nothing.
    if (builderTitle) builderTitle.textContent = ritual ? `Add a step to "${ritual.name}"` : "New ritual";
    if (builderAbout) builderAbout.hidden = appendTo != null;
    if (builderSave) builderSave.hidden = appendTo != null;
    if (builderName) builderName.value = "";
    if (builderDesc) builderDesc.value = "";
    if (talentSearch) talentSearch.value = "";
    paintDraft();
    paintArgs();

    if (typeof builder.showModal === "function") builder.showModal();
    else builder.setAttribute("open", "");

    await loadTalents();
    paintTalents();
    (appendTo == null ? builderName : talentSearch)?.focus();
  }

  // In append mode this is the whole transaction: the existing steps by index,
  // plus the new one, which is the shape #steps takes anyway.
  async function appendStep(step) {
    const ritual = rituals.find((r) => r.id === appendTo);
    if (!ritual) return closeBuilder();

    const steps = (ritual.step_rows || []).map((s) => ({ index: s.index, count: s.count }));
    steps.push(step);

    try {
      const updated = await apiCall(`${indexUrl}/${ritual.id}/steps`, "PATCH", { steps });
      const i = rituals.findIndex((r) => r.id === ritual.id);
      if (i >= 0 && updated) rituals[i] = updated;
      closeBuilder();
      render();
    } catch (e) {
      showError(e.detail || "Couldn't add that step.");
    }
    return undefined;
  }

  function addStep() {
    if (!chosen) return undefined;

    const { payload, missing } = readPayload(chosen.args, fieldValue);
    if (missing.length) return showError(`Still needs ${missing.join(", ")}.`);

    const step = { talent_name: chosen.name, payload };
    showError("");
    if (appendTo != null) return appendStep(step);

    draft.push(step);
    chosen = null;
    paintDraft();
    paintArgs();
    if (talentSearch) talentSearch.value = "";
    paintTalents();
    talentSearch?.focus();
    return undefined;
  }

  async function saveDraft() {
    const name = (builderName?.value || "").trim();
    if (!name) {
      showError("Give it a name first.");
      builderName?.focus();
      return;
    }
    if (!draft.length) {
      showError("Add at least one step.");
      return;
    }

    try {
      await apiCall(indexUrl, "POST", {
        name,
        description: (builderDesc?.value || "").trim(),
        steps: draft,
      });
      closeBuilder();
      await refresh();
    } catch (e) {
      showError(e.detail || "Couldn't save that one.");
    }
  }

  newBtn?.addEventListener("click", () => openBuilder(null));
  builderSave?.addEventListener("click", saveDraft);
  builderCancel?.addEventListener("click", closeBuilder);
  talentSearch?.addEventListener("input", paintTalents);

  // Enter does the nearest sensible thing instead of submitting the dialog
  // closed: finish the action being filled in, or save what's there.
  builderForm?.addEventListener("submit", (e) => {
    e.preventDefault();
    if (chosen) addStep();
    else if (appendTo == null) saveDraft();
  });

  // Esc and the backdrop close a <dialog> without going through Cancel, and a
  // half-built draft left in lore would reappear the next time it opened.
  builder?.addEventListener("close", () => {
    draft = [];
    appendTo = null;
    chosen = null;
    showError("");
  });

  talentList?.addEventListener("click", (e) => {
    const row = e.target.closest?.("[data-talent-name]");
    if (!row || !e.target.closest("[data-talent-pick]")) return;
    chosen = talents.find((t) => t.name === row.dataset.talentName) || null;
    showError("");
    paintArgs();
  });

  talentArgs?.addEventListener("click", (e) => {
    if (e.target.closest("[data-arg-add]")) {
      addStep();
      return;
    }
    if (e.target.closest("[data-arg-back]")) {
      chosen = null;
      showError("");
      paintArgs();
      talentSearch?.focus();
    }
  });

  builderSteps?.addEventListener("click", (e) => {
    const row = e.target.closest?.("[data-draft-index]");
    if (!row || !e.target.closest("[data-draft-remove]")) return;
    draft.splice(Number(row.dataset.draftIndex), 1);
    paintDraft();
  });

  list.addEventListener("click", async (e) => {
    const ritual = ritualFor(e.target);
    if (!ritual) return;

    if (e.target.closest("[data-ritual-add-step]")) {
      openBuilder(ritual);
      return;
    }

    const step = e.target.closest?.("[data-step-index]");
    if (step) {
      const ol = step.closest("[data-ritual-steps]");
      if (e.target.closest("[data-step-remove]")) {
        step.remove();
        saveSteps(ritual, ol);
        return;
      }
      const less = e.target.closest("[data-step-less]");
      const more = e.target.closest("[data-step-more]");
      if (less || more) {
        const now = Number(step.dataset.stepCount) || 1;
        step.dataset.stepCount = Math.min(20, Math.max(1, now + (more ? 1 : -1)));
        saveSteps(ritual, ol);
        return;
      }
    }

    if (e.target.closest("[data-ritual-pin]")) {
      const ids = pinnedIds();
      reorder(ritual.position == null ? ids.concat(ritual.id) : ids.filter((id) => id !== ritual.id));
      return;
    }
    if (e.target.closest("[data-ritual-toggle]")) {
      patch(ritual, { enabled: !ritual.enabled });
      return;
    }
    if (e.target.closest("[data-ritual-rename]")) {
      const name = window.prompt("Rename ritual", ritual.name);
      if (name && name.trim() && name.trim() !== ritual.name) patch(ritual, { name: name.trim() });
      return;
    }
    if (e.target.closest("[data-ritual-group]")) {
      // Which chore hearths this ritual shows on, as a tap-to-fire circle.
      // Comma-separated; blank removes all. A group named the same as a chore
      // tag puts the two on one hearth; a name nothing else uses makes a
      // ritual-only one.
      const current = (ritual.tags || []).join(", ");
      const next = window.prompt(
        "Hearth groups — the chore hearths this ritual appears on, comma-separated (blank to remove):",
        current,
      );
      if (next === null) return;
      if (next.trim() !== current) patch(ritual, { tags_csv: next });
      return;
    }
    if (e.target.closest("[data-ritual-remove]")) {
      if (!(await confirmDialog(`Delete "${ritual.name}"?`, { ok: "Delete", danger: true }))) return;
      try {
        await apiCall(`${indexUrl}/${ritual.id}`, "DELETE");
        rituals = rituals.filter((r) => r.id !== ritual.id);
        render();
      } catch (err) {}
    }
  });

  return { refresh };
}

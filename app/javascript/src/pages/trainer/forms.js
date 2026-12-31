// The trainer's modals share one way of reading a form: `[data-pills]` groups
// hold one choice, `[data-chips]` groups any number, and `data-show-for` /
// `data-hide-for="group:value"` show a node only while a pill group says so.

import { parseVideo } from "./video";

export function formControls(form) {
  const field = name => form.querySelector(`[data-field="${name}"]`);

  function syncShowFor() {
    form.querySelectorAll("[data-show-for]").forEach(node => {
      const [name, value] = node.dataset.showFor.split(":");
      node.classList.toggle("hidden", getPills(name) !== value);
    });
    form.querySelectorAll("[data-hide-for]").forEach(node => {
      const [name, value] = node.dataset.hideFor.split(":");
      node.classList.toggle("hidden", getPills(name) === value);
    });
  }

  function setPills(name, value) {
    form.querySelectorAll(`[data-pills="${name}"] .pill`).forEach(p => {
      p.classList.toggle("active", p.dataset.value === String(value));
    });
    syncShowFor();
  }

  function getPills(name) {
    return form.querySelector(`[data-pills="${name}"] .pill.active`)?.dataset.value || "";
  }

  function setChips(name, values) {
    form.querySelectorAll(`[data-chips="${name}"] .pill`).forEach(p => {
      p.classList.toggle("active", values.includes(parseInt(p.dataset.value, 10)));
    });
  }

  function getChips(name) {
    const active = form.querySelectorAll(`[data-chips="${name}"] .pill.active`);
    return Array.from(active).map(p => parseInt(p.dataset.value, 10));
  }

  form.addEventListener("click", e => {
    const pill = e.target.closest(".pill");
    if (!pill) return;
    const pills = pill.closest("[data-pills]");
    if (pills) setPills(pills.dataset.pills, pill.dataset.value);
    else if (pill.closest("[data-chips]")) pill.classList.toggle("active");
  });

  return { field, setPills, getPills, setChips, getChips, syncShowFor };
}

// A video link's field, with a word beside its label for what was pasted.
export function bindVideo(field, state) {
  const sync = () => {
    const parsed = parseVideo(field.value);
    state.textContent = parsed ? ({ embed: `${parsed.site} ✓`, file: "Video file ✓" }[parsed.kind] || "Opens in a new tab") : "";
    if (!parsed && field.value.trim()) state.textContent = "Not a link";
  };
  field.addEventListener("input", sync);
  return {
    set: value => { field.value = value || ""; sync(); },
    // Null when what's typed isn't a link at all.
    get: () => {
      const text = field.value.trim();
      return !text || parseVideo(text) ? text : null;
    },
  };
}

// A backdrop click or any [data-action="cancel"] closes the modal.
export function wireDismiss(modal, onClose) {
  modal.addEventListener("click", e => {
    if (e.target === modal || e.target.closest('[data-action="cancel"]')) onClose();
  });
}

// null for blank, otherwise the number typed, or `fallback` for anything else.
export function numberField(input, fallback = null) {
  const raw = String(input?.value ?? "").trim();
  if (raw === "") return null;
  const n = parseFloat(raw);
  return Number.isFinite(n) ? n : fallback;
}

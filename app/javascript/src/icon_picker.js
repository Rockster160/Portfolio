// Shared icon picker — search across emoji, Tabler icons and the household's
// own uploads, pick one, get its reference back.
//
// The POOL has always been shared (`icon_pool.js`, mirrored in Ruby); what
// wasn't was the surface for choosing from it. The chores modal builds its own
// out of `_icon_picker.html.erb` + ~150 lines inside `_page_script.html.erb`,
// bound to `[data-icon-stack]` and `chore-icon-picked` events, which makes it
// unusable anywhere else. This mounts its own DOM and takes a callback, so any
// page can open it. Familiar's reactions are the first caller; the chores picker
// can move onto this later without either of them changing what a pick MEANS.
//
// A pick is one of the shapes IconPool produces:
//   * an emoji character     — "👍"
//   * a Tabler icon class    — "ti-flame"
//   * a household icon ref   — "hicon:12"
//   * a character face       — "/acnh/faces/brd09.png", only for a caller
//                              that stores icons rather than writing prose

import { IconPool } from "./icon_pool";

const MAX_TILES = 240;

let modal = null;
let onPick = null;
let withCharacters = false;

// Render an icon reference into a container, whichever of the three shapes it
// is. Shared so a reference always LOOKS the same wherever it's shown.
export function renderIconValue(container, value) {
  container.replaceChildren();
  const v = String(value == null ? "" : value);
  if (!v) return;

  if (v.startsWith("hicon:")) {
    // Resolved against the already-loaded custom pool. A deleted icon collapses
    // to empty rather than a broken image.
    const src = IconPool.customSrcById(v.slice("hicon:".length));
    if (!src) return;
    const img = document.createElement("img");
    img.className = "icon-img";
    img.src = src;
    img.alt = "";
    img.draggable = false;
    container.appendChild(img);
    return;
  }
  if (v.startsWith("ti-")) {
    const i = document.createElement("i");
    i.className = `ti ${v}`;
    i.setAttribute("aria-hidden", "true");
    container.appendChild(i);
    return;
  }
  // An uploaded or linked picture. A pick from the grid is never one of these
  // — they arrive by paste, drop or crop — but a field that STORES one has to
  // be able to show it back, and there should be one renderer, not two. A
  // character face is a picture this app serves itself.
  if (v.startsWith("data:image/") || v.startsWith("http://") || v.startsWith("https://") || v.startsWith("/acnh/")) {
    const img = document.createElement("img");
    img.className = "icon-img";
    img.src = v;
    img.alt = "";
    img.draggable = false;
    container.appendChild(img);
    return;
  }
  // Parsed through a detached <template> rather than assigned to innerHTML on
  // the live node, so pasted markup never executes on the way in.
  if (v.startsWith("<svg")) {
    const parser = document.createElement("template");
    parser.innerHTML = v;
    const root = parser.content.firstElementChild;
    if (root) container.appendChild(root);
    return;
  }
  container.textContent = v;
}


// Pull the pool NOW. Called once at page load rather than on first use: names
// resolve synchronously everywhere they're written, and a pool that arrives
// late leaves them rendered as bare words.
export function loadIconPool() {
  return IconPool.load();
}

// The household's uploads changed under us (someone added or deleted one).
// Whoever is showing icons re-renders; what a NAME points at can change.
export function onIconPoolChanged(fn) {
  IconPool.onCustomChanged(fn);
}

// What a written reference points at, or null when nothing does. Names go
// through the custom pool; ids and Tabler classes are already the answer.
function resolveRef(ref) {
  if (ref.startsWith("ti-")) return ref;
  if (ref.startsWith("hicon:")) {
    return IconPool.customSrcById(ref.slice("hicon:".length)) ? ref : null;
  }
  return IconPool.customRefByName(ref);
}

// Fill the `[hicon ...]` / `[ticon:...]` placeholders the markdown pass leaves
// behind. Markdown rendering is synchronous, so the pass emits an empty span
// carrying the reference and this puts the picture in. Matching on `:empty`
// makes it idempotent — a repaint refills only what's still blank.
//
// A reference that resolves to nothing falls back to the reference as TEXT.
// `[hicon Fae]` with no Fae should read as an odd word, not vanish.
export function hydrateInlineIcons(root) {
  const slots = root?.querySelectorAll?.("[data-icon-ref]:empty");
  if (!slots || slots.length === 0) return;

  slots.forEach((slot) => {
    const ref = slot.dataset.iconRef || "";
    const value = resolveRef(ref);
    if (value) renderIconValue(slot, value);
    else slot.textContent = ref;
  });
}

// Repaint every inline icon, blank or not — for when the pool itself changed
// (an upload, a delete) and what a name points at is no longer what it was.
export function repaintInlineIcons(root) {
  root?.querySelectorAll?.("[data-icon-ref]").forEach((slot) => {
    slot.replaceChildren();
  });
  hydrateInlineIcons(root);
}

function buildModal() {
  const el = document.createElement("dialog");
  el.className = "icon-pick-pop";
  el.innerHTML = `
    <div class="icon-pick-sheet" aria-label="Pick an icon" tabindex="-1" autofocus>
      <div class="icon-pick-head">
        <input type="search" class="icon-pick-search basic" data-pick-search
               placeholder="Search emoji or icons…" autocomplete="off"
               data-1p-ignore="true" data-lpignore="true">
        <button type="button" class="icon-pick-close" data-pick-close aria-label="Close">×</button>
      </div>
      <div class="icon-pick-grid" data-pick-grid></div>
      <div class="icon-pick-empty" data-pick-empty hidden>No matches.</div>
    </div>
  `;
  document.body.appendChild(el);

  const searchEl = el.querySelector("[data-pick-search]");
  const gridEl = el.querySelector("[data-pick-grid]");
  const emptyEl = el.querySelector("[data-pick-empty]");

  async function render() {
    const rows = await IconPool.search(searchEl.value, { limit: MAX_TILES, characters: withCharacters });
    // An empty query is a "show everything" view, not "no matches" — the empty
    // state is reserved for a query that scored zero.
    const hasQuery = (searchEl.value || "").trim().length > 0;
    emptyEl.hidden = !hasQuery || rows.length > 0;

    const frag = document.createDocumentFragment();
    rows.forEach((row) => {
      const value = row._kind === "custom" ? `hicon:${row._id}` : row.c;
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "icon-pick-tile";
      btn.dataset.pickValue = value;
      btn.title = row.n || value;
      renderIconValue(btn, value);
      frag.appendChild(btn);
    });
    gridEl.replaceChildren(frag);
  }

  let searchTimer = null;
  searchEl.addEventListener("input", () => {
    clearTimeout(searchTimer);
    searchTimer = setTimeout(render, 100);
  });

  gridEl.addEventListener("click", (e) => {
    const btn = e.target.closest("[data-pick-value]");
    if (!btn) return;
    const value = btn.dataset.pickValue;
    const cb = onPick;
    close();
    if (cb) cb(value);
  });

  el.querySelector("[data-pick-close]").addEventListener("click", close);
  // Only the backdrop itself — a click that started inside the sheet must not
  // dismiss it.
  el.addEventListener("click", (e) => {
    if (e.target === el) close();
  });
  // Escape closes a dialog by itself. The event arrives a beat later, so a
  // picker opened again in between keeps its callback.
  el.addEventListener("close", () => {
    if (!el.open) onPick = null;
  });

  el.__render = render;
  el.__search = searchEl;
  return el;
}

export function close() {
  if (!modal?.open) return;
  modal.close();
}

export function openIconPicker({ onPick: cb, query = "", characters = false } = {}) {
  if (!modal) modal = buildModal();
  onPick = cb || null;
  withCharacters = characters;
  modal.__search.value = query;
  if (!modal.open) modal.showModal();
  modal.__render();
  // Deliberately NOT focused on touch: focusing a search field throws the
  // keyboard up over the grid, and the whole point of the grid is to browse it.
  if (!window.matchMedia("(pointer: coarse)").matches) modal.__search.focus();
}

// Settings modal — four tabs: Quick / Saved / Pages / Share. Quick rows
// have a drag handle for reorder; "Move to Saved" lives on the timer
// edit modal as "Save as template" instead. Saved rows have a
// "Pin to row" button to promote to Quick.

import Sortable from "../../../arcana/Sortable.min.js";
import { defaultLabelForSeconds } from "./duration";
import { setupAppIcon } from "../../app_icon";

export function setupSettingsModal({ root, store, actions, getActivePage, openEdit }) {
  const dialog = root.querySelector("[data-timers-settings-modal]");
  if (!dialog) return { open: () => {} };

  const tabs = dialog.querySelectorAll("[data-timers-tab]");
  const panels = dialog.querySelectorAll("[data-timers-tab-panel]");
  const quickList = dialog.querySelector("[data-timers-quick-list]");
  const pagesList = dialog.querySelector("[data-timers-pages-list]");
  const shareEmpty = dialog.querySelector("[data-timers-share-empty]");
  const shareControls = dialog.querySelector("[data-timers-share-controls]");
  const shareList = dialog.querySelector("[data-timers-share-list]");
  const shareCreate = dialog.querySelector("[data-timers-share-create]");
  const shareMode = dialog.querySelector("[data-timers-share-mode]");
  const sharePageName = dialog.querySelector("[data-timers-share-page-name]");

  setupPageIcon(dialog.querySelector("[data-settings-app-icon]"), { actions, getActivePage });

  tabs.forEach((tab) => tab.addEventListener("click", () => activate(tab.dataset.timersTab)));
  dialog.querySelectorAll("[data-timers-modal-close]").forEach((b) => {
    b.addEventListener("click", () => dialog.close());
  });

  function activate(name) {
    tabs.forEach((t) => t.classList.toggle("active", t.dataset.timersTab === name));
    panels.forEach((p) => p.hidden = p.dataset.timersTabPanel !== name);
  }

  // -------- Quick buttons (global user defaults) ---------
  //
  // This tab manages the user's GLOBAL quick buttons — the defaults
  // that show on Home and seed every new page. Per-page quick buttons
  // are managed from the bookmark/library modal's Quick tab instead;
  // this list is intentionally scoped to `!timer_page_id` regardless
  // of which page the modal was opened on.

  let quickSortable = null;

  function quickLabel(qb) {
    return qb.label || (qb.duration_seconds ? defaultLabelForSeconds(qb.duration_seconds) : "Quick button");
  }

  function quickTag(qb) {
    const kind = qb.template?.kind || "countdown";
    const k = kind.charAt(0).toUpperCase() + kind.slice(1);
    if (kind === "countdown" && qb.duration_seconds) return `${k} · ${defaultLabelForSeconds(qb.duration_seconds)}`;
    return k;
  }

  function quickRow(qb, { showHandle, pinToggleLabel }) {
    const row = document.createElement("div");
    row.className = showHandle ? "tmpl-row sortable" : "tmpl-row";
    row.dataset.quickId = qb.id;
    const handle = showHandle ? '<span class="row-handle" aria-hidden="true">⠿</span>' : '';
    const pinBtn = pinToggleLabel
      ? `<button type="button" data-action="pin-toggle">${pinToggleLabel}</button>`
      : "";
    row.innerHTML = `
      ${handle}
      <div class="row-body">
        <div class="label">${escapeHtml(quickLabel(qb))}</div>
        <div class="row-tag">${escapeHtml(quickTag(qb))}</div>
      </div>
      <div class="row-actions">
        ${pinBtn}
        <button type="button" data-action="edit">Edit</button>
        <button type="button" data-action="delete" class="danger">Delete</button>
      </div>
    `;
    row.querySelector('[data-action="edit"]').addEventListener("click", () => editQuick(qb));
    row.querySelector('[data-action="delete"]').addEventListener("click", async () => {
      if (!confirm(`Delete "${quickLabel(qb)}"?`)) return;
      await actions.destroyQuick(qb.id);
      renderQuickList();
    });
    row.querySelector('[data-action="pin-toggle"]')?.addEventListener("click", async () => {
      await actions.updateQuick(qb.id, { pinned: !qb.pinned });
      renderQuickList();
    });
    return row;
  }

  function renderQuickList() {
    quickList.innerHTML = "";
    const items = Array.from(store.quickButtons.values())
      .filter((qb) => qb.pinned === true && !qb.timer_page_id)
      .sort((a, b) => (a.sort_order || 0) - (b.sort_order || 0));

    if (items.length === 0) {
      const empty = document.createElement("div");
      empty.className = "timers-settings-empty";
      empty.textContent = "No quick buttons yet. Tap \"+ New quick button\" to add one.";
      quickList.appendChild(empty);
    }

    items.forEach((qb) => quickList.appendChild(quickRow(qb, { showHandle: true, pinToggleLabel: null })));

    quickSortable?.destroy();
    quickSortable = Sortable.create(quickList, {
      animation: 150,
      draggable: ".sortable",
      handle: ".row-handle",
      ghostClass: "row-ghost",
      forceFallback: true,
      fallbackOnBody: true,
      fallbackTolerance: 0,
      onEnd: async () => {
        const ids = Array.from(quickList.querySelectorAll(".sortable"))
          .map((el) => parseInt(el.dataset.quickId, 10))
          .filter(Boolean);
        ids.forEach((id, i) => {
          const q = store.quickButtons.get(id);
          if (q) store.upsertQuick({ ...q, sort_order: i });
        });
        await actions.reorderQuick(ids);
      },
    });
  }

  function editQuick(qb) {
    openEdit({
      quick: {
        id: qb.id,
        label: qb.label,
        pinned: qb.pinned,
        duration_seconds: qb.duration_seconds,
        template: qb.template || {},
        onSave: async (payload) => {
          const res = await actions.updateQuick(qb.id, payload);
          if (res?.__error) { alert(`Couldn't save: ${res.__error}`); return; }
          renderQuickList();
        },
      },
    });
  }

  dialog.querySelector("[data-timers-add-quick]")?.addEventListener("click", openAddQuick);

  function openAddQuick() {
    openEdit({
      quick: {
        id: null,
        label: null,
        pinned: true,
        duration_seconds: 300,
        template: {},
        onSave: async (payload) => {
          const sort = (Array.from(store.quickButtons.values()).reduce((m, q) => Math.max(m, q.sort_order || 0), -1)) + 1;
          // Settings cog → global user defaults. Always pinned:true,
          // never tied to a page. (Per-page quick buttons live in the
          // library/bookmark modal's Quick tab.)
          const res = await actions.createQuick({
            ...payload,
            sort_order:    sort,
            pinned:        true,
            timer_page_id: null,
          });
          if (res?.__error) { alert(`Couldn't save: ${res.__error}`); return; }
          renderQuickList();
        },
      },
    });
  }

  // -------- Pages ---------

  function renderPagesList() {
    pagesList.innerHTML = "";
    const items = Array.from(store.pages.values())
      .sort((a, b) => (a.sort_order || 0) - (b.sort_order || 0));

    if (items.length === 0) {
      const empty = document.createElement("div");
      empty.className = "timers-settings-empty";
      empty.textContent = "No pages yet. Pages group timers into a separate view.";
      pagesList.appendChild(empty);
      return;
    }
    items.forEach((p) => {
      const row = document.createElement("div");
      row.className = "tmpl-row";
      row.innerHTML = `
        <span></span>
        <a class="row-body row-link" href="/timers/page/${encodeURIComponent(p.slug)}">
          <div class="label">${escapeHtml(p.name || p.slug)}</div>
          <div class="row-tag">/${escapeHtml(p.slug)}</div>
        </a>
        <div class="row-actions">
          <button type="button" data-action="rename">Rename</button>
          <button type="button" data-action="delete" class="danger">Delete</button>
        </div>
      `;
      row.querySelector('[data-action="rename"]').addEventListener("click", async () => {
        const name = prompt("Page name", p.name || "");
        if (name === null) return;
        await actions.updatePage(p.id, { name });
        renderPagesList();
      });
      row.querySelector('[data-action="delete"]').addEventListener("click", async () => {
        if (!confirm(`Delete page "${p.name || p.slug}"? Its timers are deleted too.`)) return;
        await actions.destroyPage(p.id);
        renderPagesList();
        renderShareSection();
      });
      pagesList.appendChild(row);
    });
  }

  dialog.querySelector("[data-timers-add-page]")?.addEventListener("click", async (e) => {
    const button = e.currentTarget;
    const input = dialog.querySelector("[data-timers-new-page-name]");
    const name = input.value.trim();
    if (!name || button.disabled) return;
    const slug = name.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "") || `page-${Date.now()}`;
    // Held disabled while the request is out, so a second tap can't send a
    // second page with the same slug.
    button.disabled = true;
    const res = await actions.createPage({ name, slug });
    button.disabled = false;
    if (!res?.id) {
      alert(res?.__error ? `Couldn't add the page: ${res.__error}` : "Couldn't add the page.");
      return;
    }
    input.value = "";
    renderPagesList();
  });

  // -------- Share ---------

  function renderShareSection() {
    const page = getActivePage();
    if (!page) {
      shareEmpty.hidden = false;
      shareControls.hidden = true;
      return;
    }
    shareEmpty.hidden = true;
    shareControls.hidden = false;
    sharePageName.textContent = page.name || page.slug;

    shareList.innerHTML = "";
    const tokens = (store.activeShareTokens || []).filter((s) => s.timer_page_id === page.id);
    if (tokens.length === 0) {
      const empty = document.createElement("div");
      empty.className = "timers-settings-empty";
      empty.textContent = "No active share links for this page.";
      shareList.appendChild(empty);
    }
    tokens.forEach((t) => {
      const row = document.createElement("div");
      row.className = "tmpl-row";
      const url = `${location.origin}/t/${t.token}`;
      row.innerHTML = `
        <span></span>
        <div class="row-body">
          <div class="label">${t.access_mode === "view_only" ? "View only" : "Interactive"}</div>
          <div class="row-tag"><code>${escapeHtml(url)}</code></div>
        </div>
        <div class="row-actions">
          <button type="button" data-action="copy">Copy</button>
          <button type="button" data-action="revoke" class="danger">Revoke</button>
        </div>
      `;
      row.querySelector('[data-action="copy"]').addEventListener("click", () => {
        navigator.clipboard?.writeText(url);
      });
      row.querySelector('[data-action="revoke"]').addEventListener("click", async () => {
        if (!confirm("Revoke this share link? Anyone using it will lose access immediately.")) return;
        await actions.destroyShare(t.id);
        store.activeShareTokens = (store.activeShareTokens || []).filter((s) => s.id !== t.id);
        renderShareSection();
      });
      shareList.appendChild(row);
    });
  }

  shareCreate?.addEventListener("click", async () => {
    const page = getActivePage();
    if (!page) return;
    const res = await actions.createShare({
      timer_page_id: page.id,
      access_mode: shareMode.value,
    });
    if (res?.id) {
      store.activeShareTokens = (store.activeShareTokens || []).concat([{
        id: res.id, token: res.token, timer_id: null, timer_page_id: page.id,
        access_mode: res.access_mode, url: res.url,
      }]);
      renderShareSection();
    }
  });

  function escapeHtml(s) {
    return String(s).replace(/[&<>"']/g, (c) => (
      { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]
    ));
  }

  return {
    open(tab) {
      renderQuickList();
      renderPagesList();
      renderShareSection();
      activate(tab || "quick");
      dialog.showModal();
    },
  };
}

// The open page's home-screen icon, saved as soon as it changes, like the
// rest of Settings. Saves run one after another, so a quick pick-then-colour
// lands in the order it was made.
function setupPageIcon(row, { actions, getActivePage }) {
  if (!row) return;

  let queue = Promise.resolve();
  const appIcon = setupAppIcon(row, { onChange: () => { queue = queue.then(save); } });
  appIcon.reset();

  async function save() {
    const page = getActivePage();
    if (!page || !appIcon.changed()) return;

    const payload = await appIcon.payload();
    if (!payload) { window.alert("Couldn't draw that icon. Pick another, or clear it."); return; }

    const res = await actions.updatePage(page.id, {
      icon:          payload.icon,
      icon_color:    payload.icon_color,
      icon_data_url: payload.icon_png,
    });
    if (res) appIcon.saved(res);
  }
}

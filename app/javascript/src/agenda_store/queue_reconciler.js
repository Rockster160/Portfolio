// Wires the mutation queue's drain results back into the AgendaStore.
// Mirrors the Chores pattern: when a queued op resolves (success or
// 409), the canonical row in the response gets upserted, which lets
// upsertItem's `client_mutation_id` reconciliation swap any optimistic
// `temp:` row for the server's real id. Subscribers re-render via the
// store notify, and the in-place patcher in `agenda_item_renderer.js`
// keeps the DOM identity intact across the swap.

(function () {
  if (typeof window === "undefined") return;
  if (!window.AgendaStore || !window.AgendaMutationQueue) return;

  // Nothing the server sends replaces an item that still has a change on its way there: that
  // change's own answer does.
  window.AgendaStore.setPendingCheck((id) => window.AgendaMutationQueue.hasPendingFor(id));

  // A saved event as it stands here, with later changes to it still waiting: it takes on its real
  // id and keeps what those changes put on it.
  function adoptId(tempId, saved) {
    const drawn = window.AgendaStore.getItem(tempId);
    window.AgendaStore.removeItem(tempId);
    if (!drawn) return;
    const id = String(saved.id);
    window.AgendaStore.patchItem(Object.assign({}, saved, drawn, {
      id,
      updated_at:         saved.updated_at,
      presentation_attrs: Object.assign({}, saved.presentation_attrs, drawn.presentation_attrs, {
        "item-id":  id,
        "item-url": saved.presentation_attrs["item-url"] || `/agenda_items/${id}`,
      }),
    }));
  }

  function putBack(op) {
    const id = String(op.target_id);
    if (id.startsWith("p-")) {
      window.AgendaStore.removeItem(id);
      return;
    }
    const drawn = window.AgendaStore.getItem(id);
    if (!drawn) return;
    const before = op.revert.item;
    // It may have been saved, and got its real id, since.
    const attrs = drawn.presentation_attrs || {};
    window.AgendaStore.patchItem(Object.assign({}, before, {
      id,
      presentation_attrs: Object.assign({}, before.presentation_attrs, {
        "item-id":  id,
        "item-url": attrs["item-url"],
      }),
    }));
  }

  window.AgendaMutationQueue.setReconcileHook((op, payload, ctx) => {
    // A create the server refused exists only on this screen. Left there it
    // reads as saved here and is missing everywhere else, so it comes off,
    // and the dropped banner says something didn't save.
    if (ctx && ctx.refused) {
      if (op.kind === "create" && op.target_id) window.AgendaStore.removeItem(op.target_id);
      if (op.kind === "create-schedule" && op.target_id) window.AgendaStore.removeSchedule(op.target_id);
      // An answer, an invite or a reminder that didn't take goes back to how it was.
      if (op.revert?.item) putBack(op);
      if (op.revert?.preferences) window.AgendaStore.setPreferences(op.revert.preferences);
      window.AgendaSync?.scheduleDelta?.();
      return;
    }
    if (!payload) return;
    if (op.kind === "create-schedule") {
      if (op.target_id && payload.id) window.AgendaStore.adoptSchedule(op.target_id, payload.id);
      return;
    }
    if (op.kind === "preferences") {
      if (!window.AgendaMutationQueue.hasPendingFor(op.target_id)) window.AgendaStore.setPreferences(payload);
      return;
    }
    if (payload.preferences) window.AgendaStore.setPreferences(payload.preferences);

    // Most mutation endpoints return the canonical AgendaItem JSON
    // (sometimes nested under `current` for 409 Conflict). Detect both.
    const itemPayload = payload.current && typeof payload.current === "object"
      ? payload.current
      : payload;

    // Heuristic: the agenda-item shape carries `presentation_attrs` and
    // an `id`. Anything else (preference broadcasts, RSVP-only ack)
    // skips the upsert and lets the next delta sync handle it.
    if (itemPayload && itemPayload.id && itemPayload.presentation_attrs) {
      const moreWaiting = window.AgendaMutationQueue.hasPendingFor(itemPayload.id);
      if (!moreWaiting) {
        // One date of a repeating event gets a row of its own on its first change.
        if (String(op.target_id || "").startsWith("p-") && String(op.target_id) !== String(itemPayload.id)) {
          window.AgendaStore.removeItem(op.target_id);
        }
        window.AgendaStore.upsertItem(itemPayload, { answer: true });
      } else if (op.target_id && String(op.target_id) !== String(itemPayload.id)) {
        adoptId(op.target_id, itemPayload);
      }
    }

    // Deleting the event itself, that is: taking back an invite is a DELETE too.
    if (op.kind === "destroy" && op.target_id) {
      window.AgendaStore.removeItem(op.target_id);
    }

    // Clear pending UI markers on the row now that the server has
    // confirmed the mutation. `.is-pending` / `.is-pending-delete` get
    // stamped in agenda.js at submit time and are intentionally NOT
    // stripped by `patchClasses` on every store-render (otherwise the
    // optimistic patch would clear them before the request even goes
    // out). The submitted op's target_id matches either the new server
    // id or the temp:* id; in the swap-on-confirm case the temp id node
    // may have been retitled in place by `upsertItem`'s reconciliation
    // so we look for BOTH ids defensively.
    clearPendingMarkers(op, itemPayload);

    if (ctx && ctx.conflict) {
      // 409 already had its canonical row upserted above; nothing extra
      // to do here. The dropped-banner path is triggered by 4xx in the
      // queue's flush loop — 409 bypasses that because we accepted the
      // server's view.
    }
  });

  function clearPendingMarkers(op, itemPayload) {
    const ids = new Set();
    if (op && op.target_id) ids.add(String(op.target_id));
    if (itemPayload && itemPayload.id) ids.add(String(itemPayload.id));
    ids.forEach((id) => {
      const sel = `[data-item-id="${cssEscape(id)}"]`;
      document.querySelectorAll(sel).forEach((el) => {
        el.classList.remove("is-pending");
        el.classList.remove("is-pending-delete");
      });
    });
  }

  function cssEscape(str) {
    return (window.CSS && window.CSS.escape) ? window.CSS.escape(str) : String(str).replace(/"/g, '\\"');
  }
})();

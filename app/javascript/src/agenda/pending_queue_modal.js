// Inspector + manual-control surface for the offline mutation queue.
// The `.agenda-pending-badge` in every agenda view header opens this
// modal on click; the modal lists every queued op with a delete button
// per row so the user can drop changes they don't actually want to send.
//
// Subscribes to AgendaMutationQueue so the list rebuilds whenever the
// queue changes (drain, enqueue, cross-tab storage event).
//
// Per the never-block-user rule: this modal is OPT-IN — the badge is a
// subtle icon-only count, the user opens this only when they want to
// see what's pending.

(function () {
  if (typeof window === "undefined") return;

  // Why nothing is being sent, when something is in the way of all of it.
  const WHY = {
    offline:    "Offline",
    signed_out: "Signed out",
    trouble:    "The server is having trouble. Trying again.",
  };
  function why() {
    const words = WHY[window.AgendaMutationQueue.waitingFor()] || "";
    const memory = window.AgendaMutationQueue.inMemory() ? "Storage is full. Keep this open until it saves." : "";
    return [words, memory].filter(Boolean).join(" · ");
  }
  window.AgendaPendingWords = { why };

  document.addEventListener("DOMContentLoaded", () => {
    // The app signs in on a page of its own.
    document.querySelector(".agenda-signed-out a")?.addEventListener("click", (e) => {
      if (!window.FamiliarApp?.native()) return;
      e.preventDefault();
      window.FamiliarApp.call("signOut");
    });

    const modal = document.getElementById("agenda-pending-queue");
    if (!modal) return;
    if (!window.AgendaMutationQueue) return;

    // Open on badge click — there's one .agenda-pending-badge per page;
    // it's in the header partial included by every agenda shell.
    document.querySelectorAll(".agenda-pending-badge").forEach((badge) => {
      badge.style.cursor = "pointer";
      badge.setAttribute("role", "button");
      badge.setAttribute("aria-haspopup", "dialog");
      badge.setAttribute("aria-controls", "agenda-pending-queue");
      badge.setAttribute("tabindex", "0");
      const open = (e) => {
        e.preventDefault();
        e.stopPropagation();
        renderList(modal);
        if (typeof window.showModal === "function") window.showModal("#agenda-pending-queue");
      };
      badge.addEventListener("click", open);
      badge.addEventListener("keydown", (e) => {
        if (e.key === "Enter" || e.key === " ") open(e);
      });
    });

    // Live-update list while the modal is open (e.g. another tab drains).
    window.AgendaMutationQueue.subscribe(() => {
      if (modal.classList.contains("hidden")) return;
      renderList(modal);
    });

    // "Retry now" — manual nudge to the drain. Useful when the user
    // just came back online and doesn't want to wait for the next event.
    modal.querySelector("[data-pending-retry]")?.addEventListener("click", () => {
      window.AgendaMutationQueue.flush();
    });

    modal.querySelector("[data-pending-list]")?.addEventListener("click", (e) => {
      const btn = e.target.closest("[data-drop-mid]");
      if (!btn) return;
      window.AgendaMutationQueue.drop(btn.dataset.dropMid);
      renderList(modal);
    });
  });

  function renderList(modal) {
    const list = modal.querySelector("[data-pending-list]");
    const empty = modal.querySelector("[data-pending-empty]");
    const retry = modal.querySelector("[data-pending-retry]");
    if (!list) return;

    const ops = window.AgendaMutationQueue.loadQueue();
    list.innerHTML = "";
    const reason = modal.querySelector("[data-pending-why]");
    if (reason) {
      reason.textContent = ops.length ? why() : "";
      reason.hidden = !reason.textContent;
    }

    if (ops.length === 0) {
      if (empty) empty.hidden = false;
      if (retry) retry.hidden = true;
      return;
    }
    if (empty) empty.hidden = true;
    if (retry) retry.hidden = false;

    ops.forEach((op) => {
      const li = document.createElement("li");
      li.className = "agenda-pending-modal-item";

      const meta = document.createElement("div");
      meta.className = "agenda-pending-modal-meta";
      const label = document.createElement("span");
      label.className = "agenda-pending-modal-kind";
      label.textContent = describe(op);
      meta.appendChild(label);
      const sub = document.createElement("span");
      sub.className = "agenda-pending-modal-when";
      sub.textContent = [relativeTime(op.queued_at), trouble(op)].filter(Boolean).join(" · ");
      meta.appendChild(sub);
      li.appendChild(meta);

      const drop = document.createElement("button");
      drop.type = "button";
      drop.className = "agenda-pending-modal-drop af-btn af-btn-secondary";
      drop.setAttribute("data-drop-mid", op.client_mutation_id);
      drop.setAttribute("aria-label", "Don't save this change");
      drop.textContent = "Discard";
      li.appendChild(drop);

      list.appendChild(li);
    });
  }

  // What the server said about a change it keeps failing on.
  function trouble(op) {
    if (!op.trouble) return "";
    return op.trouble.error || `Server error ${op.trouble.status}`;
  }

  // Surface a friendly label for the op so the user knows what they're
  // looking at without having to read the raw URL/method.
  const LABELS = {
    "create":          "Add",
    "create-schedule": "Add repeating",
    "update":          "Edit",
    "destroy":         "Delete",
    "complete":        "Mark done",
    "uncomplete":      "Mark not done",
    "restore":         "Put back in the series",
    "invite":          "Invite",
    "uninvite":        "Uninvite",
    "rsvp":            "Answer",
    "tentative":       "Mark tentative",
    "finalize":        "Finalize",
    "reminder":        "Reminder",
    "guest":           "Guest list",
    "preferences":     "Settings",
  };
  function describe(op) {
    const label = LABELS[(op.kind || "").toLowerCase()];
    if (!label) return itemName(op) || "Change";
    return [label, itemName(op)].filter(Boolean).join(": ");
  }

  function itemName(op) {
    const item = op.target_id && window.AgendaStore?.findItem?.(op.target_id);
    return op.body?.agenda_item?.name || op.body?.agenda_schedule?.name || op.name || item?.name || "";
  }

  function relativeTime(iso) {
    if (!iso) return "";
    const then = new Date(iso).getTime();
    if (!then) return "";
    const diffMs = Date.now() - then;
    const secs = Math.round(diffMs / 1000);
    if (secs < 60) return "Just now";
    const mins = Math.round(secs / 60);
    if (mins < 60) return `${mins}m ago`;
    const hrs = Math.round(mins / 60);
    if (hrs < 24) return `${hrs}h ago`;
    return `${Math.round(hrs / 24)}d ago`;
  }
})();

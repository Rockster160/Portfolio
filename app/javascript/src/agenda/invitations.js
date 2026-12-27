// Events they've been asked to: the button in the toolbar with a count of the
// ones waiting on their answer, and the list it opens, where each can be
// answered or opened. The ones they said no to are kept here too, since they
// show nowhere else.

(function () {
  if (typeof window === "undefined") return;

  const ANSWERS = [["accepted", "Going"], ["tentative", "Maybe"], ["declined", "Can't go"]];

  function when(item) {
    const start = new Date(Number(item.start_at) * 1000);
    const day = start.toLocaleDateString(undefined, { weekday: "short", month: "short", day: "numeric" });
    if (item.all_day) return `${day} · All day`;
    return `${day} · ${start.toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" })}`;
  }

  function asker(item) {
    const organizer = item.organizer || {};
    return organizer.display_name || organizer.email || "";
  }

  function row(item) {
    const li = document.createElement("li");
    li.className = "agenda-invitation";
    li.style.setProperty("--agenda-color", item.presentation_attrs?.["agenda-color"] || item.color || "");

    const open = document.createElement("button");
    open.type = "button";
    open.className = "agenda-invitation-open";
    const name = document.createElement("span");
    name.className = "agenda-invitation-name";
    name.textContent = item.name || "";
    const detail = document.createElement("span");
    detail.className = "agenda-invitation-when";
    detail.textContent = [when(item), asker(item)].filter(Boolean).join(" · ");
    open.append(name, detail);
    open.addEventListener("click", (event) => {
      event.stopPropagation();
      window.hideModal("#agenda-invitations");
      window.__openAgendaItem(item);
    });

    const answers = document.createElement("div");
    answers.className = "agenda-invitation-answers";
    ANSWERS.filter(([status]) => status !== item.self_response).forEach(([status, label]) => {
      const button = document.createElement("button");
      button.type = "button";
      button.className = `af-btn rsvp-btn rsvp-${status}`;
      button.textContent = label;
      button.addEventListener("click", (event) => {
        event.stopPropagation();
        window.AgendaActions.respond(item.id, status);
      });
      answers.append(button);
    });
    li.append(open, answers);
    return li;
  }

  function draw() {
    const invitations = window.AgendaStore.invitations();
    const waiting = invitations.waiting.length;
    const total = waiting + invitations.declined.length;
    document.querySelectorAll("[data-invitations-open]").forEach((button) => {
      button.classList.toggle("hidden", total === 0);
    });
    document.querySelectorAll("[data-invitations-badge]").forEach((badge) => {
      badge.textContent = waiting ? String(waiting) : "";
      badge.classList.toggle("hidden", waiting === 0);
    });

    const modal = document.getElementById("agenda-invitations");
    if (!modal?.classList.contains("shown")) return;
    ["waiting", "declined"].forEach((kind) => {
      modal.querySelector(`[data-invitations-list="${kind}"]`).replaceChildren(...invitations[kind].map(row));
      modal.querySelector(`[data-invitations-section="${kind}"]`).classList.toggle("hidden", !invitations[kind].length);
    });
    modal.querySelector("[data-invitations-empty]").classList.toggle("hidden", total > 0);
  }

  document.addEventListener("DOMContentLoaded", () => {
    const button = document.querySelector("[data-invitations-open]");
    if (!button || !window.AgendaStore) return;
    button.addEventListener("click", (event) => {
      event.stopPropagation();
      window.showModal("#agenda-invitations");
      draw();
    });
    let pending = false;
    const later = () => {
      if (pending) return;
      pending = true;
      requestAnimationFrame(() => { pending = false; draw(); });
    };
    window.AgendaStore.subscribe(later);
    later();
  });
})();

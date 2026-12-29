// Events they've been asked to: the button in the toolbar, always there, with a count of the ones
// waiting on their answer, and the list it opens: those first, then the ones answered, then the
// ones that are over. The ones they said no to show nowhere else.

(function () {
  if (typeof window === "undefined") return;

  const ANSWERS = [["accepted", "Going"], ["tentative", "Maybe"], ["declined", "Can't go"]];

  const ANSWERED = { accepted: "Going", tentative: "Maybe", declined: "Can't go", needsAction: "No answer" };

  // The past ones drawn at a time.
  const PAST_PAGE = 30;
  let pastShown = PAST_PAGE;

  function when(item) {
    const start = new Date(Number(item.start_at) * 1000);
    const year = start.getFullYear() === new Date().getFullYear() ? undefined : "numeric";
    const day = start.toLocaleDateString(undefined, { weekday: "short", month: "short", day: "numeric", year });
    if (item.all_day) return `${day} · All day`;
    return `${day} · ${start.toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" })}`;
  }

  function asker(item) {
    const organizer = item.organizer || {};
    return organizer.display_name || organizer.email || "";
  }

  function row(item, kind) {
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
    if (kind !== "waiting") {
      const answer = document.createElement("span");
      answer.className = `agenda-invitation-answer rsvp-${item.self_response}`;
      answer.textContent = ANSWERED[item.self_response] || "";
      open.prepend(answer);
    }
    open.addEventListener("click", (event) => {
      event.stopPropagation();
      window.hideModal("#agenda-invitations");
      window.__openAgendaItem(item);
    });

    li.append(open);
    if (kind === "past") return li;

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
    li.append(answers);
    return li;
  }

  function draw() {
    const invitations = window.AgendaStore.invitations();
    const waiting = invitations.waiting.length;
    document.querySelectorAll("[data-invitations-badge]").forEach((badge) => {
      badge.textContent = waiting ? String(waiting) : "";
      badge.classList.toggle("hidden", waiting === 0);
    });

    const modal = document.getElementById("agenda-invitations");
    if (!modal?.classList.contains("shown")) return;
    const lists = { ...invitations, past: invitations.past.slice(0, pastShown) };
    ["waiting", "answered", "past"].forEach((kind) => {
      modal.querySelector(`[data-invitations-list="${kind}"]`).replaceChildren(...lists[kind].map((item) => row(item, kind)));
      modal.querySelector(`[data-invitations-section="${kind}"]`).classList.toggle("hidden", !lists[kind].length);
    });
    modal.querySelector("[data-invitations-more]").classList.toggle("hidden", invitations.past.length <= pastShown);
    const total = waiting + invitations.answered.length + invitations.past.length;
    modal.querySelector("[data-invitations-empty]").classList.toggle("hidden", total > 0);
  }

  document.addEventListener("DOMContentLoaded", () => {
    const button = document.querySelector("[data-invitations-open]");
    if (!button || !window.AgendaStore) return;
    button.addEventListener("click", (event) => {
      event.stopPropagation();
      pastShown = PAST_PAGE;
      window.showModal("#agenda-invitations");
      draw();
    });
    document.querySelector("[data-invitations-more]")?.addEventListener("click", (event) => {
      event.stopPropagation();
      pastShown += PAST_PAGE;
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

// A day of Month, opened by tapping it: what's on it, even when that's
// nothing, with adding to that day at the top. Drawn from AgendaStore and
// redrawn with it while it's open.

import { lastDayOf, laterDayWords } from "./event_words";

(function () {
  if (typeof window === "undefined") return;

  let openDate = null;

  function modal() { return document.getElementById("agenda-day"); }

  function dayOf(epoch) {
    const d = new Date(Number(epoch) * 1000);
    const pad = (n) => String(n).padStart(2, "0");
    return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
  }

  // An all-day event ends at the midnight after its last day.
  function isOn(item, date) {
    const first = dayOf(item.start_at);
    if (!item.all_day) return first <= date && date <= lastDayOf(item);
    const last = dayOf(Math.max(item.start_at, (item.end_at || item.start_at) - 1));
    return first <= date && date <= last;
  }

  function itemsOn(date) {
    const hidden = new Set((window.__agendaHiddenAgendaIds?.() || []).map(String));
    const items = window.AgendaStore.itemsForRange(date, date);
    return items.filter((item) => item.start_at && isOn(item, date) && !hidden.has(window.__agendaCalendarKey(item.agenda_id)))
      .sort((a, b) => (b.all_day ? 1 : 0) - (a.all_day ? 1 : 0) || a.start_at - b.start_at);
  }

  function draw() {
    const el = modal();
    if (!el || !openDate) return;
    const items = itemsOn(openDate);
    const rows = items.map((item) => {
      const row = window.AgendaItemRenderer.buildAgendaItem(item);
      const time = row?.querySelector(".agenda-item-time");
      const words = laterDayWords(item, openDate);
      if (time && words) {
        time.setAttribute("data-format", "words");
        time.setAttribute("data-words", words);
      }
      return row;
    }).filter(Boolean);
    el.querySelector("[data-day-items]").replaceChildren(...rows);
    el.querySelector("[data-day-empty]").classList.toggle("hidden", rows.length > 0);
    window.__applyAgendaVisibility?.({ relayout: false });
  }

  function open(date) {
    const el = modal();
    if (!el) return;
    openDate = date;
    const day = new Date(`${date}T12:00:00`);
    // The title is the card's own first line of text, ahead of its close button.
    el.querySelector(".app-card-title").firstChild.textContent = day.toLocaleDateString(undefined, { weekday: "long", month: "long", day: "numeric" });
    el.querySelector("[data-day-open]").setAttribute("href", `/agenda?date=${date}`);
    draw();
    window.showModal("#agenda-day");
  }

  document.addEventListener("DOMContentLoaded", () => {
    const el = modal();
    if (!el || !window.AgendaStore) return;
    // The wall's pages have no Day view to go to.
    if (!document.querySelector("[data-agenda-app]")) el.querySelector("[data-day-open]").remove();
    el.querySelector("[data-day-items]").addEventListener("click", (event) => {
      const row = event.target.closest("[data-item-id]");
      const editing = event.target.closest("[data-edit-item]");
      if (!row || !(editing || event.target.closest("[data-open-details]"))) return;
      event.preventDefault();
      event.stopPropagation();
      window.hideModal("#agenda-day");
      if (editing) window.__openAgendaEdit(row);
      else window.__openAgendaDetails(row);
    });
    el.querySelector("[data-day-add]").addEventListener("click", (event) => {
      event.stopPropagation();
      const date = openDate;
      window.hideModal("#agenda-day");
      window.__agendaQuickAddOn(date);
    });
    let waiting = false;
    window.AgendaStore.subscribe(() => {
      if (waiting || !el.classList.contains("shown")) return;
      waiting = true;
      requestAnimationFrame(() => { waiting = false; draw(); });
    });
  });

  window.__openAgendaDay = open;
})();

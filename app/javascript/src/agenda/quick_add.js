import { createPeoplePicker } from "./people_picker";

// Agenda Quick Add modal controller. Wires the natural-language input
// → live preview → mutation queue. The parser is the pure module
// `quick_add_parser.js` (covered by quick_add_parser_spec.rb). This
// file owns DOM + side effects only.

(function () {
  if (typeof window === "undefined") return;

  document.addEventListener("DOMContentLoaded", () => {
    const modal = document.getElementById("agenda-quick-add");
    if (!modal) return;
    const form = modal.querySelector(".agenda-quick-form");
    if (!form) return;

    const input       = form.querySelector(".quick-add-input");
    const previewWrap = form.querySelector("[data-quick-preview]");
    const previewName = form.querySelector("[data-preview-name]");
    const previewWhen = form.querySelector("[data-preview-when]");
    const previewRepeat = form.querySelector("[data-preview-repeat]");
    const errorEl     = form.querySelector("[data-quick-error]");
    const submitBtn   = form.querySelector("[data-quick-submit]");
    const advBtn      = form.querySelector("[data-quick-advanced]");
    const examples    = form.querySelectorAll("[data-quick-example]");
    const calendarSel = form.querySelector("[data-quick-calendar]");
    const calendarDot = form.querySelector("[data-quick-dot]");
    const halves      = form.querySelector("[data-quick-half]");
    const invitesWrap = form.querySelector("[data-quick-invites]");

    let lastParse = null;
    // Picked by hand, a calendar stays picked whatever is typed after it.
    let calendarPicked = false;
    // Morning or evening, picked for the time typed: { time, half }.
    let half = null;
    // The day it was opened for, from a day in Month.
    let openedFor = null;
    // What's typed went on to the full form. It's dropped here once that form adds it.
    let handedOver = false;

    const invites = createPeoplePicker({
      people:      () => window.AgendaStore?.getPeople?.() || [],
      placeholder: "Invite: name, username or email",
      typed:       "username or email",
    });
    invitesWrap.appendChild(invites.el);

    // Quick add makes an event of its own, which Google's calendars don't take from here.
    function writable() {
      return (window.AgendaStore?.getAgendas?.() || [])
        .filter((a) => a.editable !== false && a.source !== "google");
    }

    function drawCalendars() {
      const chosen = calendarPicked && calendarSel.value;
      const options = writable().map((agenda) => {
        const option = document.createElement("option");
        option.value = agenda.id;
        option.textContent = agenda.name;
        return option;
      });
      calendarSel.replaceChildren(...options);
      showCalendar(chosen || lastParse?.agendaId || namedCalendar() || resolveDefaultAgendaId());
    }

    // A calendar whose name is anywhere in what's typed, the longest name first, so "Lopez Family"
    // wins over "Family".
    function namedCalendar() {
      const plain = (text) => ` ${String(text || "").toLowerCase().replace(/[^\p{L}\p{N}]+/gu, " ").trim()} `;
      const typed = plain(input.value);
      const named = writable().filter((agenda) => plain(agenda.name).trim() && typed.includes(plain(agenda.name)));
      return named.sort((a, b) => b.name.length - a.name.length)[0]?.id || null;
    }

    function showCalendar(id) {
      if (id) calendarSel.value = String(id);
      calendarDot.style.background = agendaMetaFor(calendarSel.value).color;
      // Asking people is for one date at a time.
      invitesWrap.classList.toggle("hidden", !calendarSel.value || !!lastParse?.series);
    }

    function parseCurrent() {
      const parser = window.AgendaQuickAddParser;
      if (!parser) return null;
      // Pass writable agendas so "<event> to <AgendaName>" can route to
      // the named agenda. Google-source / read-only ones are excluded
      // since the quick-add path creates a new local item.
      const agendas = writable().map((a) => ({ id: a.id, name: a.name }));
      return parser.parseQuickAdd(input.value, {
        now:         new Date(),
        agendas,
        defaultDate: currentSelectedDateISO(),
        meridiem:    half,
      });
    }

    // AM and PM, for a time typed without either.
    function drawHalves(clock) {
      halves.classList.toggle("hidden", !clock);
      halves.querySelectorAll("button").forEach((button) => {
        button.setAttribute("aria-pressed", String(clock?.half === button.value));
      });
    }

    // The Day/Week/cal-week shells stamp `data-current-date` on
    // `.agenda-page` as the specific day the user is looking at, and
    // list_view rewrites it on client-side date nav. Reading it live
    // means a quick add without an explicit date lands on that day
    // instead of today. Two views need to be skipped:
    //   * cal_month — `data-current-date` is a month anchor (YYYY-MM-01),
    //     not a selected day; the 1st shouldn't silently become the
    //     fallback for the whole month.
    //   * cal_week (unpinned) — the stamp is a within-week anchor that
    //     goes stale when the tab sits open across the 3am boundary. On
    //     an unpinned view (`/agenda/grid`, no `?date=`), fall through
    //     to `null` so the parser uses its own `now`. When pinned
    //     (`?date=…`), the user explicitly picked that week, so honor it.
    function currentSelectedDateISO() {
      if (openedFor) return openedFor;
      const root = window.AgendaViews?.active() || document.querySelector(".agenda-page");
      if (!root) return null;
      if (root.classList.contains("agenda-cal-month-page")) return null;
      if (root.classList.contains("agenda-cal-week-page")) {
        const params = new URLSearchParams(window.location.search);
        if (!params.has("date")) return null;
      }
      const iso = root.dataset?.currentDate || "";
      return /^\d{4}-\d{2}-\d{2}$/.test(iso) ? iso : null;
    }

    function paintPreview() {
      const r = parseCurrent();
      lastParse = r;
      if (!calendarPicked) showCalendar((r?.ok && r.agendaId) || namedCalendar() || resolveDefaultAgendaId());
      if (!r || !r.ok) {
        previewWrap.classList.add("hidden");
        const nameless = r?.error === "missing_name";
        errorEl.classList.toggle("hidden", !nameless);
        errorEl.classList.toggle("is-hint", nameless);
        errorEl.textContent = nameless ? "Needs a name" : "";
        submitBtn.disabled = true;
        return;
      }
      previewName.textContent = r.location ? `${r.name} @ ${r.location}` : r.name;
      drawWhen(formatWhen(r.hints.startDate, r.hints.endDate, r.durationMin, r.allDay), !r.allDay && !r.hints.timeKnown);
      previewRepeat.textContent = r.series ? formatRepeat(r.series) : "";
      previewRepeat.classList.toggle("hidden", !r.series);
      drawHalves(r.clock);
      previewWrap.classList.remove("hidden");
      errorEl.classList.add("hidden");
      submitBtn.disabled = false;
    }

    // A time nobody typed is underlined, apart from the day.
    function drawWhen(words, guessed) {
      const [day, time] = words.split(" · ");
      if (!guessed || !time) {
        previewWhen.textContent = words;
        return;
      }
      const guess = document.createElement("span");
      guess.className = "qa-guess";
      guess.title = "No time typed";
      guess.textContent = time;
      previewWhen.replaceChildren(`${day} · `, guess);
    }

    function formatWhen(start, end, durationMin, allDay) {
      // For all-day events the user-meaningful end is the INCLUSIVE last
      // day (Google's `end_at` is the exclusive next-day midnight), so
      // walk back 1ms to land on the last covered date for display.
      const inclusiveEnd = allDay ? new Date(end.getTime() - 1) : end;
      const sameDay = (
        start.getFullYear() === inclusiveEnd.getFullYear() &&
        start.getMonth() === inclusiveEnd.getMonth() &&
        start.getDate() === inclusiveEnd.getDate()
      );
      const dayLabel = relativeDayLabel(start);
      if (allDay) {
        return sameDay
          ? `${dayLabel} · All day`
          : `${dayLabel} → ${endDayLabel(inclusiveEnd)} · All day`;
      }
      const time = (d) => d.toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" });
      const dur = formatDuration(durationMin);
      if (sameDay) {
        return `${dayLabel} · ${time(start)} – ${time(end)}  (${dur})`;
      }
      return `${dayLabel} ${time(start)} → ${endDayLabel(end)} ${time(end)}  (${dur})`;
    }

    function formatRepeat(series) {
      const words = window.AgendaQuickAddParser.repeatWords(series);
      if (series.occurrence_count) return `${words}, ${series.occurrence_count} times`;
      if (!series.until_on) return words;
      return `${words}, until ${endDayLabel(new Date(`${series.until_on}T00:00`))}`;
    }

    function relativeDayLabel(d) {
      const today = new Date();
      today.setHours(0, 0, 0, 0);
      const target = new Date(d.getFullYear(), d.getMonth(), d.getDate());
      const deltaDays = Math.round((target - today) / (24 * 3600 * 1000));
      if (deltaDays === 0) return "Today";
      if (deltaDays === 1) return "Tomorrow";
      if (deltaDays >= 2 && deltaDays <= 6) {
        return d.toLocaleDateString(undefined, { weekday: "long" });
      }
      return d.toLocaleDateString(undefined, { weekday: "short", month: "short", day: "numeric" });
    }

    function endDayLabel(d) {
      return d.toLocaleDateString(undefined, { weekday: "short", month: "short", day: "numeric" });
    }

    function formatDuration(min) {
      if (min < 60)        return `${min} min`;
      if (min % 60 === 0)  return `${min / 60} hr`;
      const h = Math.floor(min / 60);
      const m = min - h * 60;
      return `${h} hr ${m} min`;
    }

    function resolveDefaultAgendaId() {
      // 1. The form's data-default-agenda-id (caller hint).
      const open = writable();
      const wanted = [form.dataset.defaultAgendaId, window.AgendaStore?.getPreferences?.()?.default_agenda_id];
      const found = wanted.map((id) => id && open.find((a) => String(a.id) === String(id))).find(Boolean);
      // 2. Their default calendar, then the first they can add to.
      return (found || open[0])?.id || null;
    }

    function agendaMetaFor(agendaId) {
      const a = window.AgendaStore?.getAgenda?.(agendaId);
      if (!a) return { color: "", name: "", source: "" };
      return { color: a.color || "", name: a.name || "", source: a.source || "" };
    }

    function submit() {
      if (!lastParse || !lastParse.ok) return;
      const agendaId = Number(calendarSel.value) || resolveDefaultAgendaId();
      if (!agendaId) {
        errorEl.textContent = "There's no calendar to add it to yet";
        errorEl.classList.remove("hidden");
        return;
      }
      const meta = agendaMetaFor(agendaId);
      if (lastParse.series) return submitSeries(agendaId, meta);

      const mid    = window.AgendaMutationQueue.newMutationId();
      const tempId = window.AgendaMutationQueue.newTempId();
      const optimistic = window.AgendaOptimisticItem.buildOptimisticItem({
        id:                  tempId,
        client_mutation_id:  mid,
        name:                lastParse.name,
        kind:                "event",
        color:               meta.color,
        start_at:            lastParse.startAt,
        end_at:              lastParse.endAt,
        all_day:             !!lastParse.allDay,
        location:            lastParse.location || "",
        notes:               "",
        // Match the add-modal default (5). The server zeroes it only for a
        // non-blank non-travelable location (Zoom/online), so a plain
        // quick-add keeps the 5-minute buffer.
        arrive_early_minutes: 5,
        agenda_id:           agendaId,
        agenda_name:         meta.name,
        agenda_color:        meta.color,
        agenda_source:       meta.source,
      });
      window.AgendaStore.upsertItem(optimistic);
      window.AgendaMutationQueue.enqueue({
        client_mutation_id: mid,
        kind:               "create",
        url:                form.dataset.itemUrl,
        method:             "POST",
        body:               {
          agenda_item: {
            agenda_id:          agendaId,
            name:               lastParse.name,
            kind:               "event",
            start_at:           lastParse.startAt,
            end_at:             lastParse.endAt,
            all_day:            !!lastParse.allDay,
            color:              meta.color,
            location:           lastParse.location || "",
            client_mutation_id: mid,
          },
        },
        target_id: tempId,
      });
      const people = invites.value();
      if (people.length) window.AgendaActions.invite(tempId, people);
      window.AgendaMutationQueue.flush();
      // Jump the visible view to whichever date the new event lives on
      // so the user can see it. The hook is registered by whichever
      // shell is mounted (list_view OR agenda_cal) and routes to the
      // right re-render function automatically.
      try { window.__agendaJumpToDate?.(lastParse.startAt); } catch (_e) {}
      resetForm();
      if (window.hideModal) window.hideModal("#agenda-quick-add");
    }

    function submitSeries(agendaId, meta) {
      const start = lastParse.hints.startDate;
      const pad = (n) => String(n).padStart(2, "0");
      window.AgendaActions.createSeries({
        ...lastParse.series,
        agenda_id:            agendaId,
        name:                 lastParse.name,
        kind:                 "event",
        color:                meta.color,
        start_time:           `${pad(start.getHours())}:${pad(start.getMinutes())}`,
        duration_minutes:     lastParse.durationMin,
        all_day:              !!lastParse.allDay,
        location:             lastParse.location || "",
        notes:                "",
        arrive_early_minutes: 5,
        travel_by:            "car",
      });
      try { window.__agendaJumpToDate?.(lastParse.startAt); } catch (_e) {}
      resetForm();
      if (window.hideModal) window.hideModal("#agenda-quick-add");
    }

    function resetForm() {
      input.value = "";
      lastParse = null;
      calendarPicked = false;
      half = null;
      invites.set([]);
      handedOver = false;
      previewWrap.classList.add("hidden");
      errorEl.classList.add("hidden");
      submitBtn.disabled = true;
    }

    function openAdvanced() {
      handedOver = true;
      // Close this modal, then open the existing advanced add modal.
      // Prefill what we already parsed so the user doesn't retype. Closing
      // forgets the day it was opened for, so that's read first.
      const onDate = openedFor;
      const people = invites.value();
      if (window.hideModal) window.hideModal("#agenda-quick-add");
      const prefillName = lastParse?.ok ? lastParse.name : input.value.trim();
      // The advanced modal expects a date string (YYYY-MM-DD) and
      // HH:MM time strings. Build those from lastParse when available,
      // otherwise let the modal use its own defaults.
      if (lastParse?.ok && window.__agendaAddModalPrefill) {
        const pad = (n) => String(n).padStart(2, "0");
        const s = lastParse.hints.startDate;
        const e = lastParse.hints.endDate;
        const dateISO = `${s.getFullYear()}-${pad(s.getMonth() + 1)}-${pad(s.getDate())}`;
        // For all-day, hand the advanced modal the INCLUSIVE last day —
        // that's what its `alldayEnd` input expects (it then maps back to
        // Google's exclusive next-day midnight on submit).
        const inclusiveEnd = new Date(e.getTime() - 1);
        const alldayEndISO = `${inclusiveEnd.getFullYear()}-${pad(inclusiveEnd.getMonth() + 1)}-${pad(inclusiveEnd.getDate())}`;
        window.__agendaAddModalPrefill({
          agendaId:   calendarSel.value,
          people,
          name:       prefillName,
          kind:       "event",
          date:       dateISO,
          startTime:  `${pad(s.getHours())}:${pad(s.getMinutes())}`,
          endTime:    `${pad(e.getHours())}:${pad(e.getMinutes())}`,
          location:   lastParse.location || "",
          allDay:     !!lastParse.allDay,
          alldayEnd:  alldayEndISO,
          series:     lastParse.series && { ...lastParse.series, ...lastParse.series.recurrence },
        });
      } else if (window.__agendaAddModalPrefill && (onDate || people.length || calendarPicked)) {
        window.__agendaAddModalPrefill({
          agendaId: calendarSel.value,
          people,
          name:     prefillName,
          kind:     "event",
          date:     onDate || currentSelectedDateISO(),
        });
      } else {
        window.__agendaAddModalReset?.();
        if (window.showModal) window.showModal("#agenda-add-modal");
        // Drop whatever raw text the user had into the advanced form's
        // name field so they keep their typing.
        const advForm = document.querySelector(".agenda-add-form");
        const advName = advForm?.querySelector(".add-name");
        if (advName && prefillName) advName.value = prefillName;
      }
    }

    // Wire events ---------------------------------------------------------
    input.addEventListener("input", paintPreview);
    halves.addEventListener("click", (e) => {
      const button = e.target.closest("button");
      if (!button || !lastParse?.clock) return;
      half = { time: lastParse.clock.time, half: button.value };
      paintPreview();
    });
    calendarSel.addEventListener("change", () => {
      calendarPicked = true;
      showCalendar();
    });
    window.AgendaStore?.subscribe?.(() => {
      if (modal.classList.contains("shown")) drawCalendars();
    });

    form.addEventListener("submit", (e) => { e.preventDefault(); submit(); });

    advBtn.addEventListener("click", () => openAdvanced());

    examples.forEach((btn) => {
      btn.addEventListener("click", () => {
        input.value = btn.textContent.trim();
        paintPreview();
        input.focus();
      });
    });

    window.addEventListener("agenda:mutation-enqueued", (e) => {
      if (handedOver && String(e.detail.op.kind).startsWith("create")) resetForm();
    });

    // Opens on a day other than the one showing.
    window.__agendaQuickAddOn = (date) => {
      openedFor = date;
      window.showModal("#agenda-quick-add");
    };

    // On open: read what's still typed from last time against today + focus
    // input. jQuery is used by the app's modal lifecycle so the event hook
    // matches the other modals.
    if (window.jQuery) {
      window.jQuery(modal).on("modal.hidden", () => { openedFor = null; });
      window.jQuery(modal).on("modal.shown", () => {
        handedOver = false;
        paintPreview();
        drawCalendars();
        // Focus the input on the next tick so iOS Safari's keyboard
        // actually pops up (focus-during-show-animation gets dropped).
        setTimeout(() => input.focus(), 50);
      });
    }
  });
})();

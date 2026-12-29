// Changes to one event besides editing it: asking people, answering, marking
// it tentative, its reminder, the guest list. Each shows here at once and goes
// to the server through the mutation queue, so it works with no connection and
// on an event that hasn't finished saving itself. A refused one goes back to
// how it was (`revert`, agenda_store/queue_reconciler.js).

const Recurrence = require("../agenda_store/recurrence");

(function () {
  if (typeof window === "undefined") return;

  const store = () => window.AgendaStore;
  const queue = () => window.AgendaMutationQueue;

  function parse(value, fallback) {
    if (value && typeof value === "object") return value;
    try { return JSON.parse(value || "") ?? fallback; }
    catch (_) { return fallback; }
  }

  // The event here now. `id` may be the temp one it had before it was saved.
  function current(id) {
    return store().findItem(queue().realIdFor(id));
  }

  // The parts of an event these change, and where each sits in presentation_attrs.
  const FIELDS = {
    attendees:     ["attendees", JSON.stringify],
    organizer:     ["organizer", JSON.stringify],
    guests:        ["guests", JSON.stringify],
    self_response: ["self-response", (value) => value || ""],
    member_invite: ["member-invite", (value) => !!value],
    status:        ["status", (value) => value],
  };

  function withFields(item, fields) {
    const attrs = Object.assign({}, item.presentation_attrs);
    Object.keys(fields).forEach((key) => {
      const [name, write] = FIELDS[key];
      attrs[name] = write(fields[key]);
    });
    return Object.assign({}, item, fields, { presentation_attrs: attrs });
  }

  function send(item, { kind, path, method, body, fields, dedup }) {
    const id = String(item.id);
    if (fields) store().patchItem(withFields(item, fields));
    const op = queue().enqueue({
      client_mutation_id: queue().newMutationId(),
      kind,
      url:                `/agenda_items/${encodeURIComponent(id)}${path || ""}`,
      method,
      body,
      target_id:          id,
      dedup_key:          dedup && `${dedup}:${id}`,
      name:               item.name || "",
      revert:             fields && { item },
    });
    const done = queue().whenResolved(op.client_mutation_id);
    queue().flush();
    return done;
  }

  // people: [{ id, name }], or { address } for someone typed in by username or email.
  function invite(itemId, people) {
    const item = current(itemId);
    if (!item || !people.length) return Promise.resolve(null);
    const attendees = item.member_invite ? parse(item.attendees, []) : [];
    const asked = new Set(attendees.map((person) => String(person.user_id)));
    const fresh = people.filter((person) => !person.id || !asked.has(String(person.id)));
    if (!fresh.length) return Promise.resolve(null);
    const added = fresh.map((person) => ({
      user_id:         person.id || null,
      display_name:    person.name || person.address,
      response_status: "needsAction",
      saving:          true,
    }));
    const fields = { attendees: attendees.concat(added), member_invite: true };
    const known = fresh.filter((person) => person.id);
    const typed = fresh.filter((person) => !person.id);
    const sends = [];
    if (known.length) {
      sends.push(send(item, {
        kind: "invite", path: "/invitations", method: "POST", body: { user_ids: known.map((person) => person.id) }, fields,
      }));
    }
    typed.forEach((person) => {
      sends.push(send(current(itemId), {
        kind: "invite", path: "/invitations", method: "POST", body: { address: person.address }, fields,
      }));
    });
    return Promise.all(sends);
  }

  function uninvite(itemId, userId) {
    const item = current(itemId);
    if (!item) return Promise.resolve(null);
    const attendees = parse(item.attendees, []).filter((person) => String(person.user_id) !== String(userId));
    return send(item, {
      kind:   "uninvite",
      path:   `/invitations/${encodeURIComponent(userId)}`,
      method: "DELETE",
      fields: { attendees, member_invite: attendees.length > 0 },
    });
  }

  function respond(itemId, response) {
    const item = current(itemId);
    if (!item) return Promise.resolve(null);
    const attendees = parse(item.attendees, []).map((person) => (
      person.self ? Object.assign({}, person, { response_status: response }) : person
    ));
    return send(item, {
      kind:   "rsvp",
      path:   "/respond",
      method: "POST",
      body:   { response },
      fields: { attendees, self_response: response },
      dedup:  "rsvp",
    });
  }

  function setStatus(itemId, status) {
    const item = current(itemId);
    if (!item) return Promise.resolve(null);
    const id = queue().newMutationId();
    return send(item, {
      kind:   status === "tentative" ? "tentative" : "finalize",
      method: "PATCH",
      body:   { agenda_item: { status, client_mutation_id: id } },
      fields: { status },
      dedup:  "status",
    });
  }

  // ---------- reminders ----------

  function defaultReminder() {
    return store().getPreferences()?.default_reminder_minutes || [60];
  }

  // { minutes, own }: `own` is false while the event follows the default. `minutes` has an entry for
  // each reminder, and is empty for none.
  function reminderFor(item) {
    const reminders = store().getPreferences()?.reminders || {};
    const id = String(item.id);
    if (id in (reminders.items || {})) return { minutes: reminders.items[id], own: true };
    const series = item.agenda_schedule_id;
    if (series && String(series) in (reminders.schedules || {})) {
      return { minutes: reminders.schedules[String(series)], own: true, series: true };
    }
    return { minutes: defaultReminder(), own: false };
  }

  // minutes: a list, empty for none, or "default".
  function setReminder(itemId, minutes, { series = false } = {}) {
    const item = current(itemId);
    if (!item) return Promise.resolve(null);
    const before = store().getPreferences() || {};
    const reminders = {
      items:     Object.assign({}, before.reminders?.items),
      schedules: Object.assign({}, before.reminders?.schedules),
    };
    const scope = series && item.agenda_schedule_id ? "schedules" : "items";
    const key = scope === "schedules" ? String(item.agenda_schedule_id) : String(item.id);
    if (minutes === "default") delete reminders[scope][key];
    else reminders[scope][key] = minutes;
    if (scope === "schedules") delete reminders.items[String(item.id)];
    store().setPreferences(Object.assign({}, before, { reminders }));
    const op = queue().enqueue({
      client_mutation_id: queue().newMutationId(),
      kind:               "reminder",
      url:                `/agenda_items/${encodeURIComponent(item.id)}/reminder`,
      method:             "PATCH",
      body:               { minutes, series: scope === "schedules" },
      target_id:          String(item.id),
      dedup_key:          `reminder:${scope}:${key}`,
      name:               item.name || "",
      revert:             { preferences: before },
    });
    const done = queue().whenResolved(op.client_mutation_id);
    queue().flush();
    return done;
  }

  // ---------- guest list ----------

  function addGuest(itemId, contact) {
    const item = current(itemId);
    if (!item) return Promise.resolve(null);
    const guests = parse(item.presentation_attrs?.guests, []);
    return send(item, {
      kind:   "guest",
      path:   "/guests",
      method: "POST",
      body:   contact.id ? { contact_id: contact.id } : { name: contact.name },
      fields: { guests: guests.concat([{ contact_id: contact.id, name: contact.name, status: "invited", saving: true }]) },
    });
  }

  // Saves someone who's on the list only by name as a contact.
  function saveGuestContact(itemId, guestId) {
    const item = current(itemId);
    if (!item) return Promise.resolve(null);
    const guests = parse(item.presentation_attrs?.guests, []).map((guest) => (
      String(guest.id) === String(guestId) ? Object.assign({}, guest, { contact_id: "saving" }) : guest
    ));
    return send(item, { kind: "guest", path: `/guests/${guestId}/contact`, method: "POST", fields: { guests } });
  }

  function setGuest(itemId, guestId, status) {
    const item = current(itemId);
    if (!item) return Promise.resolve(null);
    const guests = parse(item.presentation_attrs?.guests, []).map((guest) => (
      String(guest.id) === String(guestId) ? Object.assign({}, guest, { status }) : guest
    ));
    return send(item, {
      kind: "guest", path: `/guests/${guestId}`, method: "PATCH", body: { status }, fields: { guests }, dedup: `guest-${guestId}`,
    });
  }

  function removeGuest(itemId, guestId) {
    const item = current(itemId);
    if (!item) return Promise.resolve(null);
    const guests = parse(item.presentation_attrs?.guests, []).filter((guest) => String(guest.id) !== String(guestId));
    return send(item, { kind: "guest", path: `/guests/${guestId}`, method: "DELETE", fields: { guests } });
  }

  // ---------- repeating events ----------

  // Shows a new repeating event and sends it. `series` is what POST
  // /agenda_schedules takes; `reminder` its own reminders, or "default".
  function createSeries(series, { reminder = "default" } = {}) {
    const mid = queue().newMutationId();
    const tempId = queue().newTempId();
    const { recurrence, ...fields } = series;
    store().upsertSchedule(Object.assign({}, fields, recurrence, {
      id:             tempId,
      until_on:       series.until_on || lastDate(series),
      excluded_dates: [],
      metadata:       { client_mutation_id: mid },
    }));
    const body = { agenda_schedule: Object.assign({}, series, { client_mutation_id: mid }) };
    if (reminder !== "default") body.reminder_minutes = reminder;
    queue().enqueue({
      client_mutation_id: mid,
      kind:               "create-schedule",
      url:                "/agenda_schedules",
      method:             "POST",
      body,
      target_id:          tempId,
    });
    queue().flush();
  }

  // The date of the last of so many, which the server works out for itself.
  function lastDate({ recurrence, starts_on, occurrence_count }) {
    if (!occurrence_count) return null;
    const rule = Object.assign({ starts_on }, recurrence);
    const until = `${Number(starts_on.slice(0, 4)) + 50}${starts_on.slice(4)}`;
    return Recurrence.expand(rule, starts_on, until)[occurrence_count - 1] || null;
  }

  window.AgendaActions = {
    current,
    createSeries,
    invite,
    uninvite,
    respond,
    setStatus,
    defaultReminder,
    reminderFor,
    setReminder,
    addGuest,
    saveGuestContact,
    setGuest,
    removeGuest,
  };
})();

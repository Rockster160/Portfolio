// Renders any ConversationAction where multi_select == true as a checkbox list
// with per-row status glyphs. Generic — used by Familiar proposals today,
// any future multi-select ask tomorrow.
//
// The action ships onto the message's metadata as `buttons: [{ id, label,
// status, ... }]`; we mount into `.familiar-msg-actions` (which the existing
// message renderer already leaves as a hook slot per message).
//
// Interaction model: there is NO confirm button. Checking a row triggers
// THAT proposal immediately — the check is the confirmation. Each POST to
// /familiar/actions/:request_id/respond carries the full set of checked ids;
// the server executes any that are still pending and leaves the rest
// tappable (incremental, not all-or-nothing). Once a row has executed it
// stays checked and locked; the server broadcast re-renders it with its
// ✓ status. A row the user never checks simply expires with the action.

import { renderInline } from "../markdown.js";
import { openOutside } from "../external_links.js";

// Small inline fetch — the shared apiCall lives inside conversations.js
// as a private helper and there's no v1 reason to lift it. Duplication
// is small and self-contained.
async function apiCall(url, method, body) {
  const csrfMeta = document.querySelector('meta[name="csrf-token"]');
  const csrf = csrfMeta ? csrfMeta.getAttribute("content") : "";
  const options = {
    method,
    credentials: "same-origin",
    headers: {
      "Content-Type":  "application/json",
      "Accept":        "application/json",
      "X-CSRF-Token":  csrf,
    },
  };
  if (body != null) options.body = JSON.stringify(body);
  const res = await fetch(url, options);
  if (!res.ok) throw new Error(`HTTP ${res.status}`);
  return res.json().catch(() => ({}));
}

const STATUS_GLYPHS = {
  pending:    "",
  working:    "…",
  executed:   "✓",
  cancelled:  "·",
  failed:     "✗",
  partial:    "~",
  dispelled:  "↩",
  superseded: "↻",
  expired:    "⌛",
};

// Statuses that mean the row has been acted on — checkbox stays checked
// and locked. Everything else (pending) is still live and re-triggerable.
const RESOLVED_STATUSES = new Set(["executed", "partial", "failed"]);

// Rows the person has tapped whose outcome hasn't come back yet, as
// requestId -> Map(buttonId -> tapped at).
//
// The server runs a checked row in a JOB and answers the POST immediately, so
// the response — and any broadcast triggered by an EARLIER tap — still reports
// this row as pending. A repaint is destructive (the container is rebuilt from
// `buttons` every time), so checking two rows in a row used to unpick the
// second one: tap A, tap B, A's broadcast lands saying "A executed, B pending",
// B renders unchecked, and a moment later B's own broadcast flips it back. The
// flicker was the render being authoritative about a row whose answer was
// simply still in the post.
//
// Module-level so it survives repaints, and keyed by request so two checklists
// in one thread can't tread on each other.
const IN_FLIGHT = new Map();

// A tap whose job never reported back — the worker died, the deploy landed
// mid-flight. Long enough that a slow talent (a Mac round trip) still counts as
// in flight, short enough that the row doesn't stay locked forever.
const IN_FLIGHT_TTL_MS = 120000;

function inFlightFor(requestId) {
  if (!IN_FLIGHT.has(requestId)) IN_FLIGHT.set(requestId, new Map());
  return IN_FLIGHT.get(requestId);
}

function markInFlight(requestId, id) {
  inFlightFor(requestId).set(Number(id), Date.now());
}

function clearInFlight(requestId, id) {
  inFlightFor(requestId).delete(Number(id));
}

// Whether this row is still waiting on its own answer. Anything the server has
// since resolved, or that has sat here past the TTL, is dropped — so the map
// empties itself and nothing has to remember to tidy it.
function stillAwaiting(requestId, id, serverStatus) {
  const pending = inFlightFor(requestId);
  const at = pending.get(Number(id));
  if (at == null) return false;
  if (serverStatus !== "pending" || Date.now() - at > IN_FLIGHT_TTL_MS) {
    pending.delete(Number(id));
    return false;
  }
  return true;
}

// A list card's rows mirror the list: ticked is off it, unticked is on it, and
// either way round as often as they like. What a row shows is what they last
// set it to, as requestId -> Map(buttonId -> { checked, sending }), until its
// requests settle — a repaint from an earlier tap must not undo a later one.
const LIST_TOGGLES = new Map();

function listTogglesFor(requestId) {
  if (!LIST_TOGGLES.has(requestId)) LIST_TOGGLES.set(requestId, new Map());
  return LIST_TOGGLES.get(requestId);
}

function listRowChecked(requestId, id, serverChecked) {
  const entry = listTogglesFor(requestId).get(Number(id));
  return entry ? entry.checked : serverChecked;
}

// An agenda item is a task, an event, or an invocation, and they are not the same
// thing to the person reading the row — a to-do called an "Event" is simply
// wrong, and it's the word that tells them whether the thing will occupy a span
// of their day. Both agenda talents put the item's kind on the payload
// (add_agenda_item takes it as an argument; edit_agenda_item resolves it off the
// record, since editing one doesn't change what it is).
const AGENDA_KINDS = { task: "Task", invocation: "Invocation" };

function agendaKind(verb, payload) {
  return `${verb} Agenda ${AGENDA_KINDS[payload?.kind] || "Event"}`;
}

// Per-talent chip so each checkbox row makes it clear WHAT tapping the box will
// do. Without it the label is just "Water 24oz" and there's no telling whether
// that logs an event, completes a chore, or lands on a list.
//
// Names the THING and where it lives, rather than the verb that runs. "Add
// Task" said what the talent was called; "New Agenda Task" says what will exist
// afterwards, which is the question someone reading a confirmation is actually
// asking. The qualifier is load-bearing too — an agenda Event and a logged
// event are different things that used to read as "Add Event" and "Log".
//
// A value may be a function of the payload when one talent covers more than one
// kind of thing.
const ACTION_KIND_LABELS = {
  complete_chore:          "Complete Chore",
  create_chore:            "New Chore",
  edit_chore:              "Edit Chore",
  remove_chore_completion: "Unmark Chore",
  dispel:                  "Dispel",
  add_agenda_item:         (p) => agendaKind("New", p),
  edit_agenda_item:        (p) => agendaKind("Edit", p),
  add_list_item:           "New List Item",
  edit_list_item:          "Edit List Item",
  remove_list_item:        "Remove List Item",
  log_event:               "New Logged Event",
  edit_event:              "Edit Logged Event",
  delete_event:            "Delete Logged Event",
  schedule_reminder:       "New Reminder",
  cancel_reminder:         "Cancel Reminder",
  // The rest of the rows that take something away. Without a chip they render
  // as a bare title over a checkbox, which is the least legible a destructive
  // row can be - "Forget kettle" says nothing about whether ticking the box
  // teaches the word or drops it.
  cancel_timer:            "Stop Timer",
  forget_ritual:           "Delete Ritual",
  forget_term:             "Delete Glossary Term",
  unlink_records:          "Unlink Records",
};

// The chip above a checklist row, or null for a talent that doesn't get one.
//
// A row may carry `kind_label` of its own, which wins — including an explicit
// null, which is how a card whose rows are ALL the same talent turns the chip off
// entirely. A before-bed list is that card: printing "Remove List Item" down
// every row says the mechanism eight times in the place the item names go.
// `undefined` means the row said nothing, so the per-talent default stands.
//
// Exported so it can be tested without a DOM.
export function actionKindLabel(talentName, payload, override) {
  if (override !== undefined) return override || null;

  const entry = ACTION_KIND_LABELS[talentName];
  return typeof entry === "function" ? entry(payload || {}) : entry || null;
}

// Rows where the checkbox TAKES SOMETHING AWAY, and what a tap means on one.
//
// A tickbox means "yes, this one" everywhere else on earth, so a ticked box
// beside "Remove oat milk" is genuinely ambiguous: it could as easily read as
// "the removal is queued" or "oat milk is here, untick to drop it". It gets
// worse once the row has already run, because then UNticking is what puts the
// thing back — tick-to-delete and untick-to-restore in the same control, which
// is a double negative to hold in your head mid-conversation.
//
// So these rows say it in words. `tap` is what checking an untouched row will
// do; `done` is what a ticked one already did, plus the way back. Only removals
// get them: on an additive row ("New Chore · Water plants") a tick already
// means the obvious thing, and a line under every row would be noise.
const REMOVAL_TALENTS = {
  cancel_reminder:         { tap: "Tap to cancel it",   done: "Cancelled — untick to put it back" },
  cancel_timer:            { tap: "Tap to cancel it",   done: "Cancelled — untick to put it back" },
  delete_event:            { tap: "Tap to delete it",   done: "Deleted — untick to put it back" },
  remove_list_item:        { tap: "Tap to remove it",   done: "Removed — untick to put it back" },
  forget_ritual:           { tap: "Tap to forget it",   done: "Forgotten — untick to put it back" },
  forget_term:             { tap: "Tap to forget it",   done: "Forgotten — untick to put it back" },
  unlink_records:          { tap: "Tap to unlink them", done: "Unlinked — untick to link them again" },
  remove_chore_completion: { tap: "Tap to unmark it",   done: "Unmarked — untick to mark it again" },
  dispel:                  { tap: "Tap to dispel it",   done: "Dispelled — untick to recast it" },
};

// The line under a removal row saying what its checkbox does right now, or null
// when the row isn't one / isn't live. An executed row only earns one if it can
// actually be unticked — otherwise it would promise a way back that the ✓ and
// the locked box have already ruled out.
//
// A row may carry its own `{tap, done}` pair, for the same reason the chip can
// be overridden: the talent's words describe the mechanism ("Tap to remove it"),
// and on a checklist the person is ticking something OFF — the item leaving the
// list is the consequence, not what they think they're doing.
//
// Exported so it can be tested without a DOM.
export function removalHint(talentName, { status, dispellable, override } = {}) {
  const words = override || REMOVAL_TALENTS[talentName];
  if (!words) return null;
  if (status === "executed") return dispellable ? words.done : null;

  return status === "pending" ? words.tap : null;
}

// The line under a row saying what its tick DID. One slot, three sources, most
// specific first.
//
// This is where the receipt lives now. It used to be a message of its own
// posted under the card, which meant a checklist worked through one box at a
// time produced one bubble per box, each saying what the row directly above it
// already said. The row ticks, locks,
// wears a ✓; repeating that in a broadcast is telling somebody something they
// are looking at.
//
// The hint wins over the receipt where there is one, because it says what the
// tick MEANS on a list ("Done - untick to put it back") and the receipt would
// only say the mechanism again. Where there is no hint the receipt is the whole
// news: "Added Shower to Rockster160 ✓" carries which list, and the row's label
// is just "Shower".
//
// Exported so it can be tested without a DOM.
export function rowNote(btn, { status, dispellable } = {}) {
  const hint = removalHint(btn?.talent_name, {
    status,
    dispellable,
    override: btn?.hint,
  });
  const receipt = status === "executed" ? (btn?.receipt || "").trim() : "";

  // BOTH, unless the row is a REMOVAL — and the removal is the whole reason the
  // hint ever won this slot on its own.
  //
  // On a removal the receipt restates the hint: "Removed Pickup Whisper Dinner
  // ✓" under "Removed — untick to put it back" says the same word twice. Nowhere
  // else does it. The job-mail rows are not removals; they borrow this slot
  // because it is the only one on a row that renders markdown, and for them the
  // receipt is news the hint CANNOT carry — the hearth row did not exist when the
  // hint was written, so only the receipt can name it and link to it.
  //
  // Keyed on REMOVAL_TALENTS rather than on "did the row bring its own hint",
  // because the before-bed checklist overrides the hint on a removal talent and
  // would have got the duplication back.
  //
  // Rocco, 2 Oct: *"after clicking the track/acknowledge checkbox it no longer
  // shows a link to the email. It should show a link to the email and/or the
  // interview page so that I can open it and take a look/merge/update them."*
  // A ticked row was a dead end at exactly the moment he had somewhere to go —
  // two rows for one application, needing a merge, and no way in from the card
  // that had just made the second one.
  if (receipt && hint && !REMOVAL_TALENTS[btn?.talent_name]) return `${receipt} — ${hint}`;
  if (hint) return hint;
  if (receipt) return receipt;
  if (status === "dispelled") return (btn?.dispel_note || "").trim() || null;

  return null;
}

// The row IS a <label>, so a click anywhere inside it toggles the checkbox —
// and on an executed, dispellable row that toggle DISPELS what the row did. Opening
// the link a receipt offers would therefore delete the note it is pointing at.
//
// Cancelling the click is what stops the label activating (that forwarding is
// the click's default action, not propagation), so the navigation has to be
// made to happen by hand.
function linkifyWithoutTicking(el) {
  el.querySelectorAll("a").forEach((a) => {
    a.addEventListener("click", (e) => {
      e.preventDefault();
      e.stopPropagation();
      openOutside(a.href);
    });
  });
}

// Render (or re-render) into a container element. Container is expected
// to sit inside the message bubble, cleared each call so per-row state
// updates don't leave stale nodes.
export function renderMultiSelect(container, message) {
  const meta = message?.metadata || {};
  if (!meta.multi_select) return false;
  const buttons = Array.isArray(meta.buttons) ? meta.buttons : [];
  if (buttons.length === 0) return false;

  // "manage" = a live management list (the reminders list): each row is an
  // existing thing with a trailing × to remove it (not a checkbox to run a
  // proposed action). Separate layout so the two never blur together.
  if (meta.select_mode === "manage") return renderManageList(container, message);

  const requestId = meta.action_request_id;
  // "confirm" = pick-any with a Send button (a relayed select-all question);
  // otherwise each check fires immediately (Familiar proposals, pick-one).
  const confirmMode = meta.select_mode === "confirm";
  // A stale checklist can't run — the server rejects the tap. Detect expiry
  // here so we render those rows disabled instead of letting the person tap
  // into a silent nothing.
  const expiresAt = meta.action_expires_at ? Date.parse(meta.action_expires_at) : NaN;
  const expired = Number.isFinite(expiresAt) && Date.now() > expiresAt;
  const listCard = meta.source === "list_checklist" && !confirmMode;

  container.innerHTML = "";
  container.classList.add("familiar-msg-multi-select");

  buttons.forEach((btn) => {
    const serverStatus = btn.status || "pending";
    // Their tap outranks a repaint that hasn't heard about it yet. See
    // IN_FLIGHT: the executor is a job, so "pending" here can simply mean the
    // answer is still on its way.
    const awaiting = !listCard && stillAwaiting(requestId, btn.id, serverStatus);
    let status = awaiting ? "working" : serverStatus;
    // A `dispelled` row on a list card is just an item back on the list.
    const listRow = listCard && !expired && ["pending", "executed", "dispelled"].includes(serverStatus);
    if (listRow) {
      status = listRowChecked(requestId, btn.id, serverStatus === "executed") ? "executed" : "pending";
    }
    // A row is "resolved" once it has been acted on. Resolved rows stay
    // checked and locked so the checkmark persists (the user's tap is a
    // permanent record, not something that vanishes on execution). Only
    // still-pending rows are live and re-triggerable.
    const resolved = RESOLVED_STATUSES.has(status);
    // Any row that ran AND came back with a way to reverse itself: shown
    // checked, and UNchecking it walks the action back. A Level-2 row arrives
    // this way (it ran the instant Familiar proposed it); a tapped Level-3 row
    // becomes it once it executes, which is what gives a removal a way back.
    // Everything else that's resolved stays locked.
    const dispellable = status === "executed" && (listRow || !!btn.dispellable);
    const dispelled = status === "dispelled";
    // A row a dispel walked back ticks on again to recast it.
    const recastable = dispelled && !listRow && !!btn.recastable;
    // A newer ask replaced this one, so it's finished with either way: locked,
    // never re-triggerable, and never dispellable — the row that replaced it owns
    // the record now, so walking this one back would delete what that one did.
    // `superseded_from` keeps whether it had actually RUN before being replaced,
    // so an executed row still reads as done rather than as never-happened.
    const superseded = status === "superseded";
    // A still-pending row on an expired action can't be run.
    const rowExpired = expired && status === "pending";
    const effectiveStatus = rowExpired ? "expired" : status;

    const row = document.createElement("label");
    row.className = "familiar-msg-action-row";
    row.dataset.status = effectiveStatus;
    row.dataset.buttonId = btn.id;
    row.dataset.talentName = btn.talent_name || "";

    const cb = document.createElement("input");
    cb.type = "checkbox";
    cb.value = btn.id;
    // executed/partial read as "on"; failed + dispelled + expired read as "off".
    // A row awaiting its answer stays on, because they put it there.
    cb.checked = awaiting
      ? true
      : superseded
        ? btn.superseded_from === "executed"
        : resolved && status !== "failed";
    // Resolved/dispelled/superseded rows are locked; only a still-live pending row
    // (or a dispellable executed one, or a recastable dispelled one) stays
    // toggleable. An expired row stays tappable — but tapping REISSUES it (see
    // below) rather than running the stale one. One mid-flight is locked so a
    // second tap can't double-fire it.
    // A cancelled one was passed over or skipped, so it's done too.
    const locked = (resolved || dispelled || status === "cancelled") && !dispellable && !recastable;
    cb.disabled = awaiting || superseded || locked;
    if (listRow) {
      cb.addEventListener("change", () => toggleListRow(requestId, cb));
    } else if (awaiting) {
      // Nothing to bind: it's already doing the thing.
    } else if (rowExpired) {
      // Tapping a stale row reissues it as a fresh checklist — no re-typing.
      cb.addEventListener("change", () => {
        if (cb.checked) reissueExpired(container, requestId, cb);
      });
    } else if (dispellable) {
      // Unchecking a pre-checked Level-2 row dispels it.
      cb.addEventListener("change", () => {
        if (!cb.checked) dispelRow(container, requestId, cb);
      });
    } else if (recastable) {
      cb.addEventListener("change", () => {
        if (cb.checked) recastRow(container, requestId, cb);
      });
    } else if (!locked && !dispelled && !superseded && !confirmMode) {
      // Checking a pending row IS the confirmation — fire it immediately.
      // Exception: confirm mode collects a set and submits once via the Send
      // button below, so checking a box there only toggles local state.
      cb.addEventListener("change", () => {
        if (cb.checked) triggerChecked(container, requestId, cb);
      });
    }
    row.appendChild(cb);

    // Body wraps [tiny-chip-on-top, label-below] so the action-kind
    // sits ABOVE the item text instead of eating horizontal space
    // beside it. The chip is intentionally tiny (~9px) since it's
    // secondary metadata, not the primary content.
    const body = document.createElement("span");
    body.className = "familiar-msg-action-body";
    const kindLabel = actionKindLabel(btn.talent_name, btn.payload, btn.kind_label);
    if (kindLabel) {
      const kind = document.createElement("span");
      kind.className = "familiar-msg-action-kind";
      kind.textContent = kindLabel;
      body.appendChild(kind);
    }
    const label = document.createElement("span");
    label.className = "familiar-msg-action-label";
    label.textContent = btn.label || `#${btn.id}`;
    body.appendChild(label);
    if (btn.sublabel) {
      const sub = document.createElement("span");
      sub.className = "familiar-msg-action-sublabel";
      sub.textContent = btn.sublabel;
      body.appendChild(sub);
    }
    // Spelled out only where a tick doesn't mean what a tick usually means.
    // Inside the row's <label>, so reading it and tapping it are the same
    // gesture and screen readers pick it up as part of the box's name.
    const hint = rowNote(btn, { status: effectiveStatus, dispellable: dispellable });
    if (hint) {
      const note = document.createElement("span");
      note.className = "familiar-msg-action-hint";
      // A receipt links the thing it wrote ("Logged Rejected on Corporate
      // Tools"), so this line is markdown rather than plain words. renderInline
      // escapes everything it doesn't render, so a removal hint — which is only
      // ever words — comes through unchanged.
      note.innerHTML = renderInline(hint);
      linkifyWithoutTicking(note);
      body.appendChild(note);
    }
    row.appendChild(body);

    const glyph = STATUS_GLYPHS[effectiveStatus];
    if (glyph) {
      const g = document.createElement("span");
      g.className = "familiar-msg-action-glyph";
      g.textContent = glyph;
      row.appendChild(g);
    }

    // A failed row is highlighted red (CSS) with the error inline AND as a
    // hover tooltip over the whole row.
    if (btn.error_message) {
      row.title = btn.error_message;
      const err = document.createElement("span");
      err.className = "familiar-msg-action-error";
      err.textContent = btn.error_message;
      row.appendChild(err);
    }

    // Replaced: say so, so a struck-through row doesn't read as a failure.
    if (superseded) {
      row.title = "A newer version of this replaced it.";
      const note = document.createElement("span");
      note.className = "familiar-msg-action-expired";
      note.textContent = "Replaced by a newer one.";
      row.appendChild(note);
    }

    // Expired: say so, and that tapping brings it back fresh.
    if (rowExpired) {
      row.title = "This expired — tap to get a fresh one.";
      const note = document.createElement("span");
      note.className = "familiar-msg-action-expired";
      note.textContent = "Expired — tap for a fresh one.";
      row.appendChild(note);
    }

    container.appendChild(row);
  });

  // What the rest of the request does once these are tapped. Only while a row
  // is still waiting: after the tap it has run, and has rows of its own.
  const then = Array.isArray(meta.then) ? meta.then : [];
  const waiting = buttons.some((b) => (b.status || "pending") === "pending");
  if (then.length > 0 && waiting && !expired) {
    const next = document.createElement("div");
    next.className = "familiar-msg-action-then";
    next.textContent = `Then: ${then.join(", ")}`;
    container.appendChild(next);
  }

  // Confirm mode: one Send button submits the whole checked set at once, so
  // the recipient can pick several options before answering. Only shown while
  // rows remain live.
  if (confirmMode) {
    const anyLive = buttons.some(
      (b) => b.status !== "cancelled" && !RESOLVED_STATUSES.has(b.status || "pending"),
    );
    if (anyLive) {
      const submit = document.createElement("button");
      submit.type = "button";
      submit.className = "familiar-msg-multi-select-submit basic";
      submit.textContent = "Send";
      submit.addEventListener("click", () =>
        submitChecked(container, requestId, submit),
      );
      container.appendChild(submit);
    }
  }

  return true;
}

// Confirm-mode submit: send every checked row's id in one POST. The server
// records the full set as the answer, marks the rows executed/cancelled, and
// broadcasts the settled checklist back. Optimistically locks the controls so
// a double-tap can't double-submit; rolls back on failure.
async function submitChecked(container, requestId, button) {
  const checkedIds = Array.from(
    container.querySelectorAll('input[type="checkbox"]:checked'),
  ).map((cb) => Number(cb.value));
  if (checkedIds.length === 0) return;

  button.disabled = true;
  const boxes = container.querySelectorAll('input[type="checkbox"]');
  boxes.forEach((cb) => {
    cb.disabled = true;
  });

  try {
    await apiCall(
      `/familiar/actions/${encodeURIComponent(requestId)}/respond`,
      "POST",
      { value: checkedIds },
    );
    // Server broadcast re-renders the settled rows; nothing to touch here.
  } catch (e) {
    button.disabled = false;
    boxes.forEach((cb) => {
      const row = cb.closest(".familiar-msg-action-row");
      if (!row || !RESOLVED_STATUSES.has(row.dataset.status)) cb.disabled = false;
    });
    console.warn("[familiar] relay answer submit failed", e);
  }
}

// Tapping an EXPIRED row reissues it. POSTs { reissue: id }; the server rebuilds
// the proposal as a fresh, tappable checklist on a NEW message. This stale row
// stays put (its checkbox just acts as the button), so we roll it back.
async function reissueExpired(container, requestId, cb) {
  const id = Number(cb.value);
  cb.disabled = true;
  const row = cb.closest(".familiar-msg-action-row");
  if (row) row.dataset.status = "working";
  try {
    await apiCall(`/familiar/actions/${encodeURIComponent(requestId)}/respond`, "POST", {
      reissue: id,
    });
    // Fresh checklist arrives as its own message; leave this one marked expired.
  } catch (e) {
    console.warn("[familiar] proposal reissue failed", e);
  } finally {
    cb.checked = false;
    cb.disabled = false;
    if (row) row.dataset.status = "expired";
  }
}

// One tick or untick on a list card. Never locks the box: a run of quick taps
// across the card each go straight out, and taps on ONE row are sent one at a
// time with only the latest state, so a tick-untick-tick ends ticked whatever
// order the requests would otherwise have landed in.
async function toggleListRow(requestId, cb) {
  const id = Number(cb.value);
  const rows = listTogglesFor(requestId);
  const entry = rows.get(id) || { sending: false };
  entry.checked = cb.checked;
  rows.set(id, entry);

  const row = cb.closest(".familiar-msg-action-row");
  if (row) {
    row.dataset.status = cb.checked ? "executed" : "pending";
    const glyph = row.querySelector(".familiar-msg-action-glyph");
    if (glyph) glyph.textContent = cb.checked ? STATUS_GLYPHS.executed : "";
  }
  if (entry.sending) return;

  entry.sending = true;
  try {
    let sent;
    do {
      sent = entry.checked;
      await apiCall(`/familiar/actions/${encodeURIComponent(requestId)}/respond`, "POST", {
        toggle:  id,
        checked: sent,
      });
    } while (entry.checked !== sent);
    // Settled, so the server's word is final again — including when the list
    // later changes somewhere else.
    rows.delete(id);
  } catch (e) {
    // Back to whatever the server last said; its next repaint shows it.
    rows.delete(id);
    if (cb.isConnected) cb.checked = !cb.checked;
    console.warn("[familiar] list row toggle failed", e);
  }
}

// Dispel a pre-checked Level-2 row (the person unchecked it). POSTs { dispel: id };
// the server reverses the action, marks the row "dispelled", and broadcasts the
// re-rendered checklist. Optimistically lock the box; roll back on failure.
async function recastRow(container, requestId, cb) {
  const id = Number(cb.value);
  cb.disabled = true;
  const row = cb.closest(".familiar-msg-action-row");
  if (row) row.dataset.status = "working";
  try {
    await apiCall(`/familiar/actions/${encodeURIComponent(requestId)}/respond`, "POST", {
      recast: id,
    });
    // Server broadcast re-renders the row as "executed" — nothing to touch here.
  } catch (e) {
    cb.checked = false;
    cb.disabled = false;
    if (row) row.dataset.status = "dispelled";
    console.warn("[familiar] proposal recast failed", e);
  }
}

async function dispelRow(container, requestId, cb) {
  const id = Number(cb.value);
  cb.disabled = true;
  const row = cb.closest(".familiar-msg-action-row");
  if (row) row.dataset.status = "working";
  try {
    await apiCall(`/familiar/actions/${encodeURIComponent(requestId)}/respond`, "POST", {
      dispel: id,
    });
    // Server broadcast re-renders the row as "dispelled" — nothing to touch here.
  } catch (e) {
    cb.checked = true;
    cb.disabled = false;
    if (row) row.dataset.status = "executed";
    console.warn("[familiar] proposal dispel failed", e);
  }
}

// Management-list layout (the reminders list). Each row shows a glyph + label
// + when, with a trailing × to remove it. A removed row strikes through and
// swaps the × for an Undo. Removal/restore POST to the SAME respond endpoint
// with { cancel: id } / { restore: id }; the server re-broadcasts the list, which
// re-renders this whole block, so success needs no local DOM patching.
function renderManageList(container, message) {
  const meta = message?.metadata || {};
  const buttons = Array.isArray(meta.buttons) ? meta.buttons : [];
  const requestId = meta.action_request_id;

  container.innerHTML = "";
  container.classList.add("familiar-msg-manage-list");

  buttons.forEach((btn) => {
    const status = btn.status || "active";
    const cancelled = status === "cancelled";
    const working = status === "working";

    const row = document.createElement("div");
    row.className = "familiar-msg-manage-row";
    row.dataset.status = status;
    row.dataset.buttonId = btn.id;

    if (btn.glyph) {
      const g = document.createElement("span");
      g.className = "familiar-msg-manage-glyph";
      g.textContent = btn.glyph;
      row.appendChild(g);
    }

    const body = document.createElement("span");
    body.className = "familiar-msg-manage-body";
    const label = document.createElement("span");
    label.className = "familiar-msg-manage-label";
    label.textContent = btn.label || `#${btn.id}`;
    body.appendChild(label);
    if (btn.sublabel) {
      const sub = document.createElement("span");
      sub.className = "familiar-msg-manage-sublabel";
      sub.textContent = btn.sublabel;
      body.appendChild(sub);
    }
    row.appendChild(body);

    const ctrl = document.createElement("button");
    ctrl.type = "button";
    ctrl.className = "familiar-msg-manage-ctrl";
    ctrl.disabled = working;
    if (cancelled) {
      ctrl.classList.add("is-restore");
      ctrl.textContent = "Undo";
      ctrl.setAttribute("aria-label", `Restore ${btn.label || "reminder"}`);
      ctrl.addEventListener("click", () => manageAction(container, requestId, btn.id, "restore", ctrl));
    } else {
      ctrl.classList.add("is-remove");
      ctrl.textContent = "×";
      ctrl.setAttribute("aria-label", `Remove ${btn.label || "reminder"}`);
      ctrl.addEventListener("click", () => manageAction(container, requestId, btn.id, "cancel", ctrl));
    }
    row.appendChild(ctrl);

    container.appendChild(row);
  });

  return true;
}

// Remove (cancel) or restore one management-list row. Optimistically
// marks the row "working"; the server broadcast re-renders the settled list.
// On failure, roll the row back to its prior state so the control is live again.
async function manageAction(container, requestId, id, kind, ctrl) {
  const row = ctrl.closest(".familiar-msg-manage-row");
  const prevStatus = row ? row.dataset.status : null;
  ctrl.disabled = true;
  if (row) row.dataset.status = "working";
  try {
    await apiCall(`/familiar/actions/${encodeURIComponent(requestId)}/respond`, "POST", {
      [kind]: Number(id),
    });
    // Broadcast re-renders the list; nothing to touch here.
  } catch (e) {
    ctrl.disabled = false;
    if (row && prevStatus) row.dataset.status = prevStatus;
    console.warn("[familiar] reminder manage failed", e);
  }
}

// Fire the currently-checked rows. Sends the FULL checked set every time
// (idempotent server-side: already-executed rows are skipped), so the
// backend runs the newly-checked one and leaves untouched rows pending and
// still tappable. Optimistically lock the row that triggered this so a
// double-tap can't double-fire; the server broadcast re-renders with the
// real ✓ / ✗ status a beat later.
async function triggerChecked(container, requestId, changedCb) {
  const checkedIds = Array.from(container.querySelectorAll('input[type="checkbox"]:checked'))
    .map((cb) => Number(cb.value));

  changedCb.disabled = true;
  const row = changedCb.closest(".familiar-msg-action-row");
  if (row) row.dataset.status = "working";
  // Held across repaints, not just on this node — the node itself is about to
  // be thrown away and rebuilt by the next broadcast.
  markInFlight(requestId, changedCb.value);

  try {
    await apiCall(`/familiar/actions/${encodeURIComponent(requestId)}/respond`, "POST", {
      value: checkedIds,
    });
    // Server broadcast re-renders each row with its executed/failed status,
    // so we don't touch the DOM here — no double-application. The row stays
    // marked in-flight until that arrives, since the executor is a job and the
    // response we just got still says "pending".
  } catch (e) {
    // Roll back the optimistic lock so the user can retry — but SAY so. A bare
    // silent uncheck reads like nothing happened (or a bug); a short note tells
    // them it didn't go through and re-tapping retries.
    clearInFlight(requestId, changedCb.value);
    changedCb.checked = false;
    changedCb.disabled = false;
    if (row) {
      row.dataset.status = "pending";
      const msg = `Couldn't do that just now${e?.message ? ` (${e.message})` : ""} — tap to try again.`;
      row.title = msg; // tooltip over the row
      row.dataset.error = "true"; // red highlight (CSS), still tappable
      let err = row.querySelector(".familiar-msg-action-error");
      if (!err) {
        err = document.createElement("span");
        err.className = "familiar-msg-action-error";
        row.appendChild(err);
      }
      err.textContent = "Couldn't do that just now — tap to try again.";
    }
    console.warn("[familiar] proposal trigger failed", e);
  }
}

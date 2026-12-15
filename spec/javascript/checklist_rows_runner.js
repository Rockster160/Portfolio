// Feeds checklist rows through the pure wording helpers of the multi-select
// card - the chip above a row, the hint under it and what fills that slot - and
// prints the results as JSON for checklist_rows_spec.rb. No DOM.
import {
  actionKindLabel,
  removalHint,
  rowNote,
} from "../../app/javascript/src/pages/familiar/message_actions/multi_select.js";

const out = {};

// ---- the chip above a row -------------------------------------------------
// An agenda item's kind decides its label, defaulting to an event.
out.label = {
  add_task:      actionKindLabel("add_agenda_item", { kind: "task" }) ?? null,
  edit_task:     actionKindLabel("edit_agenda_item", { kind: "task" }) ?? null,
  add_event:     actionKindLabel("add_agenda_item", { kind: "event" }) ?? null,
  add_invocation: actionKindLabel("add_agenda_item", { kind: "invocation" }) ?? null,
  add_no_kind:   actionKindLabel("add_agenda_item", {}) ?? null,
  log_event:     actionKindLabel("log_event", {}) ?? null,
  remove_item:   actionKindLabel("remove_list_item", {}) ?? null,
  unknown:       actionKindLabel("some_future_talent", {}) ?? null,
  // A row's own label: `null` turns the chip off, a string replaces it.
  override_off:       actionKindLabel("remove_list_item", {}, null) ?? null,
  override_replaced:  actionKindLabel("remove_list_item", {}, "Before Bed") ?? null,
  override_unknown:   actionKindLabel("some_future_talent", {}, "Bedtime") ?? null,
};

// ---- a row that hasn't been tapped ---------------------------------------
out.pending = {
  cancel_reminder:         removalHint("cancel_reminder", { status: "pending" }),
  delete_event:            removalHint("delete_event", { status: "pending" }),
  remove_list_item:        removalHint("remove_list_item", { status: "pending" }),
  forget_ritual:           removalHint("forget_ritual", { status: "pending" }),
  forget_term:             removalHint("forget_term", { status: "pending" }),
  unlink_records:          removalHint("unlink_records", { status: "pending" }),
  remove_chore_completion: removalHint("remove_chore_completion", { status: "pending" }),
  cancel_timer:            removalHint("cancel_timer", { status: "pending" }),
  dispel:                  removalHint("dispel", { status: "pending" }),
};

// ---- a row that already ran and can still be walked back -----------------
out.executed_dispellable = {
  cancel_reminder:         removalHint("cancel_reminder", { status: "executed", dispellable: true }),
  delete_event:            removalHint("delete_event", { status: "executed", dispellable: true }),
  remove_list_item:        removalHint("remove_list_item", { status: "executed", dispellable: true }),
  unlink_records:          removalHint("unlink_records", { status: "executed", dispellable: true }),
  remove_chore_completion: removalHint("remove_chore_completion", { status: "executed", dispellable: true }),
};

// ---- everything that earns no line ---------------------------------------
out.silent = {
  // Ticking an additive row already means the obvious thing.
  log_event:          removalHint("log_event", { status: "pending" }),
  complete_chore:     removalHint("complete_chore", { status: "executed", dispellable: true }),
  add_list_item:      removalHint("add_list_item", { status: "pending" }),
  create_chore:       removalHint("create_chore", { status: "pending" }),
  unknown_talent:       removalHint("some_future_talent", { status: "pending" }),
  // Ran, but there's no way back — the box is locked, so promising an untick
  // would be a lie.
  executed_locked:    removalHint("delete_event", { status: "executed", dispellable: false }),
  // Finished one way or another; the strike-through and glyph carry these.
  dispelled:          removalHint("delete_event", { status: "dispelled" }),
  failed:             removalHint("delete_event", { status: "failed" }),
  expired:            removalHint("delete_event", { status: "expired" }),
  superseded:         removalHint("delete_event", { status: "superseded" }),
  working:            removalHint("delete_event", { status: "working" }),
  // Called with nothing at all, the way a row with no talent_name arrives.
  no_options:         removalHint("delete_event"),
  no_talent:            removalHint(undefined, { status: "pending" }),
};

// ---- a row that brought its own words -------------------------------------
// A before-bed card is every row the same talent, and "Tap to remove it"
// describes the mechanism rather than what the person is doing.
const CHECK_OFF = { tap: "Tap when it's done", done: "Done - untick to put it back" };

out.override = {
  pending:   removalHint("remove_list_item", { status: "pending", override: CHECK_OFF }),
  executed:  removalHint("remove_list_item", { status: "executed", dispellable: true, override: CHECK_OFF }),
  // Locked and finished rows still get nothing — the override says the words,
  // never when they apply.
  locked:    removalHint("remove_list_item", { status: "executed", dispellable: false, override: CHECK_OFF }),
  dispelled: removalHint("remove_list_item", { status: "dispelled", override: CHECK_OFF }),
  // A talent with no words of its own can be given some.
  additive:  removalHint("log_event", { status: "pending", override: CHECK_OFF }),
};

// ---- the one slot under a row, and what wins it ---------------------------
const CHECKED_OFF = {
  talent_name: "remove_list_item",
  receipt: "Removed Pickup Whisper Dinner ✓",
  hint: CHECK_OFF,
};
const ADDED = { talent_name: "add_agenda_item", receipt: "Added Shower to Rockster160 ✓" };

out.note = {
  // The hint says what the tick MEANS on a list; the receipt would only say the
  // mechanism over again.
  hint_beats_receipt: rowNote(CHECKED_OFF, { status: "executed", dispellable: true }),
  // No hint, so the receipt is the whole news - and it carries which list,
  // where the row's own label is just "Shower".
  receipt_when_no_hint: rowNote(ADDED, { status: "executed" }),
  // Nothing has happened yet, so there is nothing to report.
  pending_says_nothing: rowNote(ADDED, { status: "pending" }),
  // A talent that declined a receipt leaves the ✓ to say it.
  quiet_talent: rowNote({ talent_name: "log_event" }, { status: "executed" }),
  dispelled: rowNote({ talent_name: "log_event", dispel_note: "Dispelled - unmarked Dishes" }, { status: "dispelled" }),
  failed: rowNote(ADDED, { status: "failed" }),
  // A row with no talent and no words at all still has to answer.
  empty: rowNote({}, { status: "executed" }),
  nothing: rowNote(undefined, { status: "executed" }),
};

// ---- a hint carrying a LINK ----------------------------------------------
// A job-mail row offers the email it is about, before and after the tap. This
// is the only slot on a row that renders markdown: the sublabel is set with
// textContent because it holds a sender's own words.
const MAIL = {
  tap: "[Read the email](https://ardesian.com/emails/51803) - tapping files it and clears it from the inbox",
  done: "[The mail](https://ardesian.com/emails/51803) is tagged for you to clear - untick to take the note back",
};

out.mail = {
  // Before the tap: the link is the point, and it has to survive to the row.
  pending: removalHint("add_job_note", { status: "pending", override: MAIL }),
  // After: different words, and still a way back to the mail.
  executed: removalHint("add_job_note", { status: "executed", dispellable: true, override: MAIL }),
  // add_job_note is not a removal talent, so without the override it says nothing.
  without_override: removalHint("add_job_note", { status: "pending" }),
  // Both: the receipt links the board row it just wrote, the hint the mail.
  note: rowNote({ talent_name: "add_job_note", receipt: "Logged Rejected on [Corporate Tools](https://ardesian.com/interviews/88) ✓", hint: MAIL },
    { status: "executed", dispellable: true }),
};

console.log(JSON.stringify(out));

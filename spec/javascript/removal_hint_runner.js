// Feeds every (talent, status) pair through removalHint and prints the results as
// JSON for removal_hint_spec.rb. No DOM — the wording is a pure function.
import {
  removalHint,
  rowNote,
} from "../../app/javascript/src/pages/familiar/message_actions/multi_select.js";

const out = {};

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
// The receipt used to be a message of its own posted under the card, which on a
// checklist worked through one box at a time meant one bubble per box.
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
// A job-mail row offers the email it is about, so the beat can be decided by
// reading it rather than by trusting the summary. This is the only slot on a
// row that renders markdown - the sublabel is set with textContent, on purpose,
// because it holds a sender's own words.
//
// AND IT STILL CARRIES ONE AFTER THE TAP. This used to read "Filed, and the
// mail archived" - no link, and because a hint beat the receipt it also hid the
// receipt's link to the board row. A ticked row was a dead end at the one
// moment he had somewhere to go.
const MAIL = {
  tap: "[Read the email](https://ardesian.com/emails/51803) - tapping files it and clears it from the inbox",
  done: "[The mail](https://ardesian.com/emails/51803) is tagged for you to clear - untick to take the note back",
};

out.mail = {
  // Before the tap: the link is the point, and it has to survive to the row.
  pending: removalHint("add_job_note", { status: "pending", override: MAIL }),
  // After: different words, and still a way back to the mail.
  executed: removalHint("add_job_note", { status: "executed", dispellable: true, override: MAIL }),
  // add_job_note is not a removal talent, so without the override it says nothing
  // at all - which is what it did before any of this.
  without_override: removalHint("add_job_note", { status: "pending" }),
  // BOTH now. The receipt names the board row it just wrote and links it; the
  // hint names the mail. Only a row that brought its own hint gets this - a
  // removal row's receipt really would only repeat its hint.
  note: rowNote({ talent_name: "add_job_note", receipt: "Logged Rejected on [Corporate Tools](https://ardesian.com/interviews/88) ✓", hint: MAIL },
    { status: "executed", dispellable: true }),
};

console.log(JSON.stringify(out));

// Drives the Hearth's press queue through an outage, a refusal and a dismissal,
// and prints what it kept and sent at each step, as JSON for hearth_queue_spec.rb.
//
// Storage, the clock and the network are all handed in, so nothing here waits
// on a real timer: a retry is recorded and run by hand.

import { createHearthQueue } from "../../app/javascript/src/pages/familiar/hearth_queue.js";

const store = {};
const storage = {
  getItem: (k) => store[k] ?? null,
  setItem: (k, v) => { store[k] = String(v); },
  removeItem: (k) => { delete store[k]; },
};

let nowMs = Date.parse("2026-12-16T12:00:00Z");
let clockTick = 0;
const clock = () => {
  clockTick += 1;
  return { at: new Date(nowMs).toISOString(), elapsed_ms: 1000 * clockTick, boot_id: "boot-1", trusted: false };
};

const sent = [];
let answer = () => { throw new Error("offline"); };
const retries = [];
const done = [];

function makeQueue() {
  return createHearthQueue({
    key: "hearth.queue.test",
    storage,
    now: () => nowMs,
    clock,
    online: () => true,
    setTimer: (fn) => { retries.push(fn); return retries.length; },
    send: async (entry) => {
      sent.push(entry);
      return answer(entry);
    },
    onDone: (entry, data, ok) => done.push({ kind: entry.kind, ok }),
  });
}

const out = {};
let queue = makeQueue();

// ---- an outage that outlasts any expiry ------------------------------------
await queue.enqueue({ kind: "spell", item_id: "7", requests: [{ url: "/spell/7", method: "POST", body: {} }] });
await queue.enqueue({ kind: "complete", item_id: "3", requests: [{ url: "/chore/3", method: "POST", body: { client_mutation_id: "given" } }] });
out.kept_while_offline = queue.entries().map((e) => e.kind);
out.stamped = queue.entries()[0].requests[0].body;
out.caller_id_kept = queue.entries()[1].requests[0].body.client_mutation_id;

// A day later, after a reload.
nowMs += 24 * 60 * 60 * 1000;
queue = makeQueue();
sent.length = 0;
answer = () => ({ ok: true, data: { fine: true } });
await queue.flush();
out.sent_after_a_day = sent.map((e) => e.kind);
out.sent_clock = sent[0]?.requests[0].body.client_sent_clock ?? null;
out.pressed_clock_unchanged = sent[0]?.requests[0].body.client_pressed_at?.elapsed_ms === 1000;
out.left_after_landing = queue.all().length;

// ---- the server turns one down ---------------------------------------------
answer = (entry) => (entry.kind === "ritual" ? { ok: false, reason: "That ritual is gone" } : { ok: true });
await queue.enqueue({ kind: "ritual", item_id: "9", requests: [{ url: "/ritual/9", method: "POST" }] });
await queue.enqueue({ kind: "credit", item_id: "4", requests: [{ url: "/credit/4", method: "POST" }] });
out.after_refusal = queue.all().map((e) => ({ kind: e.kind, failed: !!e.failed, reason: e.reason ?? null }));
out.entries_hide_failed = queue.entries().length;
sent.length = 0;
await queue.flush();
out.failed_not_resent = sent.length;

// ---- dismissing it ----------------------------------------------------------
out.dismissed = queue.remove(queue.all()[0].qid);
out.after_dismiss = queue.all().length;

process.stdout.write(JSON.stringify(out));

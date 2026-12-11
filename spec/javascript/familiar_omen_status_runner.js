// Feeds omen states through the real label builder and prints the results as
// JSON for familiar_omen_status_spec.rb. No DOM — omenStatusLabel is pure, and the
// clock formatter is handed in.
import { omenStatusLabel } from "../../app/javascript/src/pages/familiar/omen_status.js";

// Stands in for the app's own formatTime: any ISO in, a readable clock out, and
// "" for a missing one — which is the case that decides half the branches here.
const fmt = (iso) => (iso ? "5:04 PM" : "");

const { omenRowLabel, omenRowText, overflowLabel, MAX_ROWS } = await import(
  "../../app/javascript/src/pages/familiar/omen_strip.js"
);

const out = {};

out.open_once = omenStatusLabel({ status: "open", count: 1 });
out.open_no_count = omenStatusLabel({ status: "open" });
out.open_repeated = omenStatusLabel({
  status: "open",
  count: 3,
  last_raised_at: "2026-09-10T17:04:00Z",
}, fmt);
out.open_repeated_no_clock = omenStatusLabel({ status: "open", count: 3 }, fmt);
out.resolved = omenStatusLabel({
  status: "resolved",
  count: 3,
  resolved_at: "2026-09-10T17:12:00Z",
}, fmt);
out.resolved_no_clock = omenStatusLabel({ status: "resolved" }, fmt);
out.dismissed = omenStatusLabel({
  status: "dismissed",
  count: 2,
  resolved_at: "2026-09-10T17:12:00Z",
}, fmt);
out.missing = omenStatusLabel(undefined, fmt);
out.not_an_alert = omenStatusLabel("gate", fmt);
// The count arrives off jsonb and has been a string before now.
out.count_as_string = omenStatusLabel({ status: "open", count: "4" }, fmt);

// ---- the pinned strip -----------------------------------------------------
// One row per open condition, which is also the answer to "can several be
// outstanding at once": they stack, and each is let go of on its own.
out.row = {
  once: omenRowLabel({ body: "The gate is open", count: 1 }),
  repeated: omenRowLabel({ body: "The gate is open", count: 4 }),
  no_count: omenRowLabel({ body: "The gate is open" }),
  blank: omenRowLabel({}),
  nothing: omenRowLabel(undefined),
  // A job omen links the application it is about: the bubble is where that is
  // useful, and a row is a label rather than a document.
  linked: omenRowLabel({
    body: "Send availability: [Reserv](https://ardesian.com/interviews/109)",
  }),
  linked_counted: omenRowLabel({
    body: "Take-home to do: [Acme](https://ardesian.com/interviews/3)",
    count: 2,
  }),
  two_links: omenRowText("[one](http://a.test) then [two](http://b.test)"),
  // Brackets that are not a link are somebody's words and stay as they are.
  not_a_link: omenRowText("The gate [north] is open"),
};

// Two drawn, the rest a count. Scrolling a strip pinned over the pet put a
// native scrollbar down his side, which was worse than the problem.
out.overflow = {
  max_rows: MAX_ROWS,
  none: overflowLabel(1),
  exactly_full: overflowLabel(2),
  one_over: overflowLabel(3),
  many: overflowLabel(9),
  zero: overflowLabel(0),
};

process.stdout.write(JSON.stringify(out, null, 2));

// Builds recurring-schedule phantoms with the real JS expander
// (recurrence.js#buildPhantom) and prints the attributes the calendar reads off
// them, as JSON for agenda_recurrence_phantom_spec.rb.
const path = require("path");

const Recurrence = require(path.resolve(
  __dirname, "..", "..", "app", "javascript", "src", "agenda_store", "recurrence.js",
));

// The store hands buildPhantom a local-epoch helper. Pinned to UTC here: every
// assertion compares two epochs that went through the same helper.
function localEpoch(dateISO, timeHHMM) {
  const [h, m] = String(timeHHMM || "00:00").split(":").map(Number);
  return Math.floor(Date.UTC(
    Number(dateISO.slice(0, 4)),
    Number(dateISO.slice(5, 7)) - 1,
    Number(dateISO.slice(8, 10)),
    h || 0, m || 0, 0,
  ) / 1000);
}

const agenda = { id: 1, source: "local", color: "#0160FF", name: "Personal" };
const attrsOf = (schedule, dateISO) => (
  Recurrence.buildPhantom(
    { agenda_id: 1, kind: "event", starts_on: "2026-06-21", ...schedule },
    dateISO,
    { localEpoch, agenda },
  ).presentation_attrs
);

console.log(JSON.stringify({
  single_day_all_day: attrsOf(
    { id: 42, name: "Tela's Birthday", start_time: "00:00", duration_minutes: 1440, all_day: true },
    "2026-06-21",
  ),
  three_day_all_day: attrsOf(
    { id: 43, name: "Trip", start_time: "00:00", duration_minutes: 4320, all_day: true },
    "2026-06-21",
  ),
  timed: attrsOf(
    { id: 44, name: "1pm Meeting", start_time: "13:00", duration_minutes: 60, all_day: false },
    "2026-06-21",
  ),
  full_travel_chain: attrsOf(
    {
      id: 113, name: "Costco run", start_time: "10:00", duration_minutes: 60, all_day: false,
      starts_on: "2026-06-22",
      arrive_early_minutes: 5,
      metadata: {
        travel: {
          travel_minutes:       15,
          location_address:     "13123 S 5600 W, Herriman, UT 84096",
          travel_from:          "Home St",
          travel_from_kind:     "home",
          chain_predecessor_id: 99,
          chain_successor_id:   100,
          chain_prev_end_at:    1234,
          leave_at:             5678,
        },
      },
    },
    "2026-06-29",
  ),
  // The return-home minutes are mirrored onto the schedule, but the arrival
  // is per occurrence, so each phantom has to work out its own.
  return_home_baseline: attrsOf(
    {
      id: 115, name: "Yoga", start_time: "17:00", duration_minutes: 60, all_day: false,
      starts_on: "2026-06-22",
      metadata: {
        travel: {
          travel_from: "Home St", travel_from_kind: "home", travel_minutes: 12,
          post_travel_to_kind: "home", post_travel_minutes: 12, post_travel_seconds: 720,
        },
      },
    },
    "2026-06-24",
  ),
  no_metadata: attrsOf(
    {
      id: 114, kind: "task", name: "Standup", start_time: "09:00", duration_minutes: 15,
      all_day: false, starts_on: "2026-06-22",
    },
    "2026-06-23",
  ),
}));

// Calls the agenda row renderer's pure helpers - the travel band, the leave-by
// time and the synthetic "leave for" marker - and prints what they return, as
// JSON for agenda_item_renderer_spec.rb.
const path = require("path");

const R = require(path.resolve(
  __dirname, "..", "..", "app", "javascript", "src", "agenda_renderer", "item_renderer.js",
));

const DAY = 86400;
// Any fixed epoch: the day deltas are exact 24h steps, so the zone doesn't matter.
const START = 1_750_000_000;
const COFFEE = "Lucky Ones Coffee";

const band = (attrs) => R.travelBand(attrs);

console.log(JSON.stringify({
  band: {
    no_location:       band({ "arrive-early-minutes": 5, "travel-minutes": 0, location: "" }),
    location_added:    band({ "arrive-early-minutes": 5, "travel-minutes": 0, location: COFFEE }),
    url_location:      band({
      "arrive-early-minutes": 5, "travel-minutes": 0, location: "https://meet.google.com/bzy-xcsh-bkj",
    }),
    drive_no_location: band({ "arrive-early-minutes": 5, "travel-minutes": 12, location: "" }),
    both:              band({ "arrive-early-minutes": 10, "travel-minutes": 12, location: "Rowley's Red Barn" }),
    explicit_zero:     band({ "arrive-early-minutes": 0, "travel-minutes": 0, location: COFFEE }),
    travel_none:       band({ "arrive-early-minutes": 5, "travel-minutes": 0, location: COFFEE, "travel-by": "none" }),
    travel_walk:       band({ "arrive-early-minutes": 5, "travel-minutes": 0, location: COFFEE, "travel-by": "walk" }),
  },
  leave: {
    derive_visible: R.deriveLeave({
      "start-at": START, "travel-minutes": 12, "arrive-early-minutes": 5, location: "Clinic",
    }),
    derive_no_band: R.deriveLeave({
      "start-at": START, "travel-minutes": 0, "arrive-early-minutes": 0, location: "",
    }),
    suffix_same: R.leaveDaySuffix(START, START),
    suffix_prev: R.leaveDaySuffix(START - DAY, START),
    suffix_two:  R.leaveDaySuffix(START - (2 * DAY), START),
    marker:      R.makeLeaveMarker(
      { id: 1058, presentation_attrs: { "item-id": "1058", name: "Soccer game", "start-at": START } },
      START - DAY,
      "2025-06-15",
    ),
    is_marker_true:  R.isLeaveMarker({ marker: true }),
    is_marker_attrs: R.isLeaveMarker({ presentation_attrs: { marker: "leave" } }),
    is_marker_false: R.isLeaveMarker({ presentation_attrs: { name: "x" } }),
  },
}));

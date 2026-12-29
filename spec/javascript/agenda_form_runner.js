// Runs the agenda's form checks and wording, and prints the answers as JSON for
// agenda_form_spec.rb.
process.env.TZ = "America/Denver";
const path = require("path");
const SRC = path.resolve(__dirname, "..", "..", "app", "javascript", "src", "agenda");
const { formProblem } = require(path.join(SRC, "form_check.js"));
const { whenWords, seriesWords, lastDayOf, laterDayWords, isOnDay } = require(path.join(SRC, "event_words.js"));

const NOW = new Date("2027-01-05T08:20:00");
const at = (text) => new Date(text).getTime() / 1000;
const form = (changes = {}) => formProblem(Object.assign({
  name: "Dinner", kind: "event", allDay: false, date: "2027-01-05", startTime: "18:00",
  endDate: "2027-01-05", endTime: "19:00", repeats: false, series: null,
}, changes))?.message || null;
const series = (changes) => form({
  repeats: true,
  series:  Object.assign({ freq: "weekly", by_day: ["tue"], by_month_day: [], interval: 1, end: "never" }, changes),
});
const item = (start_at, end_at, kind = "event") => ({ kind, start_at: at(start_at), end_at: at(end_at) });
const trip = item("2027-01-05T09:00", "2027-01-07T16:00");
const party = item("2027-01-05T21:00", "2027-01-06T01:00");

process.stdout.write(JSON.stringify({
  problems: {
    fine:            form(),
    no_name:         form({ name: "  " }),
    no_day:          form({ date: "" }),
    ends_first:      form({ endDate: "2027-01-04" }),
    ends_same_day:   form({ endTime: "17:00" }),
    past_midnight:   form({ endDate: "2027-01-06", endTime: "01:00" }),
    task:            form({ kind: "task", endDate: "", endTime: "" }),
    all_day:         form({ allDay: true, startTime: "", endTime: "" }),
    weekly:          series({}),
    weekly_no_day:   series({ by_day: [] }),
    monthly_no_day:  series({ freq: "monthly" }),
    no_last_day:     series({ end: "until", until: "" }),
    last_day_before: series({ end: "until", until: "2027-01-01" }),
    no_count:        series({ end: "count", count: NaN }),
  },
  when: {
    timed:     whenWords({ startAt: at("2027-01-05T18:00"), endAt: at("2027-01-05T19:30"), kind: "event" }, NOW),
    task:      whenWords({ startAt: at("2027-01-05T18:00"), endAt: at("2027-01-05T18:15"), kind: "task" }, NOW),
    days_long: whenWords({ startAt: trip.start_at, endAt: trip.end_at, kind: "event" }, NOW),
    next_year: whenWords({ startAt: at("2028-02-01T00:00"), allDay: true, kind: "event" }, NOW),
  },
  series: {
    weekly:  seriesWords({ freq: "weekly", by_day: ["tue"], starts_on: "2027-01-05", until_on: "2027-03-02" }, NOW),
    unnamed: seriesWords({ freq: "monthly", starts_on: "2027-01-05" }, NOW),
    unknown: seriesWords(null, NOW),
  },
  last_day: { trip: lastDayOf(trip), party: lastDayOf(party) },
  on_day: {
    trip:    ["2027-01-04", "2027-01-05", "2027-01-06", "2027-01-07", "2027-01-08"].filter((day) => isOnDay(trip, day)),
    party:   ["2027-01-05", "2027-01-06"].filter((day) => isOnDay(party, day)),
    all_day: ["2027-01-04", "2027-01-05", "2027-01-06", "2027-01-07"].filter((day) => (
      isOnDay({ start_at: at("2027-01-05T00:00"), end_at: at("2027-01-07T00:00"), all_day: true }, day)
    )),
  },
  later: ["2027-01-05", "2027-01-06", "2027-01-07"].map((day) => laterDayWords(trip, day)),
}));

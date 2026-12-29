// How a date, a time and a repeating rule read, wherever the calendar says them.

const { repeatWords } = require("./quick_add_parser");

function isoDate(date) {
  const pad = (n) => String(n).padStart(2, "0");
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}`;
}

// "Tue, Jan 5", with the year once it isn't this one.
function dayWords(date, now = new Date()) {
  const options = { weekday: "short", month: "short", day: "numeric" };
  if (date.getFullYear() !== now.getFullYear()) options.year = "numeric";
  return date.toLocaleDateString(undefined, options);
}

function clockWords(date) {
  const hours = date.getHours();
  return `${hours % 12 || 12}:${String(date.getMinutes()).padStart(2, "0")}${hours >= 12 ? "pm" : "am"}`;
}

// When an event is, all of it. Times are epoch seconds; `lastDay` is an all-day event's last day.
function whenWords({ startAt, endAt, lastDay, allDay, kind }, now = new Date()) {
  if (!startAt) return "";
  const start = new Date(Number(startAt) * 1000);
  if (allDay) {
    const last = new Date(Number(lastDay || startAt) * 1000);
    const days = isoDate(last) === isoDate(start) ? dayWords(start, now) : `${dayWords(start, now)} – ${dayWords(last, now)}`;
    return `${days} · All day`;
  }
  const from = `${dayWords(start, now)} · ${clockWords(start)}`;
  if (kind !== "event" || !endAt) return from;
  const end = new Date(Number(endAt) * 1000);
  if (isoDate(end) === isoDate(start)) return `${from} – ${clockWords(end)}`;
  return `${from} – ${dayWords(end, now)} · ${clockWords(end)}`;
}

// The hour the calendar's day turns over: what runs past midnight but ends before it is still the
// night before.
const DAY_START_HOUR = 3;

// The last day a timed event is on.
function lastDayOf(item) {
  const first = isoDate(new Date(item.start_at * 1000));
  if (item.kind !== "event" || !item.end_at || item.end_at <= item.start_at) return first;
  const end = new Date(item.end_at * 1000);
  if (end.getHours() * 60 + end.getMinutes() <= DAY_START_HOUR * 60) end.setDate(end.getDate() - 1);
  const last = isoDate(end);
  return last > first ? last : first;
}

// Whether an item is on a day, any of the days it covers. An all-day event ends at the midnight
// after its last one.
function isOnDay(item, date) {
  const first = isoDate(new Date(item.start_at * 1000));
  if (!item.all_day) return first <= date && date <= lastDayOf(item);
  const last = isoDate(new Date(Math.max(item.start_at, (item.end_at || item.start_at) - 1) * 1000));
  return first <= date && date <= last;
}

// How an event that started on an earlier day reads on `date`: "until 4:00pm" on its last day,
// "All day" on one it covers whole, and null on the day it starts.
function laterDayWords(item, date) {
  if (item.all_day || !item.end_at || isoDate(new Date(item.start_at * 1000)) >= date) return null;
  const end = new Date(item.end_at * 1000);
  return isoDate(end) === date ? `until ${clockWords(end)}` : "All day";
}

// A series as the store or a row's data-schedule has it: "Every Tuesday, until Fri, Mar 5".
function seriesWords(series, now = new Date()) {
  if (!series?.freq || !series.starts_on) return "Repeats";
  const [year, month, day] = series.starts_on.split("-").map(Number);
  const first = new Date(year, month - 1, day);
  const { freq, interval, unit, by_set_pos } = series;
  const list = (value, otherwise) => (value?.length ? value : [otherwise]);
  const recurrence = { freq, interval: Number(interval) || 1, unit: unit || "day", by_set_pos };
  recurrence.by_day = list(series.by_day, ["sun", "mon", "tue", "wed", "thu", "fri", "sat"][first.getDay()]);
  recurrence.by_month_day = list(series.by_month_day, first.getDate()).map(Number);
  // A custom month rule by weekday says the same thing a monthly one does.
  if (freq === "custom" && unit === "month" && by_set_pos && recurrence.interval === 1) recurrence.freq = "monthly";
  const words = repeatWords({ recurrence, starts_on: series.starts_on });
  if (!series.until_on) return words;
  return `${words}, until ${dayWords(new Date(`${series.until_on}T12:00:00`), now)}`;
}

module.exports = { dayWords, whenWords, seriesWords, lastDayOf, isOnDay, laterDayWords };

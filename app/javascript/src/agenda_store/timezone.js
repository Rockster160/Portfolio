// Convert wall-clock (date + time) in an IANA timezone into a UTC epoch
// (seconds). Standard Date math always uses the host browser's zone, so
// for a user whose device timezone differs from their account timezone
// (travelling, server-set TZ, etc.) we need an explicit converter.
//
// The recurrence expander hands "2026-06-17" + "14:30" + "America/Denver"
// here, and the FE renderer pipes the result straight through the same
// epoch-second pipeline materialized AgendaItems use — no double zone
// translation downstream.
//
// Strategy: ask Intl.DateTimeFormat what the zone's offset is a day before and a day after the
// wall time. When they agree, that's the offset. When they don't, the clocks change in between,
// and the wall time is read with whichever offset was really in force then.

const formatters = new Map();
function formatterFor(ianaTz) {
  if (!formatters.has(ianaTz)) {
    formatters.set(ianaTz, new Intl.DateTimeFormat("en-US", {
      timeZone: ianaTz,
      hour12: false,
      year: "numeric", month: "2-digit", day: "2-digit",
      hour: "2-digit", minute: "2-digit", second: "2-digit",
    }));
  }
  return formatters.get(ianaTz);
}

// How far the zone is ahead of UTC at an instant, in ms.
function offsetAt(utcMs, ianaTz) {
  const map = {};
  formatterFor(ianaTz).formatToParts(new Date(utcMs)).forEach((p) => { map[p.type] = p.value; });
  // Intl renders "24" instead of "00" for midnight in some locales.
  const hour = map.hour === "24" ? "00" : map.hour;
  return Date.UTC(
    Number(map.year), Number(map.month) - 1, Number(map.day),
    Number(hour), Number(map.minute), Number(map.second)
  ) - utcMs;
}

const DAY_MS = 86_400_000;

// Wall-clock (dateISO, "HH:MM") in `ianaTz` → epoch seconds (UTC).
function localEpoch(dateISO, hhmm, ianaTz) {
  const [Y, M, D] = String(dateISO).split("-").map(Number);
  const [h, m] = String(hhmm || "00:00").split(":").map(Number);
  const wall = Date.UTC(Y, M - 1, D, h, m, 0);
  const before = offsetAt(wall - DAY_MS, ianaTz);
  const after = offsetAt(wall + DAY_MS, ianaTz);
  if (before === after) return Math.floor((wall - before) / 1000);

  // A time the clocks go through twice is the first of the two. One they skip is read as if they
  // hadn't changed yet, an hour on. Rails does the same with both.
  const real = [before, after].map((offset) => wall - offset).filter((ms) => offsetAt(ms, ianaTz) === wall - ms);
  return Math.floor((real.length ? Math.min(...real) : wall - before) / 1000);
}

// Convenience: bind a single timezone to produce a 2-arg fn for
// recurrence.buildPhantom.
function localEpochFn(ianaTz) {
  return (dateISO, hhmm) => localEpoch(dateISO, hhmm, ianaTz);
}

const AgendaTimezone = { localEpoch, localEpochFn };

if (typeof module !== "undefined" && module.exports) module.exports = AgendaTimezone;
if (typeof window !== "undefined") window.AgendaTimezone = AgendaTimezone;

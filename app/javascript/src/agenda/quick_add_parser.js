// Natural-language parser for the Agenda Quick Add modal. Mirrors the
// capabilities of `app/service/parsing/times.rb` + `app/service/parsing/
// durations.rb` so the same phrases the user can speak to Incantation also
// work in the Agenda's keyboard surface.
//
// Grammar (all phases are order-independent in the input — each phase
// consumes its match from the working string so the remaining text
// becomes the event NAME):
//
//   Calendar:   "to Work", "on ours", "@ours", "in the family calendar", "Work: standup",
//               or its name alone after the day or time
//   Duration:   "for 5 h", "1h30m", "an hour and a half", "30 minute walk", "2-hour"
//   Offset:     "in 3 hours", "45 minutes from now", "in 2 weeks", "a week from Friday"
//   Day:        "today", "on Thursday", "next monday", "this weekend", "next week",
//               "day after tomorrow", "Thursday the 25th", "the 16th", "June 24", "24 June",
//               "6/24", "2026-06-24"
//   Days:       "July 3-8", "Friday through Sunday"         - all day
//               "Friday 6pm to Saturday 10am"               - from one time to the other
//               "Mon-Fri 9am", "Mon/Wed 4pm", "sat & sun 8-2" - each of them, for the one
//               week, or for as long as "for 6 weeks" or "until June 5" says
//   Day part:   "tomorrow morning", "this evening", "at night"
//   Time:       "at 4", "4pm", "9:30", "18:45", "@ 6", "6 o'clock", "half past 3", "noon"
//   Repeating:  "every Tuesday", "Mondays and Wednesdays", "every other Friday", "the 1st of
//               every month", "until June 5", "for 6 weeks", "10 times"
//   Range:      "6-8pm", "from 2 to 4", "10 until 11:30", "between noon and 3"
//
// Whatever joins a phrase to the rest ("on", "for", "at") goes with it, so
// it isn't left behind in the name.
//
// Defaults (when no hint of that type was given):
//   * No time      → next half-hour
//   * No duration  → 60 minutes
//   * No day       → today
//
// Always future (for Agenda):
//   After resolving, if start <= now, the parser rolls the DAY forward
//   24h at a time until start is strictly after now. AM/PM stays where
//   the user (or the heuristic) put it.
//
// Ambiguous hour disambiguation (no am/pm given):
//   Pick the NEAREST future occurrence of the time on the target date
//   (AM if earlier and still future, else PM), EXCEPT when the AM
//   occurrence falls in the 12am-5am window — those are skipped to the
//   matching PM time. Concretely:
//     * Hours 1-5  → PM (skip 12am-5am AM range), but 4 and 5 are AM for what's
//                    done that early (EARLY_WORDS)
//     * Hour  12   → 12pm noon (skip midnight)
//     * Hours 6-11 → pick AM vs PM by which one is the nearer future
//                    moment; if both are past, AM wins (always-future
//                    gate rolls the day forward).
//     * Hour  6 on a later day → 6pm, unless the event is a morning one
//   What the event is settles it first: "Dinner at 7" is the evening,
//   "Breakfast at 9" the morning (leaningOf).
//
// API:
//   parseQuickAdd(input, { now, defaultDurationMin, defaultDate })
//     → { ok: true, name, startAt, endAt, durationMin, series, clock, hints: {...} }
//     → { ok: false, name: "", error: "empty" | "missing_name" }
//
// `series` is the repeating event it makes, null for one that happens once.
// `clock` is the time as typed when am or pm had to be guessed, with the guess;
// handing it back as `meridiem: { time, half }` settles it, for as long as
// that's still the time typed.
//
// `defaultDate` (YYYY-MM-DD, optional) is the fallback target day when
// the input carries no date hint — used by the Day/Week pages so quick
// adds land on the currently-viewed date, not today.

const Recurrence = require("../agenda_store/recurrence");

// ----- Duration grammar (mirrors parsing/durations.rb) -----------------

const UNIT_MIN = {
  s: 1 / 60, sec: 1 / 60, secs: 1 / 60, second: 1 / 60, seconds: 1 / 60,
  m: 1, min: 1, mins: 1, minute: 1, minutes: 1,
  h: 60, hr: 60, hrs: 60, hour: 60, hours: 60,
  // Day/week units are mostly useful for all-day events ("Vacation all
  // day for 3 days") but harmless for the timed path too — a "for 2
  // days" timed event reads as a 2880-min span, which is rare but
  // unambiguous.
  day: 1440, days: 1440,
  week: 10080, weeks: 10080,
};
const UNIT_KEYS_DESC = Object.keys(UNIT_MIN).sort((a, b) => b.length - a.length);
const UNIT_RE_SRC = UNIT_KEYS_DESC.join("|");
const DAY_UNIT_RE = /^(?:day|week)/i;
const NON_UNIT_LETTER = "a-gi-ln-rt-z"; // blocks mid-word matches but allows compound h/m/s adjacency
const QTY_RE_SRC = "(?:\\d+(?:\\.\\d+)?|an?|half)";
// `(?<=\d)|\s+` — qty→unit gap: digit-adjacent (1h, 1.5m) OR whitespace
// (a min, half hour). Word qty must be space-separated so "Sam"/"ham" can't
// be misread as `a m`.
const QTY_UNIT_GAP = "(?:(?<=\\d)|\\s+)";
const DUR_ATOM_RE = new RegExp(
  `(?<![${NON_UNIT_LETTER}])(\\d+(?:\\.\\d+)?|an?|half)${QTY_UNIT_GAP}(${UNIT_RE_SRC})(?![a-zA-Z])`,
  "gi",
);
const DUR_STRIP_RE = new RegExp(
  `(?:\\bfor\\s+|\\band\\s+)?(?<![${NON_UNIT_LETTER}])${QTY_RE_SRC}${QTY_UNIT_GAP}(?:${UNIT_RE_SRC})(?![a-zA-Z])\\s*`,
  "gi",
);

// Mirrors ::Parsing::Durations.extract — total minutes across every
// qty+unit atom in the text. Returns `{ minutes, rest, matched }`:
//   * `minutes` is always a number (0 if nothing matched), so callers
//     that just want "how many minutes is this string?" can read it
//     directly the same way the Ruby helper works.
//   * `matched` is the boolean the QuickAdd parser uses to decide
//     whether to apply the user-stated duration or fall back to the
//     default 60-minute event length.
//   * `rest` is the input with every duration atom (and any leading
//     "for"/"and") removed, so callers can strip duration out of a
//     phrase and keep the rest as the event name.
//
// `days: false` leaves days and weeks alone, which are as often part of a name
// ("Take a day off", "3 day trip") as a length.
function extractDuration(text, { days = true } = {}) {
  let minutes = 0;
  let matched = false;
  String(text || "").replace(DUR_ATOM_RE, (_, qty, unit) => {
    if (!days && DAY_UNIT_RE.test(unit)) return "";
    matched = true;
    const q = qty.toLowerCase();
    const n = q === "a" || q === "an" ? 1 : q === "half" ? 0.5 : parseFloat(q);
    minutes += n * UNIT_MIN[unit.toLowerCase()];
    return "";
  });
  const rest = matched
    ? String(text || "").replace(DUR_STRIP_RE, (whole) => (!days && /(?:days?|weeks?)\s*$/i.test(whole) ? whole : " ")).replace(/\s{2,}/g, " ").trim()
    : String(text || "");
  return { minutes: Math.round(minutes), rest, matched };
}

// ----- Everyday spellings ----------------------------------------------

// "8a" is a time only beside a day: "Section 8a" and "Seat 5a" are names.
const DAY_WORD_SRC =
  "(?:today|tonight|tomorrow|tmrw|(?:mon|tues?|weds?|wednes|thu(?:rs?)?|fri|sat(?:ur)?|sun)(?:day)?|\\d{1,2}/\\d{1,2})";
const SHORT_CLOCK_BEFORE_DAY_RE = new RegExp(
  `(?<![\\w.:$#/-])(?<!\\b(?:apt|gate|grade|row|room|seat|section|unit)\\s)(\\d{1,2}(?::\\d{2})?)([ap])(\\s+(?:on\\s+)?${DAY_WORD_SRC}\\b)`, "g",
);
const SHORT_CLOCK_AFTER_DAY_RE = new RegExp(`(\\b${DAY_WORD_SRC}\\s+)(\\d{1,2}(?::\\d{2})?)([ap])(?!\\w)`, "gi");

const NUMBER_WORDS = {
  one: 1, two: 2, three: 3, four: 4, five: 5, six: 6, seven: 7, eight: 8, nine: 9, ten: 10, eleven: 11, twelve: 12,
};
const NUMBER_SRC = Object.keys(NUMBER_WORDS).join("|");
const SPOKEN_MINUTES = { thirty: "30", fifteen: "15", "forty five": "45", "forty-five": "45" };

// Rewrites the ways people say a time or a length into the ones the phases
// below read: "half past six" is "at 6:30", "an hour and a half" "1.5 hours".
function plainWords(text) {
  const number = (word) => NUMBER_WORDS[word.toLowerCase()] || Number(word);
  const units = "hours?|hrs?|minutes?|mins?|days?|weeks?|months?";
  return text
    .replace(/[\u2013\u2014]/g, "-")
    .replace(/\u2019/g, "'")
    .replace(/\b([ap])\.\s?m\b\.?/gi, "$1m")
    .replace(/\b(?:tmrw|tmr|tmrrw|tomorow|tommorow|tommorrow|2moro)\b/gi, "tomorrow")
    .replace(/\b(mon|tues?|weds?|thurs?|fri|sat|sun)\.(?=[\s,]|$)/gi, "$1")
    .replace(/\bhalf\s+an?\s+hour\b/gi, "30 minutes")
    .replace(/\b(?:a\s+)?couple\s+(?:of\s+)?(?=hours|days|weeks)/gi, "2 ")
    .replace(new RegExp(`\\b(${NUMBER_SRC})(?=[\\s-]+(?:and\\s+a\\s+half\\s+)?(?:${units})\\b)`, "gi"), number)
    .replace(/\b(an?|\d+)\s+hours?\s+and\s+a\s+half\b/gi, (_, n) => `${(Number(n) || 1) + 0.5} hours`)
    .replace(/\b(\d+)\s+and\s+a\s+half\s+(?=hours?|hrs?|days?|weeks?)/gi, (_, n) => `${Number(n) + 0.5} `)
    .replace(new RegExp(`\\b(\\d+)-(?=(?:${units})\\b)`, "gi"), "$1 ")
    .replace(new RegExp(`\\b(\\d+(?:\\.\\d+)?\\s*(?:${units}))\\s+long\\b`, "gi"), "$1")
    .replace(new RegExp(`\\b(?:at\\s+)?(half|quarter)\\s+(past|to)\\s+(\\d{1,2}|${NUMBER_SRC})\\b`, "gi"), (_, part, side, hour) => {
      const before = /to/i.test(side);
      const h = number(hour) - (before ? 1 : 0) || 12;
      return `at ${h}:${/half/i.test(part) ? "30" : before ? "45" : "15"}`;
    })
    .replace(new RegExp(`\\b(?:at\\s+)?(\\d{1,2}|${NUMBER_SRC})\\s*o'?\\s?clock\\b`, "gi"), (_, hour) => `at ${number(hour)}`)
    // A name can start with a number, so a capital after it ("at Seven Hills") keeps it a place.
    .replace(
      new RegExp(`\\b(at\\s+)(${NUMBER_SRC})(?:\\s+(thirty|fifteen|forty[\\s-]five))?\\b(\\s+\\S)?`, "gi"),
      (whole, at, hour, minutes, next = "") => {
        if (/[A-Z]/.test(next) && /^[A-Z]/.test(hour)) return whole;
        return `${at}${number(hour)}${minutes ? `:${SPOKEN_MINUTES[minutes.toLowerCase()]}` : ""}${next}`;
      },
    )
    .replace(/\b(?:(?:at|around|about|by)\s+)?((?:1[0-2]|[1-9])(?::\d{2})?)\s*ish\b/gi, "at $1")
    .replace(/\b(\d{1,2}(?::\d{2})?)\s*ish\b/gi, "$1")
    .replace(/(?<![\w.$])(\d{1,2})\.([0-5]\d)(?=\s*[ap]m\b)/gi, "$1:$2")
    .replace(/\bat\s+(\d{1,2})\.([0-5]\d)(?![\w.])/gi, "at $1:$2")
    .replace(SHORT_CLOCK_BEFORE_DAY_RE, "$1$2m$3")
    .replace(SHORT_CLOCK_AFTER_DAY_RE, "$1$2$3m")
    .replace(/\s+(?:until|till?)\s+late\b/gi, "")
    .replace(/^\s*remind\s+me\s+(?:to|about)\s+/i, "")
    .replace(/\s{2,}/g, " ")
    .trim();
}

// ----- Day / date grammar --------------------------------------------

const DOW = {
  sun: 0, sunday: 0,
  mon: 1, monday: 1,
  tue: 2, tues: 2, tuesday: 2,
  wed: 3, weds: 3, wednesday: 3,
  thu: 4, thur: 4, thurs: 4, thursday: 4,
  fri: 5, friday: 5,
  sat: 6, saturday: 6,
};
const DOW_SRC = Object.keys(DOW).sort((a, b) => b.length - a.length).join("|");
const MONTHS = {
  january: 0, jan: 0,
  february: 1, feb: 1,
  march: 2, mar: 2,
  april: 3, apr: 3,
  may: 4,
  june: 5, jun: 5,
  july: 6, jul: 6,
  august: 7, aug: 7,
  september: 8, sept: 8, sep: 8,
  october: 9, oct: 9,
  november: 10, nov: 10,
  december: 11, dec: 11,
};
const MONTH_SRC = Object.keys(MONTHS).sort((a, b) => b.length - a.length).join("|");

// The next one after today: a weekday's own name on that day means a week out.
function comingWeekday(word, from) {
  const base = startOfDay(from);
  const delta = (DOW[word.toLowerCase()] - base.getDay() + 7) % 7;
  return addDays(base, delta || 7);
}

// That day in the week after this one, weeks starting Monday.
function weekdayNextWeek(word, now) {
  const base = startOfDay(now);
  const monday = addDays(base, 7 - ((base.getDay() + 6) % 7));
  return addDays(monday, (DOW[word.toLowerCase()] + 6) % 7);
}

function addMonths(date, count) {
  const day = date.getDate();
  const moved = new Date(date.getFullYear(), date.getMonth() + count, 1);
  const last = new Date(moved.getFullYear(), moved.getMonth() + 1, 0).getDate();
  moved.setDate(Math.min(day, last));
  return moved;
}

// A month and day, next year's when this year's has gone and no year was given.
// Null for a date there isn't one of.
function calendarDate(monthIndex, day, yearText, now) {
  const given = yearText ? Number(yearText) : null;
  const year = given == null ? now.getFullYear() : given < 100 ? 2000 + given : given;
  const date = new Date(year, monthIndex, day);
  if (date.getMonth() !== monthIndex || date.getDate() !== day) return null;
  if (given == null && date < startOfDay(now)) date.setFullYear(year + 1);
  return date;
}

const POSITIONS = {
  first: 1, "1st": 1, second: 2, "2nd": 2, third: 3, "3rd": 3, fourth: 4, "4th": 4, last: -1,
};
const POSITION_SRC = Object.keys(POSITIONS).join("|");

// "second Saturday in October", next year's when this year's has gone and no year was given.
function nthWeekday({ pos, dow, month, year }, now) {
  const place = POSITIONS[pos.toLowerCase()];
  const monthIndex = MONTHS[month.toLowerCase()];
  const inYear = (y) => {
    const first = new Date(y, monthIndex, 1);
    const last = new Date(y, monthIndex + 1, 0);
    const toDay = DOW[dow.toLowerCase()];
    if (place === -1) return addDays(last, -((last.getDay() - toDay + 7) % 7));
    return addDays(first, ((toDay - first.getDay() + 7) % 7) + (place - 1) * 7);
  };
  const date = inYear(Number(year) || now.getFullYear());
  return !year && date < startOfDay(now) ? inYear(now.getFullYear() + 1) : date;
}

// Every way of writing a day, the most exact first. `read` gets the named parts
// and answers with { date, hint }, or null when it isn't a day after all. One
// with `needs` has to follow "on" or "for", being too easily part of a name.
const DAY_FORMS = [
  {
    src:  "(?<year>\\d{4})-(?<month>\\d{1,2})-(?<day>\\d{1,2})",
    read: (g, now) => dated(calendarDate(g.month - 1, Number(g.day), g.year, now), `${g.month}/${g.day}`),
  },
  {
    src:  `(?<month>${MONTH_SRC})\\.?\\s+(?<day>\\d{1,2})(?:st|nd|rd|th)?(?:,?\\s+(?<year>20\\d{2}))?`,
    read: (g, now) => dated(calendarDate(MONTHS[g.month.toLowerCase()], Number(g.day), g.year, now), `${g.month} ${Number(g.day)}`),
  },
  {
    src:  `(?<!(?:at|@)\\s)(?:the\\s+)?(?<day>\\d{1,2})(?:st|nd|rd|th)?\\s+(?:of\\s+)?(?<month>${MONTH_SRC})(?:,?\\s+(?<year>20\\d{2}))?`,
    read: (g, now) => dated(calendarDate(MONTHS[g.month.toLowerCase()], Number(g.day), g.year, now), `${g.month} ${Number(g.day)}`),
  },
  {
    src:  "(?<month>\\d{1,2})/(?<day>\\d{1,2})(?:/(?<year>\\d{4}|\\d{2}))?",
    read: (g, now) => dated(calendarDate(g.month - 1, Number(g.day), g.year, now), `${g.month}/${g.day}`),
  },
  {
    src:  `(?<!\\w\\s)(?:the\\s+)?day\\s+after\\s+tomorrow|(?:the\\s+)?day\\s+after\\s+tomorrow`,
    read: (_, now) => dated(addDays(startOfDay(now), 2), "day after tomorrow"),
  },
  {
    src:  `(?<count>an?|\\d+)\\s+(?<unit>days?|weeks?|months?)\\s+from\\s+(?:(?<today>today|now)|(?<tomorrow>tomorrow)|(?:this\\s+|next\\s+)?(?<dow>${DOW_SRC}))`,
    read: (g, now) => {
      let from = startOfDay(now);
      if (g.tomorrow) from = addDays(from, 1);
      if (g.dow) from = comingWeekday(g.dow, now);
      return dated(later(from, g.count, g.unit), "relative");
    },
  },
  {
    src:  "in\\s+(?<count>an?|\\d+)\\s+(?<unit>days?|weeks?|months?|years?)",
    read: (g, now) => dated(later(startOfDay(now), g.count, g.unit), "relative"),
  },
  {
    src:   "the\\s+(?<day>\\d{1,2})",
    needs: true,
    read:  (g, now) => dated(ordinalDate(Number(g.day), now), `the ${g.day}`),
  },
  {
    src:   "(?<day>\\d{1,2})(?:st|nd|rd|th)",
    needs: true,
    read:  (g, now) => dated(ordinalDate(Number(g.day), now), `the ${g.day}`),
  },
  {
    src:  `(?:the\\s+)?(?<pos>${POSITION_SRC})\\s+(?<dow>${DOW_SRC})\\s+(?:in|of)\\s+(?<month>${MONTH_SRC})(?:,?\\s+(?<year>20\\d{2}))?`,
    read: (g, now) => dated(nthWeekday(g, now), `${g.pos} ${g.dow} of ${g.month}`),
  },
  {
    // "wed 16th", only when the 16th is one.
    src:  `(?<dow>${DOW_SRC}),?\\s+(?<day>\\d{1,2})(?:st|nd|rd|th)`,
    read: (g, now) => {
      const date = ordinalDate(Number(g.day), now);
      return date?.getDay() === DOW[g.dow.toLowerCase()] ? dated(date, `the ${g.day}`) : null;
    },
  },
  {
    // "the 5th grade play" is a name.
    src:  `(?:(?:${DOW_SRC}),?\\s+)?the\\s+(?<day>\\d{1,2})(?:st|nd|rd|th)(?!\\s+(?:grad|floor|st\\b|street|ave|anniv|birthday|annual|time))`,
    read: (g, now) => dated(ordinalDate(Number(g.day), now), `the ${g.day}`),
  },
  {
    src:  `(?:next\\s+week\\s+(?:on\\s+)?(?<dow>${DOW_SRC})|(?<dow2>${DOW_SRC})\\s+(?:of\\s+)?next\\s+week)`,
    read: (g, now) => dated(weekdayNextWeek(g.dow || g.dow2, now), (g.dow || g.dow2).toLowerCase()),
  },
  {
    // "this Saturday" is the coming one; "next Saturday" is the one after it.
    src:  `(?<which>next|this\\s+coming|this|coming|upcoming)\\s+(?<dow>${DOW_SRC})`,
    read: (g, now) => dated(addDays(comingWeekday(g.dow, now), /^next$/i.test(g.which) ? 7 : 0), g.dow.toLowerCase()),
  },
  {
    src:  "(?<which>this|next|the)\\s+weekend",
    read: (g, now) => {
      const saturday = now.getDay() === 6 ? startOfDay(now) : comingWeekday("sat", now);
      return dated(addDays(saturday, /next/i.test(g.which) ? 7 : 0), "weekend");
    },
  },
  { src: "next\\s+week",  read: (_, now) => dated(addDays(startOfDay(now), 7), "next week") },
  { src: "next\\s+month", read: (_, now) => dated(addMonths(startOfDay(now), 1), "next month") },
  {
    src:  "(?<word>today|tonight|tomorrow)",
    read: (g, now) => {
      const word = g.word.toLowerCase();
      return dated(addDays(startOfDay(now), word === "tomorrow" ? 1 : 0), word);
    },
  },
  {
    // The plural, "on Tuesdays", is a full name only: "sats" and "suns" aren't days.
    src:     `(?:(?<many>(?:sun|mon|tues|wednes|thurs|fri|satur)day)s|(?<dow>${DOW_SRC}))`,
    weekday: true,
    read:    (g, now) => dated(comingWeekday(g.many || g.dow, now), (g.many || g.dow).toLowerCase()),
  },
].map((form) => Object.assign(form, {
  led:  new RegExp(`(?<![\\w/:'-])(?:on|for|by|(?:starting|beginning)(?:\\s+on)?)\\s+(?:${form.src})(?![\\w/'-]|:\\d)`, "i"),
  bare: form.needs ? null : new RegExp(`(?<![\\w/:'-])(?:${form.src})(?![\\w/'-]|:\\d)`, "i"),
}));

function dated(date, hint) { return date ? { date, hint } : null; }

function later(from, count, unit) {
  const n = /^an?$/i.test(count) ? 1 : Number(count);
  if (/^month/i.test(unit)) return addMonths(from, n);
  if (/^year/i.test(unit)) return addMonths(from, n * 12);
  return addDays(from, /^week/i.test(unit) ? n * 7 : n);
}

// The day in `text`, with the "on" or "for" ahead of it. One that has either
// wins over one that doesn't, so "Sunday school on Friday" is Friday.
function findDay(text, now) {
  for (const form of DAY_FORMS) {
    for (const re of [form.led, form.bare]) {
      const match = re && (form.weekday && re === form.bare ? weekdayIn(text, re) : text.match(re));
      const found = match && form.read(match.groups || {}, now);
      if (found) return Object.assign(found, { index: match.index, length: match[0].length });
    }
  }
  return null;
}

// Of several weekdays, the one meant as the day: not one that starts a name ("Sun Valley") or a
// second thought (", Friday off"), one beside a time ahead of one that isn't, and the last of
// those left.
function weekdayIn(text, re) {
  const all = Array.from(text.matchAll(new RegExp(re.source, "gi")));
  const after = (match) => text.slice(match.index + match[0].length);
  const plain = all.filter((match) => {
    if (match[0].length <= 5 && /^\s+[A-Z][a-z]/.test(after(match))) return false;
    return !/,\s*$/.test(text.slice(0, match.index)) || !/^\s+(?!(?:at|for|from|in|on|to|with)\b)[a-z]/i.test(after(match));
  });
  const from = plain.length ? plain : all;
  const timed = from.filter((match) => (
    /^,?\s+(?:at\s+|@\s*)?\d/.test(after(match)) || /\d\s*(?:[ap]m?)?\s+$/i.test(text.slice(0, match.index))
  ));
  return (timed.length ? timed : from).pop() || null;
}

// ----- Days that are part of a name ------------------------------------

function easter(year) {
  const century = Math.floor(year / 100);
  const golden = year % 19;
  const epact = (century - Math.floor(century / 4) - Math.floor((8 * century + 13) / 25) + 19 * golden + 15) % 30;
  const moon = epact - (epact > 28 || (epact === 28 && golden > 10) ? 1 : 0);
  const weekday = (year + Math.floor(year / 4) + moon + 2 - century + Math.floor(century / 4)) % 7;
  return new Date(year, 2, 28 + moon - weekday);
}

const thanksgiving = (year) => nthWeekday({ pos: "fourth", dow: "thu", month: "nov", year }, null);
const HOLIDAYS = {
  "ash wednesday": (year) => addDays(easter(year), -46),
  "palm sunday":   (year) => addDays(easter(year), -7),
  "good friday":   (year) => addDays(easter(year), -2),
  "easter sunday": (year) => easter(year),
  "black friday":  (year) => addDays(thanksgiving(year), 1),
  "cyber monday":  (year) => addDays(thanksgiving(year), 4),
};
const NAMED_DAY_RE = new RegExp(
  `(?<![\\w'])(?:(?<holiday>${Object.keys(HOLIDAYS).join("|").replace(/ /g, "\\s+")})|(?<dow>sunday)\\s+school|` +
  `(?<lights>friday)\\s+night\\s+lights|ruby\\s+tuesday(?:'?s)?|tgi\\s+friday(?:'?s)?|` +
  `(?:the\\s+)?(?:${POSITION_SRC})\\s+(?<nth>${DOW_SRC})(?!\\s+(?:in|of)\\b))(?!\\w)`,
  "gi",
);
const KEPT_FROM = 0xE000;

// Swaps names that have a day in them ("Black Friday", "Sunday school") for a character no
// other phase reads, so they stay whole. `day` is the one the name gives, for when nothing
// else does; `restore` puts the names back.
function keepNamedDays(text, now) {
  const kept = [];
  let day = null;
  const keep = (whole) => String.fromCharCode(KEPT_FROM + kept.push(whole) - 1);
  let rest = text.replace(NAMED_DAY_RE, (whole, ...args) => {
    const { holiday, dow, lights, nth } = args[args.length - 1];
    if (holiday) {
      const on = HOLIDAYS[holiday.toLowerCase().replace(/\s+/g, " ")];
      const date = on(now.getFullYear());
      day ||= date < startOfDay(now) ? on(now.getFullYear() + 1) : date;
    }
    const weekday = dow || lights || nth;
    if (weekday) day ||= comingWeekday(weekday, now);
    return keep(whole);
  });
  // The test, when the text has its own day.
  if (/\bSAT\b/.test(rest) && /[a-z]/.test(rest) && findDay(rest.replace(/\bSAT\b/, " "), now)) {
    rest = rest.replace(/\bSAT\b/, keep);
  }
  const restore = (words) => words && words.replace(/[\uE000-\uE0FF]/g, (mark) => kept[mark.charCodeAt(0) - KEPT_FROM]);
  return { rest, day, restore };
}

// "July 3 to July 8", "July 3-8", "Friday through Sunday".
const SPAN_DAY_SRC =
  `(?:${MONTH_SRC})\\.?\\s+\\d{1,2}(?:st|nd|rd|th)?|\\d{1,2}/\\d{1,2}(?:/\\d{2,4})?|` +
  `(?:next\\s+|this\\s+)?(?:${DOW_SRC})|today|tomorrow`;
const SPAN_RE = new RegExp(
  `(?<![\\w/:'-])(?:(?:on|from|for|between)\\s+)?(?<first>${SPAN_DAY_SRC})\\s*(?:-|to|through|thru|until|till|til|and)\\s*` +
  `(?<last>${SPAN_DAY_SRC}|(?:the\\s+)?\\d{1,2}(?:st|nd|rd|th)?)(?!\\s*(?:am|pm|a|p)\\b)(?![\\w/:'-])`,
  "i",
);

function findSpan(text, now) {
  const match = text.match(SPAN_RE);
  if (!match) return null;
  const { first, last } = match.groups;
  if (/\band\s*$/i.test(match[0].slice(0, -last.length)) && !/between/i.test(match[0])) return null;
  const start = findDay(first, now)?.date;
  const month = first.match(new RegExp(`^(?:${MONTH_SRC})`, "i"));
  const day = last.match(/^(?:the\s+)?(\d{1,2})(?:st|nd|rd|th)?$/i);
  // A number on its own is only a day after a month's name.
  if (!start || (day && !month)) return null;
  const end = day
    ? calendarDate(start.getMonth(), Number(day[1]), String(start.getFullYear()), start)
    : findDay(last, start)?.date;
  if (!end || end <= start) return null;
  return { start, end, index: match.index, length: match[0].length };
}

// "tomorrow morning", "Friday night", "in the evening", "at night". Alone it
// gives the time; beside a clock ("8 at night") it settles am or pm.
const PART_HOURS = { morning: 8, afternoon: 14, evening: 18, night: 20 };
const PART_RE = new RegExp(
  `\\b(?:(?<today>this)\\s+|in\\s+the\\s+|at\\s+(?=night)|(?<=\\b(?:tomorrow|today|${DOW_SRC})\\s))(?<part>morning|afternoon|evening|night)\\b`,
  "i",
);

// ----- Time grammar --------------------------------------------------

const DIGITS_SRC = "(\\d{1,2})(?:(?::|(?=\\d{2}(?!\\d)))(\\d{2}))?"; // 6, 6:30, 630, 1030
const STARTING_SRC = "(?:starting|starts|beginning|begins|from)";
const LEAD_SRC = "(?:(?:around|about|by|like)\\s+)?";
const NOON_RE = /(?<!\w)(?:(?:at|by|around)\s+(?:12\s+)?(noon|midday|midnight)\b|(noon|midday|midnight)(?=\s*$|\s+(?:for|at|with|to)\b))/i;
const CLOCK_RE = new RegExp(`(?<!\\w)(?:${STARTING_SRC}\\s+)?(?:at\\s+|@\\s*)${LEAD_SRC}${DIGITS_SRC}\\s*(am|pm|a|p)?(?![\\w:])`, "i");
const STARTING_RE = new RegExp(`\\b${STARTING_SRC}\\s+${LEAD_SRC}${DIGITS_SRC}\\s*(am|pm)?(?![\\w:])`, "i");
// A clock without "at" ("Dentist Friday 9am", "Standup 9:30") has to look like one on its own:
// am/pm or a colon, so a bare number ("Room 4", "Highway 89") stays in the name.
const BARE_CLOCK_RE = new RegExp(
  `(?<![\\w.:$#/-])${LEAD_SRC}(?:(\\d{1,2}):(\\d{2})\\s*(am|pm|a|p)?|${DIGITS_SRC}\\s*(am|pm))(?![\\w:])`, "i",
);

// "from 8 to 10", "6-8pm", "between noon and 3", "6pm until 8:30".
// Both ends optionally carry am/pm; meridiem propagation is resolved
// in phase 8 so it can lean on the same NEAREST-future heuristic as
// the bare-clock parser.
const END_SRC = "(noon|midday|midnight|\\d{1,2}(?::?\\d{2})?)\\s*(am|pm|a|p)?";
const RANGE_RE = new RegExp(
  `(?<![\\w.:$#/-])(?:(from|between|at|@)\\s*)?${END_SRC}\\s*(-|\\bto\\b|\\buntil\\b|\\btill?\\b|\\bthru\\b|\\bthrough\\b|\\band\\b)\\s*${END_SRC}(?![\\w:/-])`,
  "i",
);
const NOT_TIMES_RE = /\b(?:ages?|grades?|rooms?|levels?|pages?|chapters?|lanes?|score)\s*$/i;

// "Friday 6pm to Saturday 10am", "Oct 5 9am - Oct 7 5pm".
const TIMED_SPAN_RE = new RegExp(
  `(?<![\\w/:'-])(?:(?:on|from|starting)\\s+)?(${SPAN_DAY_SRC}),?\\s+(?:at\\s+)?${END_SRC}\\s*(?:-|to|until|till?|through|thru)\\s*` +
  `(${SPAN_DAY_SRC}),?\\s+(?:at\\s+)?${END_SRC}(?![\\w:/-])`,
  "i",
);

function findTimedSpan(text, now) {
  const match = text.match(TIMED_SPAN_RE);
  if (!match) return null;
  const [whole, first, from, fromAp, last, to, toAp] = match;
  const start = findDay(first, now)?.date;
  const end = start && findDay(last, start)?.date;
  const range = { startSpec: clockSpec(from, fromAp), endSpec: clockSpec(to, toAp), endDay: end };
  if (!end || end <= start || !parseClockSpec(range.startSpec) || !parseClockSpec(range.endSpec)) return null;
  return Object.assign(range, { start, index: match.index, length: whole.length });
}

function clockSpec(token, ap) {
  return { token: token.toLowerCase().replace("midday", "noon"), ap: ap ? ap[0].toLowerCase() : null };
}

const MEAL_RE = /\b(?:breakfast|brunch|lunch|dinner|supper)\b/i;

// The range in `text`, or null where the numbers could be anything: with no
// "from", am/pm or colon, they're times only once the text has named a day or
// a meal and nothing they'd be counting comes after.
function findRange(text, dayNamed) {
  const match = text.match(RANGE_RE);
  if (!match) return null;
  const [whole, lead, first, firstAp, joiner, last, lastAp] = match;
  const named = /^(?:from|between)$/i.test(lead || "");
  const placed = dayNamed || MEAL_RE.test(text.slice(0, match.index));
  if (/and/i.test(joiner) && !/between/i.test(lead || "")) return null;
  const marked = named || firstAp || lastAp || /[:a-z]/i.test(first + last);
  const after = text.slice(match.index + whole.length);
  const alone = /^\s*(?:$|,|(?:for|at|with|to|on|in)\b)/i.test(after);
  if (!marked && !(lead ? alone : placed && alone)) return null;
  if (!named && NOT_TIMES_RE.test(text.slice(0, match.index))) return null;
  const range = { startSpec: clockSpec(first, firstAp), endSpec: clockSpec(last, lastAp) };
  if (!parseClockSpec(range.startSpec) || !parseClockSpec(range.endSpec)) return null;
  return Object.assign(range, { index: match.index, length: whole.length });
}

// { hour, minute, meridiem } and where it was, or null.
function findClock(text) {
  const noon = text.match(NOON_RE);
  if (noon) {
    const midnight = /midnight/i.test(noon[1] || noon[2]);
    return { hour: midnight ? 0 : 12, minute: 0, meridiem: midnight ? "am" : "pm", index: noon.index, length: noon[0].length };
  }
  for (const re of [CLOCK_RE, STARTING_RE, BARE_CLOCK_RE]) {
    const match = text.match(re);
    if (!match) continue;
    const [h, m, ap] = match[4] ? match.slice(4, 7) : match.slice(1, 4);
    const hour = Number(h);
    const minute = Number(m || 0);
    if (hour > 23 || minute > 59) continue;
    // "at 123 Main St" is an address.
    const after = text.slice(match.index + match[0].length);
    if (m && !match[0].includes(":") && !ap && /^\s+[A-Z]/.test(after)) continue;
    const meridiem = ap ? `${ap[0].toLowerCase()}m` : null;
    return { hour, minute, meridiem, index: match.index, length: match[0].length };
  }
  // "Noon concert" is at noon and still called that. A midnight in a name is the end of its day.
  const opening = text.match(/^(noon|midnight)(?=\s+\S)/i);
  if (!opening) return null;
  const late = /midnight/i.test(opening[1]);
  return { hour: late ? 0 : 12, minute: 0, meridiem: late ? "am" : "pm", index: 0, length: 0, nextDay: late };
}

// ----- All-day grammar -----------------------------------------------
// "all day", "all-day", "allday" anywhere in the input opts this event
// into the all-day path: start at midnight of the target date, duration
// defaults to 1 day (or whatever "for N days" specified).
const ALL_DAY_RE = /\ball[-\s]?day\b/i;
const FOR_WEEKS_RE = /\bfor\s+(?:an?|\d+)\s+weeks?\b/i;
const FOR_DAYS_RE = /\bfor\s+(?:an?|\d+)\s+(?:days?|weeks?)\b/i;

// ----- Repeating -------------------------------------------------------
// "every Tuesday", "Tuesdays and Thursdays", "every other Friday", "every
// weekday", "the 1st of every month", "last Friday of the month", "yearly",
// until a date, for so many weeks, or so many times. The rule is the one the
// calendar keeps (recurrence.js), so every form here is one it can hold.

const DAY_KEYS = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"];
const PLURAL_DAY_SRC = "(?:(?:sun|mon|tues|wednes|thurs|fri|satur)days)";
const ANY_DAY_SRC = `(?:${PLURAL_DAY_SRC}|(?:${DOW_SRC})\\b)`;
const DAY_JOIN_SRC = "\\s*(?:,\\s*(?:and\\s+)?|/|&|\\band\\b|\\s)\\s*";
const DAY_LIST_SRC = `${ANY_DAY_SRC}(?:${DAY_JOIN_SRC}${ANY_DAY_SRC})*`;
const EACH_SRC = "(?:every|each)";
const MONTH_DAYS_SRC = "(?:the\\s+)?\\d{1,2}(?:st|nd|rd|th)(?:\\s*(?:,|&|\\band\\b)\\s*(?:the\\s+)?\\d{1,2}(?:st|nd|rd|th))*";
// "daily" and the like are often the start of a name ("Weekly review"), so
// they only count once there's a name ahead of them and a time or the end after.
const TAIL_SRC = "(?=\\s*$|\\s+(?:at|on|from|for|until|till?|through|thru|starting|beginning|with|in)\\b|\\s+\\d)";
const adverb = (words) => `(?<=\\S\\s)(?:${words})${TAIL_SRC}`;

const keyOf = (word) => DAY_KEYS[DOW[word.toLowerCase().replace(/s$/, "")] ?? DOW[word.toLowerCase()]];

function dayKeys(text) {
  const words = text.match(new RegExp(ANY_DAY_SRC, "gi")) || [];
  const keys = words.map(keyOf);
  if (words.length === 2 && /-|\b(?:to|through|thru)\b/i.test(text)) {
    const from = DAY_KEYS.indexOf(keys[0]);
    const length = ((DAY_KEYS.indexOf(keys[1]) - from + 7) % 7) + 1;
    return Array.from({ length }, (_, step) => DAY_KEYS[(from + step) % 7]);
  }
  return DAY_KEYS.filter((key) => keys.includes(key));
}

function onDays(keys) {
  const working = keys.length === 5 && !keys.includes("sat") && !keys.includes("sun");
  return working ? { freq: "weekdays" } : { freq: "weekly", by_day: keys };
}

const monthDays = (text) => text.match(/\d+/g).map(Number);
const nth = (g) => ({ freq: "monthly", by_set_pos: POSITIONS[g.pos.toLowerCase()], by_day: [keyOf(g.day)] });

// A rule, or null when what matched isn't one after all. `weekday` holds a
// rule the calendar counts from its first date to that day of the week.
function everySo(count, unit, days) {
  const interval = Number(count);
  const rule = { freq: "custom", interval, unit };
  if (!days) return interval > 0 ? rule : null;
  const keys = dayKeys(days);
  if (interval === 1) return onDays(keys);
  return keys.length === 1 ? Object.assign(rule, { weekday: keys[0] }) : null;
}

const REPEAT_FORMS = [
  [`(?:on\\s+)?(?:${EACH_SRC}\\s+|the\\s+)?(?<pos>${POSITION_SRC})\\s+(?<day>${ANY_DAY_SRC})\\s+(?:of|in)\\s+(?:every|each|the)\\s+month`, nth],
  [`(?:${EACH_SRC}\\s+month|monthly)\\s+(?:on\\s+)?(?:the\\s+)?(?<pos>${POSITION_SRC})\\s+(?<day>${ANY_DAY_SRC})`, nth],
  [`${EACH_SRC}\\s+(?:other|second|2nd)\\s+(?<days>${DAY_LIST_SRC})`, (g) => everySo(2, "week", g.days)],
  [`${EACH_SRC}\\s+(?<pos>${POSITION_SRC})\\s+(?<day>${ANY_DAY_SRC})`, nth],
  [`(?:${EACH_SRC}\\s+other\\s+week|${adverb("biweekly|fortnightly")})(?:\\s+on\\s+(?<days>${DAY_LIST_SRC}))?`, (g) => everySo(2, "week", g.days)],
  [`${EACH_SRC}\\s+(?<count>\\d+)\\s+weeks?(?:\\s+on\\s+(?<days>${DAY_LIST_SRC}))?`, (g) => everySo(g.count, "week", g.days)],
  [`${EACH_SRC}\\s+(?<count>\\d+)\\s+(?<unit>day|month)s?`, (g) => everySo(g.count, g.unit.toLowerCase())],
  [`${EACH_SRC}\\s+other\\s+(?<unit>day|month)`, (g) => everySo(2, g.unit.toLowerCase())],
  [`(?:on\\s+)?(?:${EACH_SRC}\\s+weekday|weekdays)`, () => ({ freq: "weekdays" })],
  [`(?:on\\s+)?(?:${EACH_SRC}\\s+weekend|weekends)`, () => ({ freq: "weekly", by_day: ["sun", "sat"] })],
  [`${EACH_SRC}\\s+(?<days>${ANY_DAY_SRC}\\s*(?:-|to|through|thru)\\s*${ANY_DAY_SRC})`, (g) => onDays(dayKeys(g.days))],
  [`(?:${EACH_SRC}\\s+(?:week\\s+(?:on\\s+)?)?|weekly\\s+on\\s+)(?<days>${DAY_LIST_SRC})`, (g) => onDays(dayKeys(g.days))],
  [`(?:on\\s+)?(?<days>${PLURAL_DAY_SRC}(?:${DAY_JOIN_SRC}${PLURAL_DAY_SRC})*)`, (g) => onDays(dayKeys(g.days))],
  [`(?:${EACH_SRC}\\s+month|monthly)\\s+(?:on\\s+)?(?<dates>${MONTH_DAYS_SRC})`, (g) => ({ freq: "monthly", by_month_day: monthDays(g.dates) })],
  [`(?:on\\s+)?(?<dates>${MONTH_DAYS_SRC})\\s+(?:of\\s+)?(?:every|each)\\s+month`, (g) => ({ freq: "monthly", by_month_day: monthDays(g.dates) })],
  [`${EACH_SRC}\\s+(?<dates>${MONTH_DAYS_SRC})(?!\\s+(?:of\\s+)?(?:${MONTH_SRC}))`, (g) => ({ freq: "monthly", by_month_day: monthDays(g.dates) })],
  [`(?:${EACH_SRC}\\s+month|${adverb("monthly")})`, () => ({ freq: "monthly" })],
  [`(?:${EACH_SRC}\\s+year|${adverb("yearly|annually")}|${EACH_SRC}(?=\\s+(?:(?:${MONTH_SRC})\\.?\\s+\\d|\\d{1,2}(?:st|nd|rd|th)\\s+(?:of\\s+)?(?:${MONTH_SRC}))))`, () => ({ freq: "yearly" })],
  [`(?:${EACH_SRC}\\s+week|${adverb("weekly")})`, () => ({ freq: "weekly" })],
  [`(?:${EACH_SRC}\\s*day|${EACH_SRC}(?=\\s+(?:morning|afternoon|evening|night)\\b)|${adverb("daily")})`, () => ({ freq: "daily" })],
].map(([src, rule]) => ({ re: new RegExp(`(?<![\\w'])(?:${src})(?!\\w)`, "i"), rule }));
const UNTIL_RE = /\b(?:until|till?|through|thru|ending(?:\s+on)?)\s+(?:the\s+)?/i;
const TIMES_RE = /(?:^|\s)(?:for\s+)?(\d+)\s+times\b/i;
const RUN_RE = /\bfor\s+(an?|\d+)\s+(days?|weeks?|months?|years?)\b/i;

// { rule, end, rest }, or null when it happens once. `end` is { date },
// { count } or { run: [count, unit] }, a length counted from the first date.
function takeRepeat(text, now) {
  for (const form of REPEAT_FORMS) {
    const match = text.match(form.re);
    const rule = match && form.rule(match.groups || {});
    if (!rule) continue;
    return Object.assign({ rule }, takeEnd(withoutDays(text, match.index, match[0].length), rule, now));
  }
  return null;
}

// `text` without the days in it, what follows them still readable as their time.
function withoutDays(text, index, length) {
  const after = text.slice(index + length)
    .replace(/^\s*(morning|afternoon|evening|night)\b/i, (_, part) => (/night/i.test(part) ? " at night" : ` in the ${part}`));
  return squeeze(`${text.slice(0, index)} ${clockAfter(after)}`);
}

const WEEKDAYS_RE = new RegExp(
  `(?<![\\w/:'-])(?:(?:on|from)\\s+)?(?:(?<which>next|this)\\s+)?` +
  `(?:(?<span>${ANY_DAY_SRC}\\s*(?:-|to|through|thru)\\s*${ANY_DAY_SRC})|(?<list>${ANY_DAY_SRC}(?:${DAY_JOIN_SRC}${ANY_DAY_SRC})+))` +
  `(?![\\w/'-])(?!,?\\s+(?:(?:the\\s+)?\\d{1,2}(?:st|nd|rd|th)|(?:${MONTH_SRC})\\b))`,
  "i",
);
const WEEKS_RE = /\bfor\s+\d+\s+weeks\b/i;
const isTimed = (text) => !!(findClock(text) || findRange(text, true) || PART_RE.test(text));

// Several weekdays without an "every": a repeat on those days from the first one named,
// `from`, over that one week unless the text says how long. Mon-Fri needs a time to be this;
// without one it's all day (findSpan). One weekday at a time "for 6 weeks" is every week.
function takeWeekdays(text, now) {
  const words = text.replace(/\bM\/?W\/?F\b/, "mon/wed/fri").replace(/\bT\/?Th\b/, "tue/thu").replace(/\bM\/W\b/, "mon/wed");
  const match = words.match(WEEKDAYS_RE);
  if (match) {
    const { which, span, list } = match.groups;
    const keys = dayKeys(span || list);
    const rest = withoutDays(words, match.index, match[0].length);
    // Two days with only a comma or a space between them could be two different thoughts.
    const sure = list && words === text && (keys.length > 2 || /\band\b|[&/]/i.test(list));
    if (keys.length < 2 || !(sure || isTimed(rest))) return null;
    const first = keyOf((span || list).match(new RegExp(ANY_DAY_SRC, "i"))[0]);
    const from = addDays(comingWeekday(first, now), /next/i.test(which || "") ? 7 : 0);
    const rule = onDays(keys);
    const taken = takeEnd(rest, rule, now);
    const lastOfWeek = [6, 5, 4, 3, 2, 1].map((n) => addDays(from, n)).find((date) => keys.includes(DAY_KEYS[date.getDay()]));
    return { rule, from, rest: taken.rest, end: taken.end || { date: lastOfWeek } };
  }
  const day = WEEKS_RE.test(text) && findDay(text, now);
  if (!day || !new RegExp(`(?:${DOW_SRC})$`, "i").test(text.slice(day.index, day.index + day.length))) return null;
  const rest = withoutDays(text, day.index, day.length);
  if (!isTimed(rest)) return null;
  const rule = onDays([DAY_KEYS[day.date.getDay()]]);
  return Object.assign({ rule, from: day.date }, takeEnd(rest, rule, now));
}

function takeEnd(text, rule, now) {
  const times = text.match(TIMES_RE);
  if (times && Number(times[1]) > 0) return { end: { count: Number(times[1]) }, rest: without(text, times.index, times[0].length) };
  const run = text.match(RUN_RE);
  // "for 3 days" is how long a monthly or yearly one lasts.
  if (run && (!/^day/i.test(run[2]) || rule.freq === "daily")) {
    return { end: { run: [run[1], run[2]] }, rest: without(text, run.index, run[0].length) };
  }
  const until = text.match(UNTIL_RE);
  if (until) {
    const from = until.index + until[0].length;
    const after = text.slice(from);
    const month = after.match(new RegExp(`^(?:end\\s+of\\s+)?(${MONTH_SRC})\\b(?!\\.?\\s+\\d)`, "i"));
    if (month) {
      const at = MONTHS[month[1].toLowerCase()];
      const year = now.getFullYear() + (at < now.getMonth() ? 1 : 0);
      return { end: { date: new Date(year, at + 1, 0) }, rest: without(text, until.index, until[0].length + month[0].length) };
    }
    const day = findDay(after, now);
    if (day && day.index === 0) return { end: { date: day.date }, rest: without(text, until.index, until[0].length + day.length) };
  }
  return { end: null, rest: text };
}

function isoOf(date) {
  const pad = (n) => String(n).padStart(2, "0");
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}`;
}

// Whether a series with this rule could have its first date then.
function startsOn(rule, date) {
  if (rule.freq === "custom") return !rule.weekday || DAY_KEYS[date.getDay()] === rule.weekday;
  if (rule.freq === "weekly" && !rule.by_day) return true;
  const iso = isoOf(date);
  return Recurrence.matches(Object.assign({ starts_on: iso }, rule), iso);
}

// The first date from `date` on that the rule can start on, `date` included.
function firstDate(rule, date) {
  let day = date;
  // Every rule here comes round within a leap year's gap of eight.
  for (let step = 0; step < 366 * 8; step += 1) {
    if (startsOn(rule, day)) return day;
    day = addDays(day, 1);
  }
  return date;
}

// What the calendar saves: the rule with its first date and where it stops.
function seriesFrom({ rule, end }, first) {
  const { weekday: _weekday, ...recurrence } = rule;
  if (rule.freq === "weekly" && !rule.by_day) recurrence.by_day = [DAY_KEYS[first.getDay()]];
  if (rule.freq === "monthly" && !rule.by_day && !rule.by_month_day) recurrence.by_month_day = [first.getDate()];
  let until = end?.date || null;
  if (end?.run) until = addDays(later(startOfDay(first), ...end.run), -1);
  if (until && until < startOfDay(first)) until = null;
  return { recurrence, starts_on: isoOf(first), until_on: until && isoOf(until), occurrence_count: end?.count || null };
}

const DAY_NAMES = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"];

function ordinal(n) {
  const tail = n % 100 >= 11 && n % 100 <= 13 ? "th" : { 1: "st", 2: "nd", 3: "rd" }[n % 10] || "th";
  return `${n}${tail}`;
}

function sentence(words) {
  return words.length < 2 ? words.join("") : `${words.slice(0, -1).join(", ")} and ${words[words.length - 1]}`;
}

// "Every Tuesday and Thursday", "First Monday of every month".
function repeatWords({ recurrence, starts_on }) {
  const named = (key) => DAY_NAMES[DAY_KEYS.indexOf(key)];
  const [year, month, day] = starts_on.split("-").map(Number);
  const first = new Date(year, month - 1, day);
  switch (recurrence.freq) {
    case "daily":    return "Every day";
    case "weekdays": return "Every weekday";
    case "weekly":   return `Every ${sentence(recurrence.by_day.map(named))}`;
    case "yearly":   return `Every ${first.toLocaleDateString("en-US", { month: "long", day: "numeric" })}`;
    case "monthly": {
      if (!recurrence.by_set_pos) return `Every month on the ${sentence(recurrence.by_month_day.map(ordinal))}`;
      const place = { 1: "First", 2: "Second", 3: "Third", 4: "Fourth", "-1": "Last" }[recurrence.by_set_pos];
      return `${place} ${named(recurrence.by_day[0])} of every month`;
    }
    default: {
      const { interval, unit } = recurrence;
      const on = { day: "", week: ` on ${DAY_NAMES[first.getDay()]}`, month: ` on the ${ordinal(first.getDate())}` }[unit];
      return `Every ${interval === 1 ? unit : interval === 2 ? `other ${unit}` : `${interval} ${unit}s`}${on}`;
    }
  }
}

// ----- Location grammar ----------------------------------------------
// `at` is overloaded ("at 4pm" is a time, "at Costco" is a location).
// This runs AFTER every other phase has taken its own words, so what's
// left after "at" is a place, to the end: "at the corner of 5th and Main"
// stays whole. "with Sam" after it is about the event, and goes back to
// the name. A number of three digits or more starts an address.
const LOCATION_RE = /(?:^|\s)(?:at\s+|@\s*)(?!\d{1,2}(?:\D|$)|noon\b|midnight\b)(.+?)(\s+with\s+.+?)?\s*$/i;

// ----- Relative-offset grammar ---------------------------------------
// "in 3 hours", "45 minutes from now": exact, from this moment. Days and
// longer ("in 4 days") name a day instead (DAY_FORMS), at whatever time is
// given or the default one.

const SOON_UNIT_SRC = UNIT_KEYS_DESC.filter((unit) => UNIT_MIN[unit] < 1440).join("|");
const IN_OFFSET_RE  = new RegExp(`\\bin\\s+(${QTY_RE_SRC})${QTY_UNIT_GAP}(${SOON_UNIT_SRC})(?![a-zA-Z])`, "i");
const FROM_NOW_RE   = new RegExp(`(${QTY_RE_SRC})${QTY_UNIT_GAP}(${SOON_UNIT_SRC})\\s+from\\s+now`, "i");

function parseRelativeOffset(text, now) {
  const match = text.match(IN_OFFSET_RE) || text.match(FROM_NOW_RE);
  if (!match) return null;
  const qty = match[1].toLowerCase();
  const n = qty === "a" || qty === "an" ? 1 : qty === "half" ? 0.5 : parseFloat(qty);
  const start = new Date(now.getTime() + n * UNIT_MIN[match[2].toLowerCase()] * 60 * 1000);
  return { start, rest: without(text, match.index, match[0].length) };
}

// ----- Calendar names --------------------------------------------------

// What can come right before a calendar's name left bare at the end:
// "Dentist Friday 9am family".
const AFTER_WHEN_SRC =
  `(?:\\d(?:\\s?[ap]m?)?|${DOW_SRC}|today|tonight|tomorrow|noon|midnight|morning|afternoon|evening|night|day|` +
  `${UNIT_KEYS_DESC.filter((unit) => unit.length > 1).join("|")}|\\dh)`;

// "Go to work" and "focus on work" are what the event is.
const GOING_SRC = "go|going|get|drive|driving|walk|bike|ride|head|return|back|commute|focus|working";

// Which calendar the text names, with the words that named it taken out:
// "to Work", "on ours", "in the family calendar", "Work: standup", or its name
// alone after the day or time. The name is matched by its letters and digits,
// so "Ours 💕" answers to "ours". The longest name wins, so "Family Trips" beats
// "Family".
//
// A name that's only part of the event ("Family game night") stays in it; the
// page still picks that calendar (quick_add.js#namedCalendar).
function takeCalendar(text, agendas) {
  const known = agendas
    .map((agenda) => ({ agenda, pattern: normalizedAgendaPattern(agenda.name) }))
    .filter((entry) => entry.pattern)
    .sort((a, b) => b.pattern.normLen - a.pattern.normLen);
  const kind = "(?:calendar|agenda|schedule)";
  const whose = "(?:the\\s+|my\\s+|our\\s+)?";
  const forms = (name) => [
    `(?:^|\\s)(?:for\\s+|to\\s+|on\\s+|onto\\s+|in\\s+)?${whose}${name}\\b${kind}(?![a-z0-9])`,
    `(?<!\\b(?:${GOING_SRC}))(?:^|\\s)(?:(?:to|on|onto|in)\\s+|[@#]\\s*)${whose}${name}(?![a-z0-9])`,
    `^${name}(?<=:\\s*)`,
    `(?<=\\b${AFTER_WHEN_SRC}\\s+)${name}$`,
  ];
  for (const { agenda, pattern } of known) {
    for (const source of forms(pattern.regex)) {
      const match = text.match(new RegExp(source, "i"));
      if (match) return { agendaId: agenda.id, rest: without(text, match.index, match[0].length) };
    }
  }
  // "on lopez" for Lopez Family, when no other calendar has that word.
  const partial = text.match(new RegExp(`(?<!\\b(?:${GOING_SRC}))(?:^|\\s)on\\s+${whose}([a-z0-9]{3,})(?:\\s+${kind})?(?=\\s*$|\\s+(?:on|at|for|from|${DOW_SRC}|today|tomorrow)\\b)`, "i"));
  if (partial && !new RegExp(`^(?:${DOW_SRC}|\\d+)$`, "i").test(partial[1])) {
    const word = partial[1].toLowerCase();
    const having = agendas.filter((agenda) => String(agenda.name || "").toLowerCase().split(/[^a-z0-9]+/).includes(word));
    if (having.length === 1) return { agendaId: having[0].id, rest: without(text, partial.index, partial[0].length) };
  }
  return { agendaId: null, rest: text };
}

// ----- Helpers --------------------------------------------------------

function escapeRegex(s) {
  return s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
}

// Build a regex fragment that matches an agenda name under
// normalization: lowercased, split into alphanumeric words, joined by
// permissive `[^a-z0-9]+` gaps so spaces/punctuation/emoji between the
// words don't matter, with a trailing `[^a-z0-9]*` that eats optional
// decorators (e.g. an emoji suffix). `normLen` is the alphanumeric-only
// character count — used as the tiebreaker so longer names beat shorter
// prefixes ("Family Trips" wins over "Family").
function normalizedAgendaPattern(name) {
  const words = String(name || "").toLowerCase().split(/[^a-z0-9]+/i).filter(Boolean);
  if (!words.length) return null;
  const regex = words.map(escapeRegex).join("[^a-z0-9]+") + "[^a-z0-9]*";
  return { regex, normLen: words.reduce((n, w) => n + w.length, 0) };
}

function squeeze(text) { return text.replace(/\s{2,}/g, " ").trim(); }

function without(text, index, length) {
  return squeeze(`${text.slice(0, index)} ${text.slice(index + length)}`);
}

// "Soccer Saturday 4" is at 4, "10.30" and "0900" there are times too. `text` is what comes
// after the day. Four digits that could be a year are left alone.
function clockAfter(text) {
  const dotted = text.replace(/^(,?\s+)(\d{1,2})\.([0-5]\d)(?![\w.])/, "$1at $2:$3");
  if (dotted !== text) return dotted;
  const military = text.replace(/^(,?\s+)(0\d|1[0-8]|2[1-3])([0-5]\d)(?![\w:./-])/, "$1at $2:$3");
  if (military !== text) return military;
  return text.replace(/^(,?\s+)(\d{1,2})(?=\s*$|\s+(?:for|at|with|on|to|until|till?|starting|beginning)\b)/i, (whole, gap, hour) => (
    Number(hour) >= 1 && Number(hour) <= 12 ? `${gap}at ${hour}` : whole
  ));
}

function takeLocation(text) {
  const match = text.match(LOCATION_RE);
  if (!match) return { location: null, rest: text };
  const rest = squeeze(`${text.slice(0, match.index)}${match[2] || ""}`);
  return { location: match[1].replace(/[\s,]+$/, ""), rest };
}

// Commas and joining words left with nothing to join. The words are only ones
// a name doesn't end in: "Check in" and "Log on" are whole.
function tidyName(text) {
  let name = text;
  let before;
  do {
    before = name;
    name = name.replace(/\s*,(?=\s*(?:,|$))/g, "").replace(/^[\s,;:-]+|[\s,;:@-]+$/g, "")
      .replace(/\s+(?:at|the|from|for|starting|starts|and)$/i, "");
  } while (name !== before);
  return squeeze(name.replace(/\s+,/g, ","));
}

function ordinalDate(day, now) {
  if (day < 1 || day > 31) return null;
  const candidate = new Date(now.getFullYear(), now.getMonth(), day);
  if (candidate.getDate() === day && candidate >= startOfDay(now)) return candidate;
  for (let i = 1; i <= 12; i++) {
    const d = new Date(now.getFullYear(), now.getMonth() + i, day);
    if (d.getDate() === day) return d;
  }
  return null;
}

function startOfDay(d) {
  return new Date(d.getFullYear(), d.getMonth(), d.getDate());
}

function addDays(d, n) {
  const r = new Date(d);
  r.setDate(r.getDate() + n);
  return r;
}

// YYYY-MM-DD → local-midnight Date, or null for missing/malformed input.
// Using the numeric constructor avoids `new Date("2026-07-20")` parsing
// as UTC (which shifts one day back in negative timezones).
function parseDefaultDate(iso) {
  if (!iso || typeof iso !== "string") return null;
  const m = iso.match(/^(\d{4})-(\d{2})-(\d{2})$/);
  if (!m) return null;
  return new Date(Number(m[1]), Number(m[2]) - 1, Number(m[3]));
}

// "Next half hour" — rounds `now` up to the next :00 or :30 boundary,
// always producing a strictly-future Date. The Quick Add modal uses
// this as its default scheduling moment when the user gives no time
// hint, and the relative-offset path applies it for day-level units
// ("in 4 days") since those carry no time-of-day intent.
//
//   1:00 → 1:30        1:30 → 2:00
//   1:01 → 1:30        1:31 → 2:00
//   1:29 → 1:30        1:59 → 2:00
function nextHalfHour(now) {
  const t = new Date(now.getTime());
  t.setSeconds(0, 0);
  const m = t.getMinutes();
  if (m < 30) {
    t.setMinutes(30);
  } else {
    t.setMinutes(0);
    t.setHours(t.getHours() + 1);
  }
  // Anchor-exact-boundary case: setSeconds zeroed out a sub-minute
  // remainder, so the new `t` may equal `now`. Bump once more.
  if (t.getTime() <= now.getTime()) {
    t.setMinutes(t.getMinutes() + 30);
  }
  return t;
}

function sameDate(a, b) {
  return a.toDateString() === b.toDateString();
}

function isDaytime(date) {
  return date.getHours() >= 7 && date.getHours() < 21;
}

const MORNING_WORDS = /\b(?:breakfast|wake|alarm|gym|run|running|jog|work ?out|sunrise|school|flight)\b/i;
const EVENING_WORDS = /\b(?:dinner|supper|party|movies?|concert|drinks|night|bedtime|fireworks|school\s+(?:play|dance|carnival|musical|recital|board|fundraiser))\b/i;
const TABLE_WORDS = /\b(?:table for|reservations?)\b/i;
const DAYTIME_MEALS = /\b(?:brunch|lunch)\b/i;
// What's done at four or five in the morning. A "Costco run" isn't.
const WAKING_WORDS = /\b(?:wake|alarm|sunrise)\b/i;
const EARLY_WORDS = /\b(?:gym|running|jog|work ?out|flight|(?:morning|long|trail|\d+k)\s+run)\b|^run\b/i;

// The half of the day an event of this kind is in, or null for any other.
function leaningOf(text) {
  if (EVENING_WORDS.test(text)) return "pm";
  if (MORNING_WORDS.test(text)) return "am";
  return TABLE_WORDS.test(text) && !DAYTIME_MEALS.test(text) ? "pm" : null;
}

// Whether four or five o'clock means the morning. Later today beats tomorrow morning for
// anything but waking up.
function isEarly(text, targetDate, now) {
  return WAKING_WORDS.test(text) || (EARLY_WORDS.test(text) && startOfDay(targetDate) > now);
}

// Pick the 24-hour value for a bare ambiguous clock entry (no am/pm).
// See the file header "Ambiguous hour disambiguation" block for the
// full rule — this is the implementation.
function pickAmbiguousMeridiem(hour, minute, targetDate, now, name) {
  const leaning = leaningOf(name);
  // 18:00 only happens once a day.
  if (hour === 0 || hour > 12) return hour;
  // Hours 1-5 and 12 are PM (the AM occurrence lands in 12am-5am, which
  // the rule skips), but for what's done at four or five in the morning.
  if (hour === 12) return 12;
  if ((hour === 4 || hour === 5) && isEarly(name, targetDate, now)) return hour;
  if (hour >= 1 && hour <= 5) return hour + 12;
  if (leaning === "am") return hour;
  if (leaning === "pm" && hour <= 9) return hour + 12;
  if (hour === 6 && startOfDay(targetDate) > now) return 18;
  // Hours 6-11: pick whichever occurrence on targetDate is the nearest
  // strictly-future moment. If AM is future and not later than PM,
  // take AM. Else if PM is future, take PM. If both are past, fall
  // back to AM — the always-future gate then rolls the day forward,
  // and AM tomorrow comes before PM tomorrow.
  const am = new Date(targetDate);
  am.setHours(hour, minute, 0, 0);
  const pm = new Date(targetDate);
  pm.setHours(hour + 12, minute, 0, 0);
  if (am > now && (pm <= now || am <= pm)) return hour;
  if (pm > now) return hour + 12;
  return hour;
}

// A time that could be either half of the day, with the half picked for it by
// hand, or null for one that couldn't.
function guessable(spec, picked) {
  if (!spec || spec.forced || spec.hour < 1 || spec.hour > 12) return null;
  const time = `${spec.hour}:${String(spec.minute).padStart(2, "0")}`;
  return { time, settled: picked?.time === time ? picked.half : null };
}

// Parse a single clock spec from the from-to grammar — a numeric "H"
// or "H:MM", or the words "noon"/"midnight". Returns null for shapes
// that don't fit (out-of-range hours/minutes).
function parseClockSpec(spec) {
  const token = spec.token;
  if (token === "noon")     return { hour: 12, minute: 0, ap: "p", forced: true };
  if (token === "midnight") return { hour: 0,  minute: 0, ap: "a", forced: true };
  const m = token.match(/^(\d{1,2})(?::?(\d{2}))?$/);
  if (!m) return null;
  const h = parseInt(m[1], 10);
  const min = m[2] ? parseInt(m[2], 10) : 0;
  if (h < 0 || h > 23 || min > 59) return null;
  return { hour: h, minute: min, ap: spec.ap, forced: false };
}

// Apply an explicit am/pm token to an hour, returning the 24-hour value.
function applyAp(hour, ap) {
  if (ap === "p" && hour < 12)   return hour + 12;
  if (ap === "a" && hour === 12) return 0;
  return hour;
}

// Resolve a from-to range into concrete startDate / endDate on the
// given target date. Meridiem propagates from explicit→ambiguous; if
// both ambiguous, the start uses the same nearest-future picker as
// the bare clock and the end picks the meridiem that puts it strictly
// after the start (overnight ranges are honored if both ends land
// past midnight). Either end can be `noon`/`midnight` (forced).
function resolveRange(range, targetDate, now, name) {
  const s = parseClockSpec(range.startSpec) || { hour: 0, minute: 0, ap: null, forced: false };
  const e = parseClockSpec(range.endSpec)   || { hour: 0, minute: 0, ap: null, forced: false };

  let sH;
  let eH;

  if (s.forced) {
    sH = applyAp(s.hour, s.ap);
  } else if (s.ap) {
    sH = applyAp(s.hour, s.ap);
  } else if (e.ap && !e.forced && !range.endDay) {
    // Explicit end meridiem propagates to ambiguous start.
    sH = applyAp(s.hour, e.ap);
  } else {
    sH = pickAmbiguousMeridiem(s.hour, s.minute, targetDate, now, name);
  }

  if (e.forced) {
    eH = applyAp(e.hour, e.ap);
  } else if (e.ap) {
    eH = applyAp(e.hour, e.ap);
  } else if (range.endDay) {
    eH = pickAmbiguousMeridiem(e.hour, e.minute, range.endDay, now, "");
  } else {
    // The next time it's that hour: the same half of the day as the start,
    // then the other half, then past midnight.
    const isAfter = (hour) => hour * 60 + e.minute > sH * 60 + s.minute;
    const sameAp = sH >= 12 ? "p" : "a";
    const sameH = applyAp(e.hour, sameAp);
    const altH = applyAp(e.hour, sameAp === "p" ? "a" : "p");
    eH = isAfter(sameH) ? sameH : isAfter(altH) ? altH : applyAp(e.hour, "a");
  }

  const startDate = new Date(targetDate);
  startDate.setHours(sH, s.minute, 0, 0);
  const endDate = new Date(range.endDay || targetDate);
  endDate.setHours(eH, e.minute, 0, 0);
  // Overnight ranges (e.g. "from 11pm to 1am") roll the end past
  // midnight onto the next day.
  if (endDate <= startDate) endDate.setDate(endDate.getDate() + 1);
  return { startDate, endDate };
}

// ----- Main parser ---------------------------------------------------

function parseQuickAdd(rawInput, opts) {
  const cfg = Object.assign({
    now:                new Date(),
    defaultDurationMin: 60,
    agendas:            [],
    defaultDate:        null,
    meridiem:           null,
  }, opts || {});
  const now = cfg.now;
  let work = String(rawInput || "").trim();
  if (!work) return { ok: false, name: "", error: "empty" };

  // Before anything else, so a place doesn't run on into it
  // ("Coffee at Blue Bottle to Work").
  const calendar = takeCalendar(work, cfg.agendas);
  const agendaId = calendar.agendaId;
  work = plainWords(calendar.rest);

  let repeat = takeRepeat(work, now);
  if (repeat) work = repeat.rest;

  const names = keepNamedDays(work, now);
  work = names.rest;

  // Any time hint alongside "all day" is ignored: "all day at 4pm" makes no
  // sense, so all-day wins.
  let isAllDay = ALL_DAY_RE.test(work);
  if (isAllDay) work = squeeze(work.replace(ALL_DAY_RE, " "));

  const timedSpan = isAllDay || repeat ? null : findTimedSpan(work, now);
  if (timedSpan) work = without(work, timedSpan.index, timedSpan.length);

  if (!isAllDay && !repeat && !timedSpan) {
    repeat = takeWeekdays(work, now);
    if (repeat) work = repeat.rest;
  }

  // 1. "in 3 hours" is a moment already, so there's no day or time to look for.
  const rel = isAllDay || repeat || timedSpan ? null : parseRelativeOffset(work, now);
  if (rel) {
    const dur = extractDuration(rel.rest, { days: false });
    const place = takeLocation(dur.rest);
    const name = names.restore(tidyName(place.rest));
    if (!name) return { ok: false, name: "", error: "missing_name" };
    const durationMin = dur.minutes > 0 ? dur.minutes : cfg.defaultDurationMin;
    const endDate = new Date(rel.start.getTime() + durationMin * 60 * 1000);
    return successResult(name, rel.start, endDate, durationMin, {
      timeKnown: true, dayHint: "relative", durationKnown: dur.minutes > 0, location: names.restore(place.location), allDay: false, agendaId,
    });
  }

  // 2. The part of the day, ahead of the day itself: "tomorrow morning" needs
  // its "tomorrow" still there to be one.
  let targetDate = timedSpan?.start || null;
  let dayHint = timedSpan ? "span" : null;
  let part = null;
  {
    const match = !timedSpan && work.match(PART_RE);
    if (match) {
      part = match.groups.part.toLowerCase();
      if (match.groups.today) {
        targetDate = startOfDay(now);
        dayHint = "today";
      }
      work = without(work, match.index, match[0].length);
    }
  }

  // 3. The day, or the days from one to another.
  let durationMin = null;
  const span = targetDate ? null : findSpan(work, now);
  if (span) {
    isAllDay = true;
    targetDate = span.start;
    dayHint = "span";
    durationMin = Math.round((span.end - span.start) / 86400000 + 1) * 1440;
    work = without(work, span.index, span.length);
  } else if (!targetDate) {
    const day = findDay(work, now);
    if (day) {
      targetDate = day.date;
      dayHint = day.hint;
      if (day.hint === "tonight") part = "night";
      work = squeeze(`${work.slice(0, day.index)} ${clockAfter(work.slice(day.index + day.length))}`);
      // "Thursday, Jan 7" says the same day twice.
      const again = work.match(new RegExp(`(?<![\\w'])(?:on\\s+)?(${DOW_SRC})(?![\\w'])`, "i"));
      if (again && DOW[again[1].toLowerCase()] === targetDate.getDay()) work = without(work, again.index, again[0].length);
    } else if (repeat?.from) {
      targetDate = repeat.from;
      dayHint = "weekdays";
    } else if (names.day && !repeat) {
      targetDate = names.day;
      dayHint = "named";
    }
  }

  // 4. "6-8pm" sets the start and the length in one go. am/pm is settled in
  // phase 8, when the day is known.
  let pendingRange = timedSpan;
  if (!pendingRange) {
    const range = findRange(work, !!targetDate || !!part || !!repeat);
    if (range) {
      const half = part && (part === "morning" ? "a" : "p");
      if (half && !range.startSpec.ap && !range.endSpec.ap) range.startSpec.ap = half;
      if (!isAllDay) pendingRange = range;
      work = without(work, range.index, range.length);
    }
  }

  // 5. The length. With no time, "for 3 days" is all day.
  if (!isAllDay && !pendingRange && FOR_DAYS_RE.test(work) && !findClock(work)) isAllDay = true;
  {
    // Weeks are never how long something at a time lasts.
    const days = isAllDay || (FOR_DAYS_RE.test(work) && !FOR_WEEKS_RE.test(work));
    const dur = extractDuration(work, { days });
    if (dur.matched && dur.minutes > 0) {
      // Hours don't lengthen an all-day event.
      if (durationMin == null && !(isAllDay && dur.minutes < 1440)) durationMin = dur.minutes;
      work = dur.rest;
    }
  }

  // 6. The time, unless a range has it. All-day only takes the words out.
  let hour = null;
  let minute = 0;
  let meridiem = null;
  let timeKnown = false;
  if (!pendingRange) {
    const found = findClock(work);
    if (found) {
      work = without(work, found.index, found.length);
      if (!isAllDay) {
        ({ hour, minute, meridiem } = found);
        timeKnown = true;
        if (found.nextDay) targetDate = addDays(targetDate || parseDefaultDate(cfg.defaultDate) || startOfDay(now), 1);
        if (part && !meridiem && hour >= 1 && hour <= 12) {
          const small = part === "night" && (hour === 12 || hour <= 4);
          meridiem = part === "morning" || small ? "am" : "pm";
          // Past midnight belongs to the night before.
          if (small) targetDate = addDays(targetDate || startOfDay(now), 1);
        }
      }
    } else if (part && !isAllDay) {
      const at = new Date(targetDate || startOfDay(now));
      at.setHours(PART_HOURS[part], 0, 0, 0);
      // "tonight", typed at nine, is soon rather than tomorrow.
      if (dayHint !== "tonight" || at > now) {
        hour = PART_HOURS[part];
        meridiem = hour >= 12 ? "pm" : "am";
        timeKnown = true;
      }
    }
  }

  const place = takeLocation(work);
  const location = names.restore(place.location);
  const name = names.restore(tidyName(place.rest));
  if (!name) return { ok: false, name: "", error: "missing_name" };

  // 7. Default day if none extracted. Falls back to the caller-supplied
  // `defaultDate` (the Day/Week page's currently-viewed date) so quick
  // adds land where the user is looking instead of today. Only kicks in
  // when the viewed date differs from today — a defaultDate that equals
  // today should behave identically to no defaultDate at all, so the
  // "always future" roll below still bumps past-time events to tomorrow
  // on the today view.
  let usedDefaultDate = false;
  if (!targetDate) {
    const fallback = parseDefaultDate(cfg.defaultDate);
    if (fallback && fallback.getTime() !== startOfDay(now).getTime()) {
      targetDate = fallback;
      usedDefaultDate = true;
    } else {
      targetDate = startOfDay(now);
    }
  }

  // Which half of the day a repeating time is in has nothing to do with the
  // time it's typed, so it's judged from before its first date.
  let asked = now;
  if (repeat) {
    targetDate = firstDate(repeat.rule, targetDate);
    asked = new Date(targetDate.getTime() - 1);
  }

  // 8. Resolve the hour-of-day.
  let startDate;
  let endDateFromRange = null;
  let clock = null;
  if (isAllDay) {
    // All-day events anchor to midnight of the target date. No top-of-
    // hour default, no clock parse — both are intentionally ignored
    // when `all day` is in the input.
    startDate = new Date(targetDate);
    startDate.setHours(0, 0, 0, 0);
  } else if (pendingRange) {
    const { startSpec, endSpec } = pendingRange;
    if (!startSpec.ap && !endSpec.ap) clock = guessable(parseClockSpec(startSpec), cfg.meridiem);
    if (clock?.settled) startSpec.ap = clock.settled[0];
    const resolved = resolveRange(pendingRange, targetDate, asked, name);
    startDate = resolved.startDate;
    endDateFromRange = resolved.endDate;
    timeKnown = true;
  } else if (!timeKnown) {
    // Default: next half-hour from `now`. Applied as HH:MM to whichever
    // target date the day phase picked (today by default; could be next
    // Friday, Jul 4, etc.). Late-night safety: if the user is asking
    // about "today" and the snapped time landed in the wee hours of
    // tomorrow, prefer 9am tomorrow over a 12:30am default.
    const halfHour = nextHalfHour(now);
    startDate = new Date(targetDate);
    startDate.setHours(halfHour.getHours(), halfHour.getMinutes(), 0, 0);
    if (dayHint == null && now.getHours() >= 22 && halfHour.getHours() <= 6) {
      startDate = addDays(startDate, 1);
      startDate.setHours(9, 0, 0, 0);
    } else if (startDate > now && !sameDate(startDate, now) && !isDaytime(halfHour)) {
      // Typed late at night, the clock says nothing about when something on another day is.
      startDate.setHours(9, 0, 0, 0);
    }
  } else {
    if (meridiem == null) clock = guessable({ hour, minute }, cfg.meridiem);
    if (clock?.settled) meridiem = clock.settled;
    let h24 = hour;
    if (meridiem === "pm" && hour < 12) h24 = hour + 12;
    else if (meridiem === "am" && hour === 12) h24 = 0;
    else if (meridiem == null) h24 = pickAmbiguousMeridiem(hour, minute, targetDate, asked, name);
    startDate = new Date(targetDate);
    startDate.setHours(h24, minute, 0, 0);
  }

  // Resolve duration. All-day events default to a full day (1440 min)
  // when no `for N days/weeks` was given. From-to ranges have already
  // produced an explicit endDate — duration is just the gap.
  let endDate;
  let durMin;
  if (endDateFromRange) {
    endDate = endDateFromRange;
    durMin = Math.round((endDate.getTime() - startDate.getTime()) / 60000);
  } else {
    const defaultDur = isAllDay ? 1440 : cfg.defaultDurationMin;
    durMin = durationMin != null ? durationMin : defaultDur;
    endDate = endOf(startDate, durMin, isAllDay);
  }

  // 9. ALWAYS future. Gates on the EVENT END so that an all-day event
  // for today (start at midnight = past, but the event spans the rest
  // of the day) doesn't roll forward unnecessarily. For timed events
  // this still rolls past-due times to tomorrow same-time. Skipped when
  // the target date came from the viewed-date fallback — the user is
  // explicitly looking at that date, so honoring it (even for a past
  // day / past hour) matches intent better than silently jumping the
  // event forward to today.
  if (!usedDefaultDate) {
    while (endDate <= now) {
      const next = addDays(startDate, 1);
      startDate = repeat ? firstDate(repeat.rule, next) : next;
      endDate = endOf(startDate, durMin, isAllDay);
    }
  }

  return successResult(name, startDate, endDate, durMin, {
    dayHint,
    timeKnown,
    durationKnown: durationMin != null || pendingRange != null,
    location,
    allDay:        isAllDay,
    agendaId,
    series:        repeat && seriesFrom(repeat, startDate),
    clock:         clock && { time: clock.time, half: startDate.getHours() < 12 ? "am" : "pm" },
  });
}

// All day is counted in dates, not hours: the day the clocks change isn't 24 of them.
function endOf(startDate, minutes, isAllDay) {
  return isAllDay ? addDays(startDate, Math.ceil(minutes / 1440)) : new Date(startDate.getTime() + minutes * 60 * 1000);
}

function successResult(name, startDate, endDate, durationMin, hints) {
  return {
    ok:          true,
    name,
    location:    hints.location || null,
    allDay:      !!hints.allDay,
    series:      hints.series || null,
    clock:       hints.clock || null,
    agendaId:    hints.agendaId == null ? null : hints.agendaId,
    startAt:     Math.floor(startDate.getTime() / 1000),
    endAt:       Math.floor(endDate.getTime()   / 1000),
    durationMin,
    hints:       Object.assign({ startDate, endDate }, hints),
  };
}

const AgendaQuickAddParser = { parseQuickAdd, extractDuration, repeatWords };

if (typeof module !== "undefined" && module.exports) module.exports = AgendaQuickAddParser;
if (typeof window !== "undefined") window.AgendaQuickAddParser = AgendaQuickAddParser;

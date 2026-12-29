// Drives AgendaQuickAddParser against the fixture set in
// quick_add_parser_spec.rb. Every fixture pins `now` so the assertions
// are deterministic across the day/night boundary.

const path = require("path");

const { parseQuickAdd, extractDuration, repeatWords } = require(path.resolve(
  __dirname, "..", "..", "app", "javascript", "src", "agenda", "quick_add_parser.js",
));

function fmt(date) {
  const pad = (n) => String(n).padStart(2, "0");
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())} ` +
         `${pad(date.getHours())}:${pad(date.getMinutes())}`;
}

function describe(result) {
  if (!result.ok) return { ok: false, error: result.error };
  return {
    ok:          true,
    name:        result.name,
    location:    result.location,
    allDay:      result.allDay,
    durationMin: result.durationMin,
    startsAt:    fmt(result.hints.startDate),
    endsAt:      fmt(result.hints.endDate),
    dayHint:     result.hints.dayHint,
    timeKnown:   result.hints.timeKnown,
  };
}

function run(input, atDate, extraOpts) {
  return describe(parseQuickAdd(input, Object.assign({ now: atDate }, extraOpts || {})));
}

function runFull(input, atDate, extraOpts) {
  // Surfaces agendaId — the agenda-routing fixtures need it.
  const r = parseQuickAdd(input, Object.assign({ now: atDate }, extraOpts || {}));
  const d = describe(r);
  if (r.ok) d.agendaId = r.agendaId;
  return d;
}

// Pinned reference points so cases stay readable.
const MON_10_23 = new Date(2026, 5, 22, 10, 23); // Mon Jun 22 10:23am
const MON_18_00 = new Date(2026, 5, 22, 18, 0);  // Mon Jun 22 6:00pm
const MON_20_00 = new Date(2026, 5, 22, 20, 0);  // Mon Jun 22 8:00pm
const TUE_07_00 = new Date(2026, 5, 23,  7, 0);  // Tue Jun 23 7:00am
const FEB_05    = new Date(2026, 1,  5, 9, 0);   // Thu Feb 5 9:00am

const cases = [
  // === Original three examples =========================================
  { name: "trash_no_time",          result: run("take out the trash", MON_10_23) },
  { name: "trash_at_7_morning",     result: run("take out the trash at 7", MON_10_23) },
  // At 8pm "at 7" — under the nearest-future rule, 7am tomorrow comes
  // sooner than 7pm tomorrow and 7 is outside the 12am-5am skip
  // window, so AM wins.
  { name: "trash_at_7_after_7pm",   result: run("take out the trash at 7", MON_20_00) },
  { name: "lucky_ones_saturday",    result: run("Lucky Ones Saturday at 4 for 3 hours", MON_10_23) },

  // === User-specified intent: tomorrow at 4 (at 6pm) → 4pm tomorrow ====
  { name: "tomorrow_at_4_pm_intent", result: run("Coffee tomorrow at 4", MON_18_00) },
  // Same intent at 7am: still 4pm today (PM default for 4).
  { name: "at_4_morning_pm_default", result: run("Dinner at 4", TUE_07_00) },
  // Explicit "at 4am" survives the heuristic.
  { name: "at_4_am_explicit",        result: run("Run at 4am", TUE_07_00) },

  // === Explicit AM/PM, noon, midnight ==================================
  { name: "noon",        result: run("Lunch at noon", MON_10_23) },
  { name: "midnight",    result: run("Wake at midnight", MON_10_23) },
  { name: "explicit_pm", result: run("Dentist at 3pm", MON_10_23) },
  { name: "explicit_am", result: run("Run at 9am", MON_10_23) },

  // === Always-future ===================================================
  // 9am at 10:23am → tomorrow 9am.
  { name: "future_roll_explicit_am", result: run("Standup at 9am", MON_10_23) },
  // 8 with no am/pm — at 10:23am, 8am has already passed but 8pm is
  // still future, so the nearest-future rule picks 8pm today.
  { name: "future_roll_ambiguous_8", result: run("Standup at 8", MON_10_23) },

  // === Duration variants (mirror speak/durations.rb) ==================
  { name: "dur_for_20m",        result: run("Standup for 20m", MON_10_23) },
  { name: "dur_for_an_hour",    result: run("Coffee for an hour", MON_10_23) },
  { name: "dur_half_hour",      result: run("Walk for half hour", MON_10_23) },
  { name: "dur_compound",       result: run("Hospital visit for 1h30m", MON_10_23) },
  { name: "dur_no_for",         result: run("30 minute walk", MON_10_23) },
  // The duration appears before the location; "at Costco" gets split off
  // as a location. Mirrors the spirit of the durations.rb "20 minutes at
  // Costco" case (which exercises duration extraction in isolation).
  { name: "dur_minute_at_end",  result: run("Costco run 20 minutes", MON_10_23) },

  // === Relative offsets ================================================
  { name: "rel_in_3_hours",     result: run("Meeting in 3 hours", MON_10_23) },
  { name: "rel_in_30_min",      result: run("Stretch in 30 minutes", MON_10_23) },
  { name: "rel_from_now",       result: run("Coffee 45 minutes from now", MON_10_23) },
  { name: "rel_in_a_week",      result: run("Project review in a week", MON_10_23) },

  // === Weak day words ==================================================
  { name: "this_evening",       result: run("Dinner this evening", MON_10_23) },
  { name: "tomorrow_morning",   result: run("Workout tomorrow morning", MON_10_23) },
  { name: "in_the_afternoon",   result: run("Errands in the afternoon", MON_10_23) },

  // === Days of week ====================================================
  { name: "next_monday",        result: run("Sprint planning next Monday", MON_10_23) },
  { name: "this_saturday",      result: run("BBQ this Saturday", MON_10_23) },
  { name: "next_saturday",      result: run("BBQ next Saturday", MON_10_23) },
  { name: "bare_friday",        result: run("Demo Friday at 2", MON_10_23) },

  // === Date forms ======================================================
  { name: "ordinal_this_month", result: run("Dentist on the 25th", MON_10_23) },
  { name: "ordinal_next_month", result: run("Dentist on the 16th", MON_10_23) },  // Jun 16 < Jun 22 → July 16
  { name: "month_day",          result: run("Trip June 24", MON_10_23) },
  { name: "abbr_month_day",     result: run("Doc Jul 4", MON_10_23) },
  { name: "month_day_with_year", result: run("Conference January 15 2027", MON_10_23) },
  { name: "slash_date",         result: run("Lunch 7/4", MON_10_23) },

  // Ordinal-day month roll for nonexistent days (Feb has no 30th).
  { name: "ordinal_feb_30",     result: run("Reschedule on the 30th", FEB_05) },

  // === Location ========================================================
  // Bare "at X" where X isn't a time → location.
  { name: "loc_costco",            result: run("Groceries at Costco", MON_10_23) },
  // Multi-word, capitalized location keeps its case + words intact.
  { name: "loc_lucky_ones",        result: run("Show at Lucky Ones", MON_10_23) },
  // Time + location side by side. The time wins the first `at`; the
  // trailing `at <place>` becomes location.
  { name: "loc_with_time",         result: run("Dinner at 6pm at Texas Roadhouse", MON_10_23) },
  // Day + time + location.
  { name: "loc_with_day_and_time", result: run("Meeting Friday at 2pm at the office", MON_10_23) },
  // Pure-location, no time hint — defaults to next top of hour.
  { name: "loc_no_time",           result: run("Lunch at Sam's", MON_10_23) },
  // Relative offset + location.
  { name: "loc_with_relative",     result: run("Stretch in 30 minutes at the gym", MON_10_23) },
  // "at noon" must NOT be misread as a location.
  { name: "loc_noon_is_time",      result: run("Lunch at noon", MON_10_23) },

  // === All-day events =================================================
  // `all day` keyword → midnight start, 1-day duration.
  { name: "allday_single",      result: run("Birthday all day Saturday", MON_10_23) },
  // `all-day` hyphenated also matches.
  { name: "allday_hyphenated",  result: run("Vacation all-day Friday", MON_10_23) },
  // Multi-day all-day via "for N days".
  { name: "allday_multi_day",   result: run("Trip all day for 3 days", MON_10_23) },
  // Any clock-time in an all-day phrase is ignored (the user opted in
  // to all-day explicitly).
  { name: "allday_time_ignored", result: run("Conference all day at 9am Tuesday", MON_10_23) },
  // Always-future: today at 6pm + "all day today" should KEEP today
  // (event still happening) — not roll to tomorrow.
  { name: "allday_today_after_noon", result: run("Holiday all day today", new Date(2026, 5, 22, 18, 0)) },

  // === Default-time half-hour snapping ================================
  // Boundary cases for nextHalfHour. The reference time is on the
  // various edges so each path in the helper is exercised.
  { name: "half_at_10_00", result: run("alarm", new Date(2026, 5, 22, 10, 0, 0)) },
  { name: "half_at_10_01", result: run("alarm", new Date(2026, 5, 22, 10, 1, 0)) },
  { name: "half_at_10_29", result: run("alarm", new Date(2026, 5, 22, 10, 29, 0)) },
  { name: "half_at_10_30", result: run("alarm", new Date(2026, 5, 22, 10, 30, 0)) },
  { name: "half_at_10_31", result: run("alarm", new Date(2026, 5, 22, 10, 31, 0)) },
  { name: "half_at_10_59", result: run("alarm", new Date(2026, 5, 22, 10, 59, 0)) },
  // "doit in 4 days" at MON Jun 22 1:12 PM — user's actual example.
  // 1:12pm → next half-hour = 1:30pm; +4 days = Fri Jun 26 at 1:30pm.
  { name: "rel_in_4_days_user", result: run("doit in 4 days", new Date(2026, 5, 22, 13, 12)) },

  // Typed at 10:57pm, for another day.
  { name: "late_other_day", result: run("Cancel membership Feb 1", new Date(2026, 11, 26, 22, 57)) },
  { name: "late_in_4_days", result: run("doit in 4 days", new Date(2026, 5, 22, 22, 57)) },

  // === Errors ==========================================================
  { name: "empty",               result: run("", MON_10_23) },
  { name: "no_name_only_time",   result: run("at 4pm", MON_10_23) },

  // === Nearest-future ambiguous hour (12am-5am skip window) ============
  // 9 at 10:23am → 9am has passed, 9pm is future → 9pm today.
  { name: "ambig_9_morning",  result: run("Storage at 9", MON_10_23) },
  // 9 at 7am → 9am still future, 9am < 9pm → 9am today.
  { name: "ambig_9_early_morning", result: run("Storage at 9", TUE_07_00) },
  // 3 at 4pm → 3am tomorrow is the next occurrence, but 3am is in
  // the 12am-5am skip window → bump to 3pm tomorrow.
  { name: "ambig_3_after_3pm",     result: run("Storage at 3", new Date(2026, 5, 22, 16, 0)) },
  // 12 at 1pm → next 12 = midnight tonight, but that's in the skip
  // window → bump to next noon.
  { name: "ambig_12_after_noon",   result: run("Storage at 12", new Date(2026, 5, 22, 13, 0)) },
  // "tomorrow at 8" at 6pm → tomorrow's AM occurrence (8am) is sooner
  // than tomorrow's PM occurrence (8pm) and 8 is outside the skip
  // window → 8am tomorrow.
  { name: "ambig_tomorrow_at_8",   result: run("Standup tomorrow at 8", MON_18_00) },

  // === From-to range ===================================================
  { name: "range_from_8_to_10",          result: run("Storage from 8 to 10", MON_10_23) },
  { name: "range_from_8_until_10",       result: run("Storage from 8 until 10", MON_10_23) },
  // Explicit meridiems propagate when one end is bare ("from 8 to 10pm").
  { name: "range_from_8_to_10pm",        result: run("Storage from 8 to 10pm", MON_10_23) },
  { name: "range_from_8am_to_10",        result: run("Storage from 8am to 10", MON_10_23) },
  // Multi-hour with explicit AM range starting earlier than now.
  { name: "range_from_9am_to_11am",      result: run("Standup from 9am to 11am", MON_10_23) },
  // Noon/midnight tokens inside the range.
  { name: "range_from_noon_to_3pm",      result: run("Conference from noon to 3pm", MON_10_23) },
  // Half-hour minutes.
  { name: "range_from_8_30_to_10",       result: run("Storage from 8:30 to 10pm", MON_10_23) },
  // Overnight: "from 11pm to 1am" → end on the next day.
  { name: "range_overnight",             result: run("Watch from 11pm to 1am", MON_10_23) },
  // Day hint + range stays on that day.
  { name: "range_with_day_hint",         result: run("Show from 7 to 9 on Friday", MON_10_23) },

  // === Agenda routing ==================================================
  // Trailing agenda name routes the event; " to Costco" is stripped.
  { name: "agenda_routes_costco",   result: runFull(
    "Storage at 5 to Costco", MON_10_23, { agendas: [{ id: 42, name: "Costco" }, { id: 1, name: "Personal" }] },
  ) },
  // No matching agenda → input stays whole, agendaId null.
  { name: "agenda_no_match",        result: runFull(
    "Drive to Costco at 5", MON_10_23, { agendas: [{ id: 1, name: "Personal" }] },
  ) },
  // Multi-word agenda name wins over a substring agenda anywhere.
  { name: "agenda_longest_wins",    result: runFull(
    "Disneyland tomorrow to Family Trips", MON_10_23, {
      agendas: [{ id: 7, name: "Family Trips" }, { id: 8, name: "Family" }],
    },
  ) },
  // Case-insensitive match.
  { name: "agenda_case_insensitive", result: runFull(
    "Storage at 5 to costco", MON_10_23, { agendas: [{ id: 42, name: "Costco" }] },
  ) },
  // Agenda match must run BEFORE location — otherwise the greedy `at
  // <...>$` LOCATION_RE would swallow " to Work" into the location.
  { name: "agenda_before_location", result: runFull(
    "Coffee at Blue Bottle to Work", MON_10_23, { agendas: [{ id: 42, name: "Work" }] },
  ) },
  // Range grammar coexists — internal "from X to Y" stays inside the
  // range, only " to <Agenda>" routes.
  { name: "agenda_with_range",      result: runFull(
    "Meeting from 2 to 4pm to Work", MON_10_23, { agendas: [{ id: 42, name: "Work" }] },
  ) },
  // Mid-input match: "to Work" sits before the time clause.
  { name: "agenda_mid_input",       result: runFull(
    "Coffee to Work at 9am", MON_10_23, { agendas: [{ id: 42, name: "Work" }] },
  ) },
  // Normalization: lowercased user text matches title-cased agenda.
  { name: "agenda_norm_lowercase",  result: runFull(
    "Standup to ours at 9am", MON_10_23, { agendas: [{ id: 7, name: "Ours" }] },
  ) },
  // Normalization: agenda name has emoji + spaces → user typing the
  // plain lowercased alphanumerics still matches.
  { name: "agenda_norm_emoji",      result: runFull(
    "Standup to ours at 9am", MON_10_23, { agendas: [{ id: 7, name: "Ours ✨" }] },
  ) },
  // Normalization: user types full decorated form → matches too.
  { name: "agenda_norm_emoji_typed", result: runFull(
    "Standup to Ours ✨ at 9am", MON_10_23, { agendas: [{ id: 7, name: "Ours ✨" }] },
  ) },
  // Normalization: multi-word agenda name matches with any spacing.
  { name: "agenda_norm_multi_word", result: runFull(
    "Vacation to family trips next week", MON_10_23, { agendas: [{ id: 7, name: "Family Trips" }] },
  ) },
  // Longest normalized name wins even when both are decorated with
  // emoji ("Family Trips ✨" beats "Family").
  { name: "agenda_norm_longest_wins", result: runFull(
    "Vacation to family trips tomorrow", MON_10_23, {
      agendas: [{ id: 7, name: "Family Trips ✨" }, { id: 8, name: "Family" }],
    },
  ) },

  // === Quick Add example chips (verbatim from _quick_add_modal.html.erb)
  // Locks each chip string against grammar drift — if any chip stops
  // parsing to something sensible, the modal is teaching a broken
  // pattern.
  { name: "chip_trash",             result: run("Take out the trash", MON_10_23) },
  { name: "chip_dentist_9am",       result: run("Dentist at 9am", MON_10_23) },
  { name: "chip_coffee_location",   result: run("Coffee at Blue Bottle tomorrow", MON_10_23) },
  { name: "chip_range",             result: run("Meeting from 2 to 4pm", MON_10_23) },
  { name: "chip_relative",          result: run("Standup in 30 minutes", MON_10_23) },
  { name: "bare_clock_day",         result: run("Ice skating Saturday 2pm", MON_10_23) },
  { name: "bare_clock_minutes",     result: run("Standup 9:30", MON_10_23) },
  { name: "bare_number_kept",       result: run("Room 4 cleanup tomorrow", MON_10_23) },
  { name: "chip_lucky_ones",        result: run("Lucky Ones Saturday at 4 for 3 hours", MON_10_23) },
  { name: "chip_ordinal",           result: run("Rent due on the 1st", MON_10_23) },
  { name: "chip_multi_day_allday",  result: run("Vacation all day for 3 days", MON_10_23) },
  { name: "chip_agenda_routing",    result: runFull(
    "Team lunch at 12 to Work", MON_10_23, { agendas: [{ id: 42, name: "Work" }, { id: 1, name: "Personal" }] },
  ) },

  // === Said every which way ============================================
  ...[
    "Games on Thursday at 6 pm for 5 h on ours",
    "Games Thursday 6pm 5h ours",
    "Games on ours Thursday 6-11pm",
    "Ours: soccer Saturday 4",
    "Date night Friday 7:30pm at Texas Roadhouse on ours",
    "Lisa birthday on lopez",
    "Family game night Friday 7pm",
    "Go to work tomorrow at 9",
    "Dinner 6pm to 8pm friday",
    "Dinner tomorrow at 7",
    "Haircut half past 3 tomorrow",
    "Meeting tomorrow at 10 until 11:30",
    "Flight 18:45 tomorrow",
    "Movie at 8 at night",
    "Trip July 3-8",
    "Camping Friday through Sunday",
    "Dentist Thursday, June 25 at 3pm",
    "Dentist 24 June 3pm",
    "Call mom in 2 hours for 30 minutes",
    "Read chapters 3-5 tomorrow",
    "Take a day off",
    "Check in tomorrow at 3pm",
    "Dinner at 123 Main St Friday 6pm",
    "Sun Valley trip Friday",
    "Sat prep class Tuesday 5pm",
    "Mow lawn Sat 9am, trash Sun",
    "Lunch with April 12:30",
    "Black Friday shopping",
    "Good Friday service 7pm",
    "Sunday school 9am",
    "Second Saturday brunch",
    "SAT Saturday 8am",
    "Clean gutters second Saturday in October",
    "Vet Wed 24th 2:30",
    "Lunch with Sam 12-1",
    "Lunch for 3-4 people",
    "Costco run 5ish",
    "Oil change 8a tomorrow",
    "Section 8a meeting Friday",
    "Doctor Monday 10.30",
    "Pay $10.30 to Bob Friday",
    "Mammogram 10/15 0900",
    "Event 10/15 2030",
    "Midnight mass Dec 24",
    "Noon concert Friday",
    "Wake up 5:30 tomorrow",
    "Costco run at 5 tomorrow",
    "Gym at 5",
    "Back to school night Thursday 6:30",
    "School drop off Thursday 8",
    "Table for 4 at 7 Friday",
    "Party tonight 10-1",
    "Meeting 10-10:30 tomorrow",
    "Sleepover Friday 6 to Saturday 10am",
    "Conference Oct 5 9am to Oct 7 5pm",
    "Party Dec 31 9pm to Jan 1 1am",
    "Trip Mon-Fri",
    "Dentist Thursday, Friday off",
    "PT Oct 5 9am for 6 weeks",
  ].map((said) => ({
    name:   `said: ${said}`,
    result: runFull(said, MON_10_23, { agendas: [{ id: 1, name: "Ours 💕" }, { id: 2, name: "Lopez Family" }, { id: 3, name: "Work" }] }),
  })),

  // === Repeating ======================================================
  ...[
    "Swim every Tuesday at 4",
    "Swim every Tuesday and Thursday at 4 for 45 minutes on ours",
    "Swim lessons Tuesdays at 4 until June 30",
    "Soccer Mondays and Wednesdays 6-8pm",
    "Standup every weekday at 9",
    "Vitamins every morning at 8",
    "Date night every other Friday at 7",
    "Rent on the 1st and 15th of every month",
    "Book club last Friday of the month at 7pm",
    "Anniversary every June 5",
    "Class every Monday at 6 for 8 weeks",
    "Class every Monday at 6, 10 times",
    "Class every Tuesday at 6 starting July 7 until August 25",
    "Weekly review Monday at 9",
    "Daily bread pickup tomorrow",
    "Swim lessons mon-fri 4pm",
    "Swim Mon Wed Fri 4pm for 6 weeks",
    "Swim MWF 4pm",
    "Yoga tues thurs 6am",
    "Garage sale sat & sun 8-2",
    "School play next Friday and Saturday 7pm",
    "Gym mon-fri 6am until July 24",
    "Piano Tuesday 4 for 6 weeks",
    "Sunday school every Sunday 9am",
  ].map((said) => {
    const parsed = parseQuickAdd(said, { now: MON_10_23, agendas: [{ id: 1, name: "Ours" }] });
    const { series } = parsed;
    return {
      name:   `repeats: ${said}`,
      result: Object.assign(describe(parsed), {
        repeats: series && repeatWords(series), until: series?.until_on || null, count: series?.occurrence_count || null,
      }),
    };
  }),
  // === AM or PM, picked by hand ========================================
  ...[["Standup at 8", "8:00"], ["Standup at 8", "9:00"], ["Standup at 8pm", "8:00"], ["Games Friday 8-10", "8:00"]].map(([said, time]) => {
    const half = said.startsWith("Games") ? "pm" : "am";
    const parsed = parseQuickAdd(said, { now: MON_10_23, meridiem: { time, half } });
    return { name: `half: ${said}, ${time}`, result: Object.assign(describe(parsed), { clock: parsed.clock }) };
  }),

  // === Default-date fallback ===========================================
  // Caller-supplied `defaultDate` — the Day/Week page's currently-viewed
  // date — takes over when the input carries no date hint, so a quick
  // add on Fri Jul 3 while viewing Mon Jun 22 lands on Jun 22.
  { name: "default_date_no_hint", result: run("Standup at 9am", new Date(2026, 6, 3, 8, 0), { defaultDate: "2026-06-22" }) },
  // Explicit day hint wins over defaultDate — "tomorrow" beats the
  // viewed date so the user's typed intent isn't silently overridden.
  { name: "default_date_hint_wins", result: run("Standup tomorrow at 9am", new Date(2026, 6, 3, 8, 0), { defaultDate: "2026-06-22" }) },
  // Malformed defaultDate is ignored, parser falls back to startOfDay(now).
  { name: "default_date_malformed", result: run("Standup at 9am", MON_10_23, { defaultDate: "not-a-date" }) },

  // === Pure duration probes (extractDuration only) =====================
  { name: "dur_probe_1h30m",  result: { minutes: extractDuration("1h30m").minutes } },
  { name: "dur_probe_half",   result: { minutes: extractDuration("for half hour").minutes } },
  { name: "dur_probe_ham",    result: { minutes: extractDuration("Eat ham at 5pm").minutes } },
  { name: "dur_probe_9am",    result: { minutes: extractDuration("Coffee tomorrow at 9am").minutes } },
  { name: "dur_probe_empty",  result: { minutes: extractDuration("").minutes } },
];

// Read in a zone whose clocks go back inside the trip (Nov 1, 2026).
process.env.TZ = "America/Denver";
cases.push({ name: "all_day_across_clock_change", result: run("Trip Oct 30 - Nov 3", new Date(2026, 5, 22, 10, 23)) });

process.stdout.write(JSON.stringify({ cases }));

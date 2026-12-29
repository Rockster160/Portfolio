require "rails_helper"

# Locks the natural-language parser for the Agenda Quick Add modal at
# the same capability tier as `::Parsing::Times` + `::Parsing::Durations`.
# Every case sets an explicit `now` so the assertions don't drift with
# wall clock. Sections are organized as: (1) original three user
# examples, (2) always-future + PM-default intent calls, (3) every
# grammar feature (explicit AM/PM, noon/midnight, durations, relative
# offsets, weak day words, weekday hints, date forms), (4) "on the Nth"
# regression, (5) error cases, (6) duration-only probes.
RSpec.describe "AgendaQuickAddParser (JS-side)" do
  let(:by_name) {
    JsRunner.output("spec/javascript/quick_add_parser_runner.js", symbolize: true)[:cases]
      .to_h { |c| [c[:name].to_sym, c[:result]] }
  }

  describe "quick add example chips" do
    it "chip: `Take out the trash` — bare name, next half-hour, 60 min" do
      r = by_name[:chip_trash]
      expect(r).to include(ok: true, name: "Take out the trash", durationMin: 60, allDay: false)
    end

    it "chip: `Dentist at 9am` — explicit AM clock" do
      r = by_name[:chip_dentist_9am]
      expect(r).to include(ok: true, name: "Dentist", durationMin: 60)
    end

    it "chip: `Coffee at Blue Bottle tomorrow` — location + day" do
      r = by_name[:chip_coffee_location]
      expect(r).to include(ok: true, name: "Coffee", location: "Blue Bottle", dayHint: "tomorrow")
    end

    it "chip: `Meeting from 2 to 4pm` — from-to range" do
      r = by_name[:chip_range]
      expect(r).to include(ok: true, name: "Meeting", durationMin: 120)
      expect(r[:startsAt]).to eq("2026-06-22 14:00")
      expect(r[:endsAt]).to   eq("2026-06-22 16:00")
    end

    it "chip: `Standup in 30 minutes` — relative offset" do
      r = by_name[:chip_relative]
      expect(r).to include(ok: true, name: "Standup", durationMin: 60)
      # MON_10_23 + 30 min = 10:53.
      expect(r[:startsAt]).to eq("2026-06-22 10:53")
    end

    it "takes a clock without `at` if it has am/pm or minutes", :aggregate_failures do
      expect(by_name[:bare_clock_day]).to include(name: "Ice skating", startsAt: "2026-06-27 14:00")
      expect(by_name[:bare_clock_minutes]).to include(name: "Standup", startsAt: "2026-06-22 21:30")
      expect(by_name[:bare_number_kept]).to include(ok: true, name: "Room 4 cleanup")
    end

    it "chip: `Rent due on the 1st` — ordinal date" do
      r = by_name[:chip_ordinal]
      expect(r).to include(ok: true, name: "Rent due")
      # Jun 1 already passed → next month's 1st (July 1).
      expect(r[:startsAt]).to start_with("2026-07-01")
    end

    it "chip: `Vacation all day for 3 days` — multi-day all-day" do
      r = by_name[:chip_multi_day_allday]
      expect(r).to include(ok: true, name: "Vacation", allDay: true, durationMin: 4320)
    end

    it "chip: `Team lunch at 12 to Work` — agenda routing + time" do
      r = by_name[:chip_agenda_routing]
      expect(r).to include(ok: true, name: "Team lunch", agendaId: 42)
      expect(r[:startsAt]).to eq("2026-06-22 12:00")
    end
  end

  describe "the three example inputs" do
    it "no-time input snaps to the next half-hour, 60-min default" do
      r = by_name[:trash_no_time]
      expect(r).to include(ok: true, name: "take out the trash", durationMin: 60)
      # MON_10_23 (10:23am) → next half-hour = 10:30.
      expect(r[:startsAt]).to eq("2026-06-22 10:30")
      expect(r[:endsAt]).to   eq("2026-06-22 11:30")
    end

    it "`at 7` at 10:23am → 7pm same day (PM default + future)" do
      r = by_name[:trash_at_7_morning]
      expect(r[:startsAt]).to eq("2026-06-22 19:00")
    end

    it "`at 7` at 8pm → 7am tomorrow (nearest-future occurrence, 7 is outside 12am-5am skip)" do
      r = by_name[:trash_at_7_after_7pm]
      expect(r[:startsAt]).to eq("2026-06-23 07:00")
    end

    it "`Saturday at 4 for 3 hours` → next Saturday 4pm, 180-minute duration" do
      r = by_name[:lucky_ones_saturday]
      expect(r[:name]).to eq("Lucky Ones")
      expect(r[:durationMin]).to eq(180)
      expect(r[:startsAt]).to eq("2026-06-27 16:00")
      expect(r[:endsAt]).to   eq("2026-06-27 19:00")
    end
  end

  describe "PM-default + always-future intent" do
    it "`tomorrow at 4` at 6pm → 4pm tomorrow (user's stated example)" do
      expect(by_name[:tomorrow_at_4_pm_intent][:startsAt]).to eq("2026-06-23 16:00")
    end

    it "`at 4` in the morning still defaults to 4pm today" do
      expect(by_name[:at_4_morning_pm_default][:startsAt]).to eq("2026-06-23 16:00")
    end

    it "explicit `4am` overrides the PM heuristic" do
      expect(by_name[:at_4_am_explicit][:startsAt]).to eq("2026-06-24 04:00")
    end

    it "ambiguous `at 8` picks 8pm same day when 8am has passed (nearest future)" do
      # 10:23 → 8am has passed, 8pm is still future → 8pm today.
      expect(by_name[:future_roll_ambiguous_8][:startsAt]).to eq("2026-06-22 20:00")
    end

    it "explicit `at 9am` past-due rolls forward 24h" do
      expect(by_name[:future_roll_explicit_am][:startsAt]).to eq("2026-06-23 09:00")
    end
  end

  describe "noon / midnight / explicit am/pm" do
    it("noon")        { expect(by_name[:noon][:startsAt]).to        eq("2026-06-22 12:00") }
    it("midnight")    { expect(by_name[:midnight][:startsAt]).to    eq("2026-06-23 00:00") }
    it("explicit pm") { expect(by_name[:explicit_pm][:startsAt]).to eq("2026-06-22 15:00") }
    it("explicit am") { expect(by_name[:explicit_am][:startsAt]).to eq("2026-06-23 09:00") }
  end

  describe "duration parsing (mirrors speak/durations)" do
    it("for 20m") { expect(by_name[:dur_for_20m][:durationMin]).to eq(20) }
    it("for an hour") { expect(by_name[:dur_for_an_hour][:durationMin]).to eq(60) }
    it("half hour") { expect(by_name[:dur_half_hour][:durationMin]).to eq(30) }
    it("compound 1h30m") { expect(by_name[:dur_compound][:durationMin]).to eq(90) }
    it("no leading 'for' (30 minute walk)") { expect(by_name[:dur_no_for][:durationMin]).to eq(30) }
    it("trailing duration") { expect(by_name[:dur_minute_at_end][:durationMin]).to eq(20) }

    it("strips duration so it doesn't bleed into the name") do
      expect(by_name[:dur_compound][:name]).to eq("Hospital visit")
      expect(by_name[:dur_no_for][:name]).to   eq("walk")
    end

    it("ignores duration-like substrings inside words (ham, 9am, Birmingham)") do
      # Pure-probe cases — call extractDuration directly. These mirror the
      # Ruby-side ::Parsing::Durations specs.
      expect(by_name[:dur_probe_ham]).to   eq(minutes: 0)
      expect(by_name[:dur_probe_9am]).to   eq(minutes: 0)
      expect(by_name[:dur_probe_empty]).to eq(minutes: 0)
    end

    it("recognizes compound 1h30m as 90 minutes via extractDuration") do
      expect(by_name[:dur_probe_1h30m]).to eq(minutes: 90)
    end

    it("'half hour' alone is 30 minutes via extractDuration") do
      expect(by_name[:dur_probe_half]).to eq(minutes: 30)
    end
  end

  describe "relative offsets" do
    it("'in 3 hours' from 10:23 → 13:23") do
      expect(by_name[:rel_in_3_hours][:startsAt]).to eq("2026-06-22 13:23")
    end
    it("'in 30 minutes' from 10:23 → 10:53") do
      expect(by_name[:rel_in_30_min][:startsAt]).to eq("2026-06-22 10:53")
    end
    it("'45 minutes from now' from 10:23 → 11:08") do
      expect(by_name[:rel_from_now][:startsAt]).to eq("2026-06-22 11:08")
    end
    it("'in a week' uses next-half-hour as the base time (day-level offset)") do
      # 10:23 → next half-hour = 10:30, then + 1 week = same time next Mon.
      expect(by_name[:rel_in_a_week][:startsAt]).to eq("2026-06-29 10:30")
    end
  end

  describe "weak day words (require a qualifier)" do
    it("'this evening' → 6pm today") do
      expect(by_name[:this_evening][:startsAt]).to eq("2026-06-22 18:00")
    end
    it("'tomorrow morning' → 8am tomorrow") do
      expect(by_name[:tomorrow_morning][:startsAt]).to eq("2026-06-23 08:00")
    end
    it("'in the afternoon' → 2pm today") do
      expect(by_name[:in_the_afternoon][:startsAt]).to eq("2026-06-22 14:00")
    end
  end

  describe "weekday hints" do
    it("'next Monday' → skips the upcoming Monday (in-a-week semantics)") do
      # Mon Jun 22 → upcoming Mon = Jun 29 (a week out); "next" skips it
      # → Jul 6. Default time at 10:23 snaps to 10:30.
      expect(by_name[:next_monday][:startsAt]).to eq("2026-07-06 10:30")
    end
    it("'this Saturday' → upcoming Saturday (no skip)") do
      # Mon Jun 22 → coming Sat = Jun 27.
      expect(by_name[:this_saturday][:startsAt]).to eq("2026-06-27 10:30")
    end
    it("'next Saturday' → skips the upcoming Saturday") do
      # Mon Jun 22 → coming Sat = Jun 27; "next" skips it → Jul 4.
      expect(by_name[:next_saturday][:startsAt]).to eq("2026-07-04 10:30")
    end
    it("'Friday at 2' → coming Friday at 2pm (PM heuristic)") do
      expect(by_name[:bare_friday][:startsAt]).to eq("2026-06-26 14:00")
    end
  end

  describe "date forms" do
    it("'on the 25th' (still future this month) → Jun 25") do
      expect(by_name[:ordinal_this_month][:startsAt]).to eq("2026-06-25 10:30")
    end

    # This is the user's "on the 16th isn't working" complaint, JS side.
    it("'on the 16th' (already passed this month) → July 16" ) do
      expect(by_name[:ordinal_next_month][:startsAt]).to eq("2026-07-16 10:30")
    end

    it("'on the 30th' from Feb → Mar 30 (Feb has no 30)") do
      # FEB_05 sets now to 2026-02-05 9:00; next half-hour from 9:00
      # is 9:30.
      expect(by_name[:ordinal_feb_30][:startsAt]).to eq("2026-03-30 09:30")
    end

    it("'June 24' → Jun 24 this year") do
      expect(by_name[:month_day][:startsAt]).to eq("2026-06-24 10:30")
    end
    it("abbreviated month 'Jul 4'") do
      expect(by_name[:abbr_month_day][:startsAt]).to eq("2026-07-04 10:30")
    end
    it("month + day + explicit year") do
      expect(by_name[:month_day_with_year][:startsAt]).to eq("2027-01-15 10:30")
    end
    it("'7/4' slash format") do
      expect(by_name[:slash_date][:startsAt]).to eq("2026-07-04 10:30")
    end
  end

  describe "location parsing" do
    it "splits 'at Costco' from the event name" do
      r = by_name[:loc_costco]
      expect(r[:name]).to eq("Groceries")
      expect(r[:location]).to eq("Costco")
    end

    it "keeps multi-word capitalized locations intact ('Lucky Ones')" do
      r = by_name[:loc_lucky_ones]
      expect(r[:name]).to eq("Show")
      expect(r[:location]).to eq("Lucky Ones")
    end

    it "handles time + location in the same input ('at 6pm at Texas Roadhouse')" do
      r = by_name[:loc_with_time]
      expect(r[:name]).to eq("Dinner")
      expect(r[:location]).to eq("Texas Roadhouse")
      expect(r[:startsAt]).to eq("2026-06-22 18:00")
    end

    it "handles day + time + location" do
      r = by_name[:loc_with_day_and_time]
      expect(r[:name]).to eq("Meeting")
      expect(r[:location]).to eq("the office")
      expect(r[:startsAt]).to eq("2026-06-26 14:00")
    end

    it "extracts location even without a time hint" do
      r = by_name[:loc_no_time]
      expect(r[:name]).to eq("Lunch")
      expect(r[:location]).to eq("Sam's")
      # Default next-half-hour still applies.
      expect(r[:startsAt]).to eq("2026-06-22 10:30")
    end

    it "extracts location alongside a relative offset" do
      r = by_name[:loc_with_relative]
      expect(r[:name]).to eq("Stretch")
      expect(r[:location]).to eq("the gym")
      expect(r[:startsAt]).to eq("2026-06-22 10:53")
    end

    it "does NOT misread 'at noon' as a location" do
      r = by_name[:loc_noon_is_time]
      expect(r[:name]).to eq("Lunch")
      expect(r[:location]).to be_nil
      expect(r[:startsAt]).to eq("2026-06-22 12:00")
    end
  end

  describe "all-day events" do
    it "`all day Saturday` → midnight Saturday, allDay=true, 24-hr duration" do
      r = by_name[:allday_single]
      expect(r[:allDay]).to be true
      expect(r[:name]).to eq("Birthday")
      expect(r[:startsAt]).to eq("2026-06-27 00:00")
      expect(r[:durationMin]).to eq(1440)
    end

    it "hyphenated `all-day` matches too" do
      expect(by_name[:allday_hyphenated][:allDay]).to be true
    end

    it "`all day for 3 days` → 3-day span starting at today's midnight" do
      r = by_name[:allday_multi_day]
      expect(r[:allDay]).to be true
      expect(r[:durationMin]).to eq(4320) # 3 * 1440
      # Default day when none given is today; the always-future gate
      # checks `end <= now`, and the event's end (Thu Jun 25 midnight)
      # is in the future, so start stays at Mon Jun 22 midnight.
      expect(r[:startsAt]).to eq("2026-06-22 00:00")
      expect(r[:endsAt]).to   eq("2026-06-25 00:00")
    end

    it "clock-time hint is ignored when `all day` is present" do
      r = by_name[:allday_time_ignored]
      expect(r[:allDay]).to be true
      # Tuesday Jun 23, anchored at midnight — NOT 9am.
      expect(r[:startsAt]).to eq("2026-06-23 00:00")
    end

    it "all-day today after noon stays on today (event still happening)" do
      r = by_name[:allday_today_after_noon]
      expect(r[:allDay]).to be true
      expect(r[:startsAt]).to eq("2026-06-22 00:00")
    end
  end

  describe "next-half-hour default-time snapping" do
    # Locks every edge of the rounding rule so a future change to the
    # helper can't silently shift the default scheduling moment.
    it("10:00 → 10:30") { expect(by_name[:half_at_10_00][:startsAt]).to eq("2026-06-22 10:30") }
    it("10:01 → 10:30") { expect(by_name[:half_at_10_01][:startsAt]).to eq("2026-06-22 10:30") }
    it("10:29 → 10:30") { expect(by_name[:half_at_10_29][:startsAt]).to eq("2026-06-22 10:30") }
    it("10:30 → 11:00") { expect(by_name[:half_at_10_30][:startsAt]).to eq("2026-06-22 11:00") }
    it("10:31 → 11:00") { expect(by_name[:half_at_10_31][:startsAt]).to eq("2026-06-22 11:00") }
    it("10:59 → 11:00") { expect(by_name[:half_at_10_59][:startsAt]).to eq("2026-06-22 11:00") }

    it "applies to day-level relative offsets ('doit in 4 days' at 1:12pm → Fri 1:30pm)" do
      r = by_name[:rel_in_4_days_user]
      expect(r[:name]).to eq("doit")
      expect(r[:startsAt]).to eq("2026-06-26 13:30")
    end

    it "is 9am on another day when typed late at night" do
      expect(by_name[:late_other_day][:startsAt]).to eq("2027-02-01 09:00")
      expect(by_name[:late_in_4_days][:startsAt]).to eq("2026-06-26 09:00")
    end
  end

  describe "nearest-future ambiguous hour (skip 12am-5am)" do
    it "`Storage at 9` at 10:23am → 9pm today (9am already passed)" do
      expect(by_name[:ambig_9_morning][:startsAt]).to eq("2026-06-22 21:00")
    end

    it "`Storage at 9` at 7am → 9am today (still future, nearer than 9pm)" do
      expect(by_name[:ambig_9_early_morning][:startsAt]).to eq("2026-06-23 09:00")
    end

    it "`Storage at 3` at 4pm → 3pm tomorrow (3am tomorrow falls in skip window)" do
      expect(by_name[:ambig_3_after_3pm][:startsAt]).to eq("2026-06-23 15:00")
    end

    it "`Storage at 12` at 1pm → noon tomorrow (midnight tonight is in skip window)" do
      expect(by_name[:ambig_12_after_noon][:startsAt]).to eq("2026-06-23 12:00")
    end

    it "`tomorrow at 8` at 6pm → 8am tomorrow (nearer than 8pm on the target day)" do
      expect(by_name[:ambig_tomorrow_at_8][:startsAt]).to eq("2026-06-23 08:00")
    end
  end

  describe "from-to range" do
    it "`from 8 to 10` resolves to both ends PM (under skip+nearest-future)" do
      r = by_name[:range_from_8_to_10]
      expect(r[:startsAt]).to    eq("2026-06-22 20:00")
      expect(r[:endsAt]).to      eq("2026-06-22 22:00")
      expect(r[:durationMin]).to eq(120)
    end

    it "`from 8 until 10` works the same as `from 8 to 10`" do
      expect(by_name[:range_from_8_until_10][:startsAt]).to eq("2026-06-22 20:00")
      expect(by_name[:range_from_8_until_10][:endsAt]).to   eq("2026-06-22 22:00")
    end

    it "explicit PM on end propagates to ambiguous start (`from 8 to 10pm`)" do
      r = by_name[:range_from_8_to_10pm]
      expect(r[:startsAt]).to eq("2026-06-22 20:00")
      expect(r[:endsAt]).to   eq("2026-06-22 22:00")
    end

    it "explicit AM on start propagates to ambiguous end (`from 8am to 10`)" do
      r = by_name[:range_from_8am_to_10]
      # 8am today is past (10:23), so the always-future gate rolls both
      # ends to tomorrow.
      expect(r[:startsAt]).to eq("2026-06-23 08:00")
      expect(r[:endsAt]).to   eq("2026-06-23 10:00")
    end

    it "`from 9am to 11am` keeps both ends AM" do
      r = by_name[:range_from_9am_to_11am]
      # 11am hasn't passed yet at 10:23, so it stays today.
      expect(r[:startsAt]).to eq("2026-06-22 09:00")
      expect(r[:endsAt]).to   eq("2026-06-22 11:00")
    end

    it "`from noon to 3pm` honors the noon word" do
      r = by_name[:range_from_noon_to_3pm]
      expect(r[:startsAt]).to eq("2026-06-22 12:00")
      expect(r[:endsAt]).to   eq("2026-06-22 15:00")
    end

    it "`from 8:30 to 10pm` parses minutes on the start" do
      r = by_name[:range_from_8_30_to_10]
      expect(r[:startsAt]).to eq("2026-06-22 20:30")
      expect(r[:endsAt]).to   eq("2026-06-22 22:00")
    end

    it "overnight `from 11pm to 1am` rolls the end onto the next day" do
      r = by_name[:range_overnight]
      expect(r[:startsAt]).to eq("2026-06-22 23:00")
      expect(r[:endsAt]).to   eq("2026-06-23 01:00")
    end

    it "day hint + range stays on that day (`Show from 7 to 9 on Friday`)" do
      r = by_name[:range_with_day_hint]
      # Nearest-future picker sees AM on Friday as future + earlier
      # than PM (7 is outside the 12am-5am skip window), so it lands
      # at 7am Friday. User adds `am/pm` explicitly when they mean PM.
      expect(r[:startsAt]).to eq("2026-06-26 07:00")
      expect(r[:endsAt]).to   eq("2026-06-26 09:00")
      expect(r[:name]).to     eq("Show")
    end
  end

  describe "everyday phrasing" do
    # name, start, minutes, calendar, place
    {
      "Games on Thursday at 6 pm for 5 h on ours" =>
        ["Games", "2026-06-25 18:00", 300, 1, nil],
      "Games Thursday 6pm 5h ours" =>
        ["Games", "2026-06-25 18:00", 300, 1, nil],
      "Games on ours Thursday 6-11pm" =>
        ["Games", "2026-06-25 18:00", 300, 1, nil],
      "Ours: soccer Saturday 4" =>
        ["soccer", "2026-06-27 16:00", 60, 1, nil],
      "Date night Friday 7:30pm at Texas Roadhouse on ours" =>
        ["Date night", "2026-06-26 19:30", 60, 1, "Texas Roadhouse"],
      "Lisa birthday on lopez" =>
        ["Lisa birthday", "2026-06-22 10:30", 60, 2, nil],
      "Family game night Friday 7pm" =>
        ["Family game night", "2026-06-26 19:00", 60, nil, nil],
      "Go to work tomorrow at 9" =>
        ["Go to work", "2026-06-23 09:00", 60, nil, nil],
      "Dinner 6pm to 8pm friday" =>
        ["Dinner", "2026-06-26 18:00", 120, nil, nil],
      "Dinner tomorrow at 7" =>
        ["Dinner", "2026-06-23 19:00", 60, nil, nil],
      "Haircut half past 3 tomorrow" =>
        ["Haircut", "2026-06-23 15:30", 60, nil, nil],
      "Meeting tomorrow at 10 until 11:30" =>
        ["Meeting", "2026-06-23 10:00", 90, nil, nil],
      "Flight 18:45 tomorrow" =>
        ["Flight", "2026-06-23 18:45", 60, nil, nil],
      "Movie at 8 at night" =>
        ["Movie", "2026-06-22 20:00", 60, nil, nil],
      "Trip July 3-8" =>
        ["Trip", "2026-07-03 00:00", 8640, nil, nil],
      "Camping Friday through Sunday" =>
        ["Camping", "2026-06-26 00:00", 4320, nil, nil],
      "Dentist Thursday, June 25 at 3pm" =>
        ["Dentist", "2026-06-25 15:00", 60, nil, nil],
      "Dentist 24 June 3pm" =>
        ["Dentist", "2026-06-24 15:00", 60, nil, nil],
      "Call mom in 2 hours for 30 minutes" =>
        ["Call mom", "2026-06-22 12:23", 30, nil, nil],
      "Read chapters 3-5 tomorrow" =>
        ["Read chapters 3-5", "2026-06-23 10:30", 60, nil, nil],
      "Take a day off" =>
        ["Take a day off", "2026-06-22 10:30", 60, nil, nil],
      "Check in tomorrow at 3pm" =>
        ["Check in", "2026-06-23 15:00", 60, nil, nil],
      "Dinner at 123 Main St Friday 6pm" =>
        ["Dinner", "2026-06-26 18:00", 60, nil, "123 Main St"],
      "Sun Valley trip Friday" =>
        ["Sun Valley trip", "2026-06-26 10:30", 60, nil, nil],
      "Sat prep class Tuesday 5pm" =>
        ["Sat prep class", "2026-06-23 17:00", 60, nil, nil],
      "Mow lawn Sat 9am, trash Sun" =>
        ["Mow lawn, trash Sun", "2026-06-27 09:00", 60, nil, nil],
      "Lunch with April 12:30" =>
        ["Lunch with April", "2026-06-22 12:30", 60, nil, nil],
      "Black Friday shopping" =>
        ["Black Friday shopping", "2026-11-27 10:30", 60, nil, nil],
      "Good Friday service 7pm" =>
        ["Good Friday service", "2027-03-26 19:00", 60, nil, nil],
      "Sunday school 9am" =>
        ["Sunday school", "2026-06-28 09:00", 60, nil, nil],
      "Second Saturday brunch" =>
        ["Second Saturday brunch", "2026-06-27 10:30", 60, nil, nil],
      "SAT Saturday 8am" =>
        ["SAT", "2026-06-27 08:00", 60, nil, nil],
      "Clean gutters second Saturday in October" =>
        ["Clean gutters", "2026-10-10 10:30", 60, nil, nil],
      "Vet Wed 24th 2:30" =>
        ["Vet", "2026-06-24 14:30", 60, nil, nil],
      "Lunch with Sam 12-1" =>
        ["Lunch with Sam", "2026-06-22 12:00", 60, nil, nil],
      "Lunch for 3-4 people" =>
        ["Lunch for 3-4 people", "2026-06-22 10:30", 60, nil, nil],
      "Costco run 5ish" =>
        ["Costco run", "2026-06-22 17:00", 60, nil, nil],
      "Oil change 8a tomorrow" =>
        ["Oil change", "2026-06-23 08:00", 60, nil, nil],
      "Section 8a meeting Friday" =>
        ["Section 8a meeting", "2026-06-26 10:30", 60, nil, nil],
      "Doctor Monday 10.30" =>
        ["Doctor", "2026-06-29 10:30", 60, nil, nil],
      "Pay $10.30 to Bob Friday" =>
        ["Pay $10.30 to Bob", "2026-06-26 10:30", 60, nil, nil],
      "Mammogram 10/15 0900" =>
        ["Mammogram", "2026-10-15 09:00", 60, nil, nil],
      "Event 10/15 2030" =>
        ["Event 2030", "2026-10-15 10:30", 60, nil, nil],
      "Midnight mass Dec 24" =>
        ["Midnight mass", "2026-12-25 00:00", 60, nil, nil],
      "Noon concert Friday" =>
        ["Noon concert", "2026-06-26 12:00", 60, nil, nil],
      "Wake up 5:30 tomorrow" =>
        ["Wake up", "2026-06-23 05:30", 60, nil, nil],
      "Costco run at 5 tomorrow" =>
        ["Costco run", "2026-06-23 17:00", 60, nil, nil],
      "Gym at 5" =>
        ["Gym", "2026-06-22 17:00", 60, nil, nil],
      "Back to school night Thursday 6:30" =>
        ["Back to school night", "2026-06-25 18:30", 60, nil, nil],
      "School drop off Thursday 8" =>
        ["School drop off", "2026-06-25 08:00", 60, nil, nil],
      "Table for 4 at 7 Friday" =>
        ["Table for 4", "2026-06-26 19:00", 60, nil, nil],
      "Party tonight 10-1" =>
        ["Party", "2026-06-22 22:00", 180, nil, nil],
      "Meeting 10-10:30 tomorrow" =>
        ["Meeting", "2026-06-23 10:00", 30, nil, nil],
      "Sleepover Friday 6 to Saturday 10am" =>
        ["Sleepover", "2026-06-26 18:00", 960, nil, nil],
      "Conference Oct 5 9am to Oct 7 5pm" =>
        ["Conference", "2026-10-05 09:00", 3360, nil, nil],
      "Party Dec 31 9pm to Jan 1 1am" =>
        ["Party", "2026-12-31 21:00", 240, nil, nil],
      "Trip Mon-Fri" =>
        ["Trip", "2026-06-29 00:00", 7200, nil, nil],
      "Dentist Thursday, Friday off" =>
        ["Dentist, Friday off", "2026-06-25 10:30", 60, nil, nil],
      "PT Oct 5 9am for 6 weeks" =>
        ["PT for 6 weeks", "2026-10-05 09:00", 60, nil, nil],
    }.each do |said, expected|
      it("reads `#{said}`") do
        result = by_name[:"said: #{said}"]
        expect(result.values_at(:name, :startsAt, :durationMin, :agendaId, :location)).to eq(expected)
      end
    end
  end

  describe "repeating" do
    # name, first start, how often, last date, how many times
    {
      "Swim every Tuesday at 4" =>
        ["Swim", "2026-06-23 16:00", "Every Tuesday", nil, nil],
      "Swim every Tuesday and Thursday at 4 for 45 minutes on ours" =>
        ["Swim", "2026-06-23 16:00", "Every Tuesday and Thursday", nil, nil],
      "Swim lessons Tuesdays at 4 until June 30" =>
        ["Swim lessons", "2026-06-23 16:00", "Every Tuesday", "2026-06-30", nil],
      "Soccer Mondays and Wednesdays 6-8pm" =>
        ["Soccer", "2026-06-22 18:00", "Every Monday and Wednesday", nil, nil],
      "Standup every weekday at 9" =>
        ["Standup", "2026-06-23 09:00", "Every weekday", nil, nil],
      "Vitamins every morning at 8" =>
        ["Vitamins", "2026-06-23 08:00", "Every day", nil, nil],
      "Date night every other Friday at 7" =>
        ["Date night", "2026-06-26 19:00", "Every other week on Friday", nil, nil],
      "Rent on the 1st and 15th of every month" =>
        ["Rent", "2026-07-01 10:30", "Every month on the 1st and 15th", nil, nil],
      "Book club last Friday of the month at 7pm" =>
        ["Book club", "2026-06-26 19:00", "Last Friday of every month", nil, nil],
      "Anniversary every June 5" =>
        ["Anniversary", "2027-06-05 10:30", "Every June 5", nil, nil],
      "Class every Monday at 6 for 8 weeks" =>
        ["Class", "2026-06-22 18:00", "Every Monday", "2026-08-16", nil],
      "Class every Monday at 6, 10 times" =>
        ["Class", "2026-06-22 18:00", "Every Monday", nil, 10],
      "Class every Tuesday at 6 starting July 7 until August 25" =>
        ["Class", "2026-07-07 18:00", "Every Tuesday", "2026-08-25", nil],
      "Weekly review Monday at 9" =>
        ["Weekly review", "2026-06-29 09:00", nil, nil, nil],
      "Daily bread pickup tomorrow" =>
        ["Daily bread pickup", "2026-06-23 10:30", nil, nil, nil],
      "Swim lessons mon-fri 4pm" =>
        ["Swim lessons", "2026-06-29 16:00", "Every weekday", "2026-07-03", nil],
      "Swim Mon Wed Fri 4pm for 6 weeks" =>
        ["Swim", "2026-06-29 16:00", "Every Monday, Wednesday and Friday", "2026-08-09", nil],
      "Swim MWF 4pm" =>
        ["Swim", "2026-06-29 16:00", "Every Monday, Wednesday and Friday", "2026-07-03", nil],
      "Yoga tues thurs 6am" =>
        ["Yoga", "2026-06-23 06:00", "Every Tuesday and Thursday", "2026-06-25", nil],
      "Garage sale sat & sun 8-2" =>
        ["Garage sale", "2026-06-27 08:00", "Every Sunday and Saturday", "2026-06-28", nil],
      "School play next Friday and Saturday 7pm" =>
        ["School play", "2026-07-03 19:00", "Every Friday and Saturday", "2026-07-04", nil],
      "Gym mon-fri 6am until July 24" =>
        ["Gym", "2026-06-29 06:00", "Every weekday", "2026-07-24", nil],
      "Piano Tuesday 4 for 6 weeks" =>
        ["Piano", "2026-06-23 16:00", "Every Tuesday", "2026-08-03", nil],
      "Sunday school every Sunday 9am" =>
        ["Sunday school", "2026-06-28 09:00", "Every Sunday", nil, nil],
    }.each do |said, expected|
      it("reads `#{said}`") do
        result = by_name[:"repeats: #{said}"]
        expect(result.values_at(:name, :startsAt, :repeats, :until, :count)).to eq(expected)
      end
    end
  end

  describe "am or pm picked by hand" do
    it "settles a time typed without either, for that time only", :aggregate_failures do
      expect(by_name[:"half: Standup at 8, 8:00"]).to include(
        startsAt: "2026-06-23 08:00", clock: { time: "8:00", half: "am" },
      )
      expect(by_name[:"half: Standup at 8, 9:00"]).to include(startsAt: "2026-06-22 20:00")
      expect(by_name[:"half: Standup at 8pm, 8:00"]).to include(startsAt: "2026-06-22 20:00", clock: nil)
      expect(by_name[:"half: Games Friday 8-10, 8:00"]).to include(
        startsAt: "2026-06-26 20:00", endsAt: "2026-06-26 22:00",
      )
    end
  end

  describe "agenda routing" do
    it "trailing agenda name routes the event and strips ` to <name>`" do
      r = by_name[:agenda_routes_costco]
      expect(r[:agendaId]).to eq(42)
      expect(r[:name]).to     eq("Storage")
      expect(r[:startsAt]).to eq("2026-06-22 17:00")
    end

    it "no agenda match → agendaId nil, input stays intact" do
      r = by_name[:agenda_no_match]
      expect(r[:agendaId]).to be_nil
      # "Drive to Costco" is the event name; "at 5" is the time.
      expect(r[:name]).to     eq("Drive to Costco")
      expect(r[:startsAt]).to eq("2026-06-22 17:00")
    end

    it "longest agenda name wins over a substring match" do
      r = by_name[:agenda_longest_wins]
      expect(r[:agendaId]).to eq(7)
      expect(r[:name]).to     eq("Disneyland")
    end

    it "agenda match is case-insensitive" do
      r = by_name[:agenda_case_insensitive]
      expect(r[:agendaId]).to eq(42)
      expect(r[:name]).to     eq("Storage")
    end

    it "agenda match runs BEFORE location so `at X to Agenda` splits cleanly" do
      r = by_name[:agenda_before_location]
      expect(r[:agendaId]).to eq(42)
      expect(r[:name]).to     eq("Coffee")
      expect(r[:location]).to eq("Blue Bottle")
    end

    it "range grammar (`from X to Y`) coexists with agenda routing" do
      r = by_name[:agenda_with_range]
      expect(r[:agendaId]).to eq(42)
      expect(r[:name]).to     eq("Meeting")
      expect(r[:durationMin]).to eq(120)
      expect(r[:startsAt]).to eq("2026-06-22 14:00")
      expect(r[:endsAt]).to   eq("2026-06-22 16:00")
    end

    it "agenda match works mid-input, not just at the tail" do
      r = by_name[:agenda_mid_input]
      expect(r[:agendaId]).to eq(42)
      expect(r[:name]).to     eq("Coffee")
      expect(r[:startsAt]).to eq("2026-06-22 09:00").or eq("2026-06-23 09:00")
    end

    it "normalized match: lowercase user text hits title-cased agenda name" do
      r = by_name[:agenda_norm_lowercase]
      expect(r[:agendaId]).to eq(7)
      expect(r[:name]).to     eq("Standup")
    end

    it "normalized match: agenda name with emoji hit by plain lowercase text" do
      r = by_name[:agenda_norm_emoji]
      expect(r[:agendaId]).to eq(7)
      expect(r[:name]).to     eq("Standup")
    end

    it "normalized match: user types decorated form and it still routes" do
      r = by_name[:agenda_norm_emoji_typed]
      expect(r[:agendaId]).to eq(7)
      expect(r[:name]).to     eq("Standup")
    end

    it "normalized match: multi-word agenda name with flexible whitespace" do
      r = by_name[:agenda_norm_multi_word]
      expect(r[:agendaId]).to eq(7)
      expect(r[:name]).to     eq("Vacation")
    end

    it "normalized-longest tiebreaker: `Family Trips ✨` beats `Family`" do
      r = by_name[:agenda_norm_longest_wins]
      expect(r[:agendaId]).to eq(7)
      expect(r[:name]).to     eq("Vacation")
    end
  end

  describe "defaultDate fallback" do
    it "uses caller-supplied defaultDate when input has no date hint" do
      r = by_name[:default_date_no_hint]
      # "Standup at 9am" on 2026-07-03 with defaultDate=2026-06-22 →
      # lands 2026-06-22 09:00, always-future gate would normally roll
      # since 9am on Jun 22 is well past Jul 3, but the user asked for
      # the viewed date so we treat the always-future gate + past-hour
      # combo as intentional. Assertion: date is Jun 22.
      expect(r[:startsAt]).to start_with("2026-06-22")
    end

    it "explicit day hint in input overrides defaultDate" do
      r = by_name[:default_date_hint_wins]
      # "tomorrow" from 2026-07-03 = 2026-07-04, not 2026-06-22.
      expect(r[:startsAt]).to start_with("2026-07-04")
    end

    it "malformed defaultDate is ignored" do
      r = by_name[:default_date_malformed]
      # Falls back to startOfDay(MON_10_23) = 2026-06-22, then 9am has
      # passed so always-future gate rolls to Jun 23.
      expect(r[:startsAt]).to start_with("2026-06-23")
    end
  end

  describe "errors" do
    it "empty input is rejected" do
      expect(by_name[:empty]).to eq(ok: false, error: "empty")
    end
    it "input with no name (only time) is rejected" do
      expect(by_name[:no_name_only_time]).to eq(ok: false, error: "missing_name")
    end
  end

  it "ends an all-day trip at midnight when the clocks change during it", :aggregate_failures do
    trip = by_name[:all_day_across_clock_change]
    expect(trip).to include(ok: true, name: "Trip", allDay: true)
    expect(trip.values_at(:startsAt, :endsAt)).to eq(["2026-10-30 00:00", "2026-11-04 00:00"])
  end
end

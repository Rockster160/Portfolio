import { Time } from "./_time";
import { Text } from "../_text";
import { dash_colors } from "../vars";

(function () {
  let cell = undefined;
  const MAX_NOTE_LINES = 10;

  function dateLine(date) {
    return Text.center(
      ` ${date
        .toDateString()
        .replace(" 0", " ")
        .replace(/ \d{4}/, "")} `,
      null,
      "-",
    );
  }

  function timeFromDate(date) {
    let hours = date.getHours();
    const minutes = String(date.getMinutes()).padStart(2, "0");
    const period = hours >= 12 ? "pm" : "am";
    hours = hours % 12 || 12;
    return `${hours}:${minutes}${period}`;
  }

  // Compact "3p" / "2:30p" — matches fmtCalTime on the agenda pages so the
  // leave-by stamp here reads the same as the agenda modal's `→` chip.
  function calTimeFromDate(date) {
    let hours = date.getHours();
    const minutes = date.getMinutes();
    const suffix = hours >= 12 ? "p" : "a";
    hours = hours % 12 || 12;
    return minutes === 0 ? `${hours}${suffix}` : `${hours}:${String(minutes).padStart(2, "0")}${suffix}`;
  }

  const formatTime = (date, options) => {
    return new Intl.DateTimeFormat("en-US", {
      hour: "numeric",
      minute: "numeric",
      hour12: true,
      ...options,
    })
      .format(date)
      .replace(" ", "")
      .toLowerCase();
  };

  function timezonesLine() {
    const date = new Date();

    // const mdtTime = "M-" + formatTime(date, { timeZone: "America/Denver" })
    const azTime = "A-" + formatTime(date, { timeZone: "America/Phoenix" });
    const utcTime =
      "UTC-" + formatTime(date, { timeZone: "UTC", hour12: false });
    const iowaTime = "I-" + formatTime(date, { timeZone: "America/Chicago" });

    return Text.justify(azTime, utcTime, iowaTime);
  }

  function startOfDay(date) {
    return new Date(date.getFullYear(), date.getMonth(), date.getDate());
  }

  function nextDay(date) {
    return new Date(date.getFullYear(), date.getMonth(), date.getDate() + 1);
  }

  // The day an event is listed under. Anything already under way when today
  // began (a multi-day all-day event, an overnight event) is listed under
  // today, so the days stay in order instead of reaching back to its start.
  function isAllDayEvent(event) {
    return event.all_day === "true" || event.all_day === true;
  }

  function listedTime(event, todayStart) {
    const start = isAllDayEvent(event)
      ? new Date((event.start_date || event.start_time) * 1000)
      : new Date(event.start_time * 1000);
    return start < todayStart ? todayStart : start;
  }

  // Past events drop off, re-evaluated each minute by the ticker. Tasks stay
  // until completed since they have no end to compare. All-day events end at
  // the next midnight, so one that ended overnight drops off before a resync.
  function stillShowing(event, now, todayStart) {
    if (event.kind === "task") return true;
    const start = new Date(event.start_time * 1000);
    const end = event.end_time ? new Date(event.end_time * 1000) : start;
    if (isAllDayEvent(event)) return !event.end_time || end > todayStart;
    return end >= now;
  }

  function renderLines() {
    let lines = [timezonesLine()];
    if (!cell.data.events) {
      return cell.lines(lines);
    }

    const now = new Date();
    const todayStart = startOfDay(now);
    const listed = cell.data.events
      .filter((event) => stillShowing(event, now, todayStart))
      .map((event) => ({ event, time: listedTime(event, todayStart) }))
      .sort((a, b) => a.time - b.time || isAllDayEvent(b.event) - isAllDayEvent(a.event));

    let lastDay = todayStart;
    let dayHasLines = false;
    lines.push(dateLine(lastDay));
    listed.forEach(({ event, time }) => {
      const {
        name,
        notes,
        location,
        calendar,
        start_time,
        end_time,
        kind,
      } = event;
      const isAllDay = isAllDayEvent(event);
      const isTask = kind === "task";

      // Every day up to the event's gets its date line, so an empty day
      // still shows as a single line between the days around it.
      const eventDay = startOfDay(time);
      while (lastDay < eventDay) {
        lastDay = nextDay(lastDay);
        if (dayHasLines) lines.push("");
        lines.push(dateLine(lastDay));
        dayHasLines = false;
      }
      dayHasLines = true;

      // Agenda events ship their own hex via `event.color` (display_color).
      // Fall back to a default palette color when no explicit hex is provided.
      const explicitHex =
        event.color && /^#[0-9A-F]{3,8}$/i.test(event.color)
          ? event.color
          : null;
      const resolvedColor = explicitHex || dash_colors["lblue"];

      if (isAllDay) {
        lines.push(
          Text.color(explicitHex || dash_colors["magenta"], `★ ${name}`),
        );
      } else {
        let timeStr = timeFromDate(new Date(start_time * 1000));
        if (end_time && !isTask) {
          const endTime = new Date(end_time * 1000);
          timeStr = `${timeStr}-${timeFromDate(endTime)}`;
        }
        const travelMin = parseInt(event.travel_minutes, 10) || 0;
        const arriveEarlyMin = parseInt(event.arrive_early_minutes, 10) || 0;
        if (!isTask && (travelMin > 0 || arriveEarlyMin > 0)) {
          const leaveDate = new Date((start_time - (travelMin + arriveEarlyMin) * 60) * 1000);
          timeStr = `${timeStr} →${calTimeFromDate(leaveDate)}`;
        }
        timeStr = Text.grey(timeStr);

        const nameLine = Text.color(resolvedColor, `• ${name}`);

        lines.push(nameLine);
        lines.push(timeStr);

        if (location && !location.match(/zoom\.us|meet\.google|webinar/i)) {
          const cleanLocation = location
            .replaceAll("\n", " ")
            .replaceAll(/\s{2,}/g, " ")
            .replace(
              /,?\s*UT\b(\s+\d{5}(-\d{4})?)?\s*,?\s*(?:USA|United States)?\s*$/i,
              "",
            )
            .replace(/,?\s*UT\b\s*$/i, "")
            .trim()
            .replace(/,\s*$/, "");
          lines.push(Text.yellow(cleanLocation));
        }

        // OCS calendar events tend to carry long meeting blurbs (agendas,
        // dial-in info, paragraphs of context) that don't earn their
        // cell-real-estate cost on the dashboard. The blurb still shows
        // in the agenda detail modal; just suppressed here.
        const isOcs = (calendar || "").toLowerCase().includes("oneclaimsolution");
        if (notes && !isOcs) {
          const noteLines = notes
            .split("\n")
            .map((line) => line.trim())
            .filter((line) => line.length > 0);
          const shown = noteLines.slice(0, MAX_NOTE_LINES);
          if (noteLines.length > MAX_NOTE_LINES) {
            shown[shown.length - 1] += Text.grey(" …");
          }
          shown.forEach((line) => lines.push(line));
        }
      }
    });
    cell.lines(lines);
  }

  const ticker = () =>
    setTimeout(() => ticker() && renderLines(), Time.msUntilNextMinute() + 1);
  ticker();

  cell = Cell.register({
    title: "Calendar",
    text: "Loading...",
    data: { events: [] },
    wrap: true,
    flash: false,
    // The ticker only re-renders `cell.data.events`; the ONLY thing that puts
    // new events in it is a push. Without a reloader this cell had no way back
    // to the truth — a push that never landed (dead socket with no close event,
    // so no `connected` and no resync) left it showing a moved event at its old
    // time indefinitely, while Upcoming — same invocation, same spell 345, same
    // socket — healed itself on this exact timer.
    //
    // It also buys the load-time resync: `connected` fires from inside
    // `Monitor.subscribe`, before its return value has been assigned to
    // `cell.monitor`, so that `?.` is always a no-op. `Cell.init` calls the
    // reloader right after `onload`, by which point the monitor exists.
    refreshInterval: Time.hour(),
    reloader: function () {
      cell.monitor?.resync();
    },
    onload: function () {
      cell.monitor = Monitor.subscribe("calendar", {
        connected: function () {
          cell.monitor?.resync();
        },
        disconnected: function () {},
        received: function (json) {
          if (json.data.events) {
            cell.flash();
            cell.data.events = json.data.events;
            renderLines();
          } else {
            console.log("Unknown data for Monitor.events:", json);
          }
        },
      });
    },
  });
})();

// Loads the dashboard's Calendar cell, sends it the calendar monitor's events
// and prints the lines it draws as JSON for dashboard_calendar_spec.rb.
//
// Text drawing, the clock line and the monitor socket are stubbed; how events
// are grouped under their days is real.
process.env.TZ = "America/Phoenix";
const { build } = await import("esbuild");

const stubs = {
  name: "stubs",
  setup(b) {
    b.onResolve({ filter: /(^|\/)(_time|vars|_text)$/ }, (args) => ({ path: args.path, namespace: "stub" }));
    b.onLoad({ filter: /_time$/, namespace: "stub" }, () => ({
      contents: "export const Time = { msUntilNextMinute: () => 0, hour: () => 0 }",
    }));
    b.onLoad({ filter: /_text$/, namespace: "stub" }, () => ({
      contents: `export const Text = {
        center: (text) => "DAY " + text.trim(),
        justify: () => "CLOCK",
        color: (_color, text) => text,
        grey: (text) => text,
        yellow: (text) => text,
      }`,
    }));
    b.onLoad({ filter: /vars$/, namespace: "stub" }, () => ({
      contents: "export const dash_colors = new Proxy({}, { get: (_t, name) => String(name) })",
    }));
  },
};

const bundled = await build({
  entryPoints: [new URL("../../app/javascript/src/pages/dashboard/cells/calendar.js", import.meta.url).pathname],
  bundle:      true,
  format:      "esm",
  write:       false,
  logLevel:    "silent",
  plugins:     [stubs],
});

globalThis.setTimeout = () => 0;
let drawn = [];
let feed;
let cell;
globalThis.Monitor = { subscribe: (_id, handlers) => { feed = handlers; return { resync() {} }; } };
globalThis.Cell = {
  register(config) {
    cell = { ...config, lines: (lines) => { drawn = lines; }, flash() {} };
    return cell;
  },
};

await import(`data:text/javascript;base64,${Buffer.from(bundled.outputFiles[0].text).toString("base64")}`);

cell.onload.call(cell);

const today = new Date();
today.setHours(0, 0, 0, 0);
const at = (days, hour = 0, minute = 0) => {
  const date = new Date(today.getFullYear(), today.getMonth(), today.getDate() + days, hour, minute);
  return Math.floor(date.getTime() / 1000);
};
const day = (days) => {
  const date = new Date(at(days) * 1000);
  return "DAY " + date.toDateString().replace(" 0", " ").replace(/ \d{4}/, "");
};

feed.received({
  data: {
    events: [
      { name: "Ended", all_day: true, start_time: at(-3), end_time: at(0) },
      { name: "PTO", all_day: true, start_time: at(-2), end_time: at(3) },
      { name: "Overnight", start_time: at(-1, 22), end_time: at(0, 23, 59) },
      { name: "Gotcha", all_day: true, start_time: at(0), end_time: at(1) },
      { name: "Lunch", start_time: at(2, 12), end_time: at(2, 13) },
      { name: "Trip", all_day: true, start_time: at(4), end_time: at(5) },
    ],
  },
});

console.log(JSON.stringify({ lines: drawn, days: [0, 1, 2, 3, 4].map(day) }));

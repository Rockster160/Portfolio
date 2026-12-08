// Turns panel-widget charts (the shape a Jil task hands Widget.set or Monitor
// data) into Charts-page payloads, and prints JSON for panel_chart_spec.rb.

import esbuild from "esbuild";
import { fileURLToPath } from "url";

const built = await esbuild.build({
  stdin: {
    contents:   `export { panelChartPayload, ringValue } from "./panel_chart";`,
    resolveDir: fileURLToPath(new URL("../../app/javascript/src/support/", import.meta.url)),
  },
  bundle:   true,
  format:   "esm",
  write:    false,
  logLevel: "silent",
});

const { panelChartPayload, ringValue } = await import(
  "data:text/javascript;base64," + Buffer.from(built.outputFiles[0].text).toString("base64")
);

const sparse = panelChartPayload({
  kind:   "line",
  points: [
    { x: "Mon", y: 90, series: "Price" },
    { x: "Tue", y: null, series: "Price" },
    { x: "Mon", y: 140, series: "High" },
    { x: "Tue", y: "120", series: "High" },
    { x: "Wed", y: 110, series: "High" },
  ],
  colors: { High: "#00ff00" },
  areas:  [{ low: "Price", high: "High", color: "#00ff00" }],
});

const single = panelChartPayload({ kind: "bar", points: [{ x: 1, y: 3 }, { x: 2, y: 4 }], color: "#123456", min: 0, unit: "$" });

const area = panelChartPayload({ kind: "area", points: [{ x: "a", y: 40 }, { x: "b", y: 60 }] });

const ring = ringValue({ kind: "ring", points: [{ x: "a", y: 20 }, { x: "b", y: "75" }, { x: "c", y: null }] });
const gauge = ringValue({ kind: "gauge", points: [{ x: "now", y: 150 }], min: 100, max: 200 });
const over = ringValue({ kind: "gauge", points: [{ x: "now", y: 250 }], min: 100, max: 200 });
const blank = ringValue({ kind: "ring", points: [{ x: "now", y: "" }] });

process.stdout.write(JSON.stringify({ sparse, single, area, ring, gauge, over, blank }));

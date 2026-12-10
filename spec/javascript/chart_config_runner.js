// Builds Chart.js configs from readings payloads and prints what the scripted
// options decide for each point and segment, for chart_config_spec.rb.

import esbuild from "esbuild";
import { fileURLToPath } from "url";

const built = await esbuild.build({
  stdin: {
    contents:   `export { chartConfig, FLAG_COLOR } from "./chart_config";`,
    resolveDir: fileURLToPath(new URL("../../app/javascript/src/support/", import.meta.url)),
  },
  bundle:   true,
  format:   "esm",
  write:    false,
  logLevel: "silent",
});

const { chartConfig, FLAG_COLOR } = await import(
  "data:text/javascript;base64," + Buffer.from(built.outputFiles[0].text).toString("base64")
);

const payload = {
  time_axis: true,
  chart_type: "line",
  datasets: [
    {
      label: "Mac battery",
      color: "#3987e5",
      data: [{ x: 1, y: 76 }, { x: 2, y: 76, flag: true }, { x: 3, y: 76, held: true }],
    },
    { label: "Phone battery", color: "#d55181", data: [{ x: 1, y: 50 }], hidden: true },
    { label: "Phone charging", color: "#d55181", band: true, spans: [[1, 2]], hidden: true },
  ],
};

const config = chartConfig(payload);
const mac = config.data.datasets[0];
const phone = config.data.datasets[1];
const points = [0, 1, 2].map((index) => ({
  radius: mac.pointRadius({ dataIndex: index }),
  ring:   mac.pointBorderColor({ dataIndex: index }),
}));
const segments = [1, 2].map((index) => ({
  dash:  mac.segment.borderDash({ p1DataIndex: index }) || null,
  color: mac.segment.borderColor({ p1DataIndex: index }) || null,
}));

let filled = 0;
const fakeChart = {
  chartArea: { left: 0, right: 100, top: 0, bottom: 100 },
  scales:    { x: { getPixelForValue: (value) => value * 10 } },
  ctx:       { save() {}, restore() {}, fillRect() { filled += 1 }, set fillStyle(_value) {} },
};
config.plugins.find((plugin) => plugin.id === "ccBands").beforeDatasetsDraw(fakeChart);

console.log(JSON.stringify({
  flag_color:   FLAG_COLOR,
  points:       points,
  segments:     segments,
  labels:       config.data.datasets.map((dataset) => dataset.label),
  phone_hidden: phone.hidden,
  bands_filled: filled,
}));

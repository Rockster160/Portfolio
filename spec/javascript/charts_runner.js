// Builds Chart.js configs the way the Charts page does, and converts the phone
// widget's chart shape into Charts-page payloads, printing JSON for
// charts_spec.rb.
import { chartConfig, FLAG_COLOR } from "../../app/javascript/src/support/chart_config.js";
import { panelChartPayload, ringValue } from "../../app/javascript/src/support/panel_chart.js";

// ---- the Chart.js config for a readings payload ----------------------------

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

// ---- a widget chart, converted ---------------------------------------------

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

console.log(JSON.stringify({
  config: {
    flag_color:   FLAG_COLOR,
    points:       points,
    segments:     segments,
    labels:       config.data.datasets.map((dataset) => dataset.label),
    phone_hidden: phone.hidden,
    bands_filled: filled,
  },
  panel: { sparse, single, area, ring, gauge, over, blank },
}));

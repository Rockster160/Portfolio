// A chart a Jil task hands over, in the shape the phone's panel widget takes
// (Widget.set, Monitor data): { kind, points: [{ x, y, series }], min, max,
// color, unit }, plus two keys only a page draws: `colors` ({ series: color })
// and `areas` ([{ low, high, color }], shading between two line series).
// Drawn with the same Chart.js config as the Charts page.

import { chartConfig, loadChartJs } from "./chart_config.js";

// ChartBuilder::PALETTE, validated on the dark surface.
const PALETTE = ["#3987e5", "#008300", "#d55181", "#c98500", "#199e70", "#d95926", "#9085e9", "#e66767"];

// container -> its Chart, so drawing again replaces it.
const DRAWN = new WeakMap();

function numberOrNull(value) {
  if (value === null || value === undefined || value === "") return null;
  const n = Number(value);
  return Number.isFinite(n) ? n : null;
}

// The panel shape as a ChartBuilder payload: one dataset per series, aligned
// on every x in the order it first appears, with a gap where a series has no
// point.
export function panelChartPayload(chart) {
  const points = Array.isArray(chart?.points) ? chart.points : [];
  const labels = [];
  const names = [];
  points.forEach((point) => {
    const x = String(point.x ?? "");
    if (!labels.includes(x)) labels.push(x);
    const name = String(point.series ?? "");
    if (!names.includes(name)) names.push(name);
  });

  const datasets = names.map((name, i) => {
    const data = labels.map(() => null);
    points.forEach((point) => {
      if (String(point.series ?? "") !== name) return;
      data[labels.indexOf(String(point.x ?? ""))] = numberOrNull(point.y);
    });
    const color = chart.colors?.[name] || (i === 0 && chart.color) || PALETTE[i % PALETTE.length];
    return { label: name || "Value", data, color };
  });

  const min = numberOrNull(chart?.min);
  return {
    labels,
    datasets,
    chart_type:     chart?.kind === "bar" ? "bar" : "line",
    unit:           chart?.unit || "",
    zero_based:     min !== null && min <= 0,
    y_min:          min,
    y_max:          numberOrNull(chart?.max),
    break_outliers: false,
    areas:          Array.isArray(chart?.areas) ? chart.areas : [],
  };
}

// Draws into `container` (a sized box), or empties it when there's nothing to
// draw. Gauges and rings are the widget's alone.
export async function drawPanelChart(container, chart) {
  DRAWN.get(container)?.destroy();
  DRAWN.delete(container);
  const payload = chart && !["gauge", "ring"].includes(chart.kind) ? panelChartPayload(chart) : null;
  if (!payload?.labels.length) {
    container.replaceChildren();
    container.classList.add("hidden");
    return;
  }

  container.classList.remove("hidden");
  const box = document.createElement("div");
  box.className = "panel-chart-canvas";
  const canvas = document.createElement("canvas");
  box.appendChild(canvas);
  container.replaceChildren(box);
  if (payload.datasets.length > 1) container.appendChild(legend(payload.datasets));
  await loadChartJs();
  if (!canvas.isConnected) return;
  DRAWN.set(container, new window.Chart(canvas, chartConfig(payload)));
}

function legend(datasets) {
  const row = document.createElement("div");
  row.className = "panel-chart-legend";
  datasets.forEach((set) => {
    const key = document.createElement("span");
    key.className = "panel-chart-key";
    const swatch = document.createElement("i");
    swatch.style.background = set.color;
    key.append(swatch, set.label);
    row.appendChild(key);
  });
  return row;
}

// A chart a spell hands over, in the shape the phone's panel widget takes
// (Widget.set, Monitor data). PanelChart in
// ios/familiar/Widgets/Sources/PanelWidget.swift reads the same keys, and the two
// are kept drawing the same thing:
//   kind      line, bar, area, point, gauge or ring
//   points    [{ x, y, series }], a blank y a gap in its series
//   min, max  the least range the y axis covers; a gauge's ends, 0 and 100
//   color     the first series, or the gauge
//   unit      "$" draws the axis as money; under a gauge's value
//   colors    { series: color }
//   styles    { series: { dots: false, width: 0 } }, a series drawn without
//             its dots or its line (the edges of a shaded band)
//   areas     [{ low, high, color }], shading between two line series
//   lines     [{ y, color, label }], a level marked across the chart
//   ticks     { x: label }, the only x values named on the axis, and how
//   legend    false to leave the key off
// Drawn with the same Chart.js config as the Charts page.

import { chartConfig, loadChartJs, withAlpha } from "./chart_config.js";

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
    zero_based:     chart?.kind === "area" || (min !== null && min <= 0),
    y_min:          min,
    y_max:          numberOrNull(chart?.max),
    break_outliers: false,
    areas:          Array.isArray(chart?.areas) ? chart.areas : [],
  };
}

const RINGS = ["gauge", "ring"];

// Draws into `container` (a sized box), or empties it when there's nothing to
// draw.
export async function drawPanelChart(container, chart) {
  DRAWN.get(container)?.destroy();
  DRAWN.delete(container);
  if (chart && RINGS.includes(chart.kind)) {
    drawRing(container, chart);
    return;
  }
  const payload = chart ? panelChartPayload(chart) : null;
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
  if (payload.datasets.length > 1 && chart.legend !== false) container.appendChild(legend(payload.datasets));
  await loadChartJs();
  if (!canvas.isConnected) return;
  DRAWN.set(container, new window.Chart(canvas, pageConfig(chart, payload)));
}

// The last value given, as a share of the way from min (0) to max (100).
export function ringValue(chart) {
  const points = Array.isArray(chart?.points) ? chart.points : [];
  const value = points.map(point => numberOrNull(point.y)).filter(y => y !== null).pop();
  if (value === undefined) return null;

  const low = numberOrNull(chart.min) ?? 0;
  const high = numberOrNull(chart.max) ?? 100;
  const fraction = high > low ? Math.min(Math.max((value - low) / (high - low), 0), 1) : 0;
  return { value, fraction };
}

// A round-capped arc over a faint track of the same color, the value in the
// middle and the unit under it.
function drawRing(container, chart) {
  const shown = ringValue(chart);
  if (!shown) {
    container.replaceChildren();
    container.classList.add("hidden");
    return;
  }

  const color = chart.color || PALETTE[0];
  const radius = 42;
  const around = 2 * Math.PI * radius;
  const svgNs = "http://www.w3.org/2000/svg";
  const svg = document.createElementNS(svgNs, "svg");
  svg.setAttribute("viewBox", "0 0 100 100");
  const circle = (opacity, dash) => {
    const node = document.createElementNS(svgNs, "circle");
    Object.entries({ cx: 50, cy: 50, r: radius, fill: "none", stroke: color, "stroke-width": 8 }).forEach(([key, value]) => {
      node.setAttribute(key, value);
    });
    node.setAttribute("stroke-opacity", opacity);
    if (dash !== undefined) {
      node.setAttribute("stroke-linecap", "round");
      node.setAttribute("stroke-dasharray", `${dash} ${around}`);
      node.setAttribute("transform", "rotate(-90 50 50)");
    }
    return node;
  };
  svg.append(circle(0.25));
  if (shown.fraction > 0) svg.append(circle(1, shown.fraction * around));

  const label = document.createElement("div");
  label.className = "panel-chart-ring-label";
  const value = document.createElement("strong");
  value.textContent = String(Math.round(shown.value));
  label.appendChild(value);
  if (chart.unit) {
    const unit = document.createElement("span");
    unit.textContent = chart.unit;
    label.appendChild(unit);
  }

  const box = document.createElement("div");
  box.className = "panel-chart-ring";
  box.append(svg, label);
  container.replaceChildren(box);
  container.classList.remove("hidden");
}

// The Charts page's config with what only a page draws laid over it.
function pageConfig(chart, payload) {
  const config = chartConfig(payload);
  const banded = new Set((Array.isArray(chart.areas) ? chart.areas : []).flatMap(area => [area.low, area.high]));
  config.data.datasets.forEach((set) => {
    if (chart.kind === "point") set.showLine = false;
    // An area fills down to zero, which is why an area chart always shows it.
    if (chart.kind === "area" && !banded.has(set.label)) {
      set.fill = "origin";
      set.backgroundColor = withAlpha(set.borderColor, 0.3);
    }
    const style = chart.styles?.[set.label];
    if (!style) return;
    if (style.dots === false) {
      set.pointRadius = 0;
      set.pointHoverRadius = 0;
    }
    if (style.width != null) set.borderWidth = Number(style.width);
  });

  const ticks = chart.ticks;
  if (ticks && typeof ticks === "object") {
    const x = config.options.scales.x;
    x.ticks.autoSkip = false;
    x.ticks.callback = function (value) {
      const label = this.getLabelForValue(value);
      return Object.prototype.hasOwnProperty.call(ticks, label) ? ticks[label] : "";
    };
  }

  const lines = (Array.isArray(chart.lines) ? chart.lines : []).filter(line => numberOrNull(line.y) !== null);
  if (lines.length) {
    config.plugins.push(levelPlugin(lines));
    // A level above or below every point would otherwise sit off the chart.
    const ys = lines.map(line => Number(line.y));
    const y = config.options.scales.y;
    y.suggestedMin = Math.min(y.suggestedMin ?? Infinity, ...ys);
    y.suggestedMax = Math.max(y.suggestedMax ?? -Infinity, ...ys);
  }
  return config;
}

// Each level as a line across the plot, under the data.
function levelPlugin(lines) {
  return {
    id: "panelLevels",
    beforeDatasetsDraw(c) {
      const area = c.chartArea;
      const ctx = c.ctx;
      ctx.save();
      lines.forEach((line) => {
        const y = c.scales.y.getPixelForValue(Number(line.y));
        if (y < area.top || y > area.bottom) return;
        ctx.strokeStyle = line.color || "#D2A679";
        ctx.lineWidth = 2;
        ctx.beginPath();
        ctx.moveTo(area.left, y);
        ctx.lineTo(area.right, y);
        ctx.stroke();
      });
      ctx.restore();
    },
  };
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

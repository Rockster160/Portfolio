// A ChartBuilder payload as a Chart.js config. Shared by the Charts page and a
// chart the familiar draws in the thread, so the two draw the same chart the same way.

import { registerBrokenAxis } from "./broken_axis.js"

const MARKER_COLOR = "rgba(250, 178, 25, 0.85)"
// The ring on a line's dots while the yes/no series beside it is true, and on
// its legend swatch while it still is.
export const FLAG_COLOR = "#e8b931"

export function fmtValue(v, unit) {
  if (v === null || v === undefined) { return "—" }
  const n = Number(v)
  if (unit === "$") {
    return "$" + n.toLocaleString(undefined, { minimumFractionDigits: 0, maximumFractionDigits: 2 })
  }
  return n.toLocaleString()
}

// A color at some opacity, for a fill behind the lines. Anything that isn't a
// six-digit hex is left as it is.
export function withAlpha(color, alpha) {
  const hex = /^#([0-9a-f]{6})$/i.exec(color || "")
  if (!hex) { return color }
  const n = parseInt(hex[1], 16)
  return "rgba(" + (n >> 16) + ", " + ((n >> 8) & 255) + ", " + (n & 255) + ", " + alpha + ")"
}

export function markerColor(marker) {
  return (marker && marker.color) || MARKER_COLOR
}

// Chart.js and its date adapter, loaded the first time a chart is drawn on a
// page that didn't already include them (see custom_charts/_chart_assets).
const SCRIPTS = [
  "https://cdn.jsdelivr.net/npm/chart.js@4.3.0/dist/chart.umd.min.js",
  "https://cdn.jsdelivr.net/npm/chartjs-adapter-date-fns@3.0.0/dist/chartjs-adapter-date-fns.bundle.min.js",
]
let loading = null

export function loadChartJs() {
  if (typeof Chart !== "undefined") { return Promise.resolve() }
  if (loading) { return loading }

  const add = (src) => new Promise((resolve, reject) => {
    const el = document.createElement("script")
    el.src = src
    el.onload = resolve
    el.onerror = reject
    document.head.appendChild(el)
  })
  // In order: the adapter registers itself onto Chart.
  loading = add(SCRIPTS[0]).then(() => add(SCRIPTS[1])).catch((err) => {
    loading = null
    throw err
  })
  return loading
}

export function chartConfig(payload) {
  registerBrokenAxis()
  // Raw per-event data (bucket: none) has no categories to anchor bars to, so
  // hundreds of events render as hairline slivers. Always draw it as a line.
  const asLine = payload.chart_type === "line" || payload.time_axis
  const stacked = payload.chart_type === "stacked_bar" && !asLine
  const type = asLine ? "line" : "bar"
  const unit = payload.unit || ""

  // Yes/no readings draw as shading behind the lines (bandPlugin), not as data.
  const shown = (payload.datasets || []).filter(function(ds) { return !ds.band })
  const datasets = shown.map(function(ds) {
    const base = {
      label: ds.label,
      data: ds.data,
      backgroundColor: ds.color,
      borderColor: ds.color,
      hidden: !!ds.hidden,
    }
    if (asLine && ds.edge) {
      // The low and high a shade fills between: a faint outline, still in the tooltip.
      base.borderWidth = 1
      base.borderColor = withAlpha(ds.color, 0.6)
      base.pointRadius = 0
      base.tension = 0
      base.fill = false
      base.spanGaps = false
    } else if (asLine) {
      const point = function(ctx) { return (ds.data || [])[ctx.dataIndex] || {} }
      // Drop the dots on dense series so the line itself stays readable, but
      // keep every flagged one, since the ring is the point of it.
      const dense = ds.data && ds.data.length > 80
      base.borderWidth = 2
      base.pointRadius = function(ctx) {
        const raw = point(ctx)
        if (raw.flag) { return 4 }
        return (dense || raw.held) ? 0 : 3
      }
      base.pointBorderColor = function(ctx) { return point(ctx).flag ? FLAG_COLOR : ds.color }
      base.pointBorderWidth = function(ctx) { return point(ctx).flag ? 2.5 : 1 }
      // Past its last report a value is only assumed to hold: dashed and faint.
      const held = function(ctx) { return ((ds.data || [])[ctx.p1DataIndex] || {}).held }
      base.segment = {
        borderDash: function(ctx) { return held(ctx) ? [4, 4] : undefined },
        borderColor: function(ctx) { return held(ctx) ? withAlpha(ds.color, 0.45) : undefined },
      }
      base.tension = 0.15
      base.fill = false
      base.spanGaps = false
    } else {
      base.borderWidth = 0
      // Rounded ends look detached on thin stacked segments; keep square there.
      base.borderRadius = stacked ? 0 : 4
      base.borderSkipped = false
      base.categoryPercentage = 0.7
      base.barPercentage = 0.9
      base.maxBarThickness = 48
      base.minBarLength = 2
      // Distinct stack groups (e.g. intake vs burn) render side by side per bucket.
      if (stacked) { base.stack = ds.stack || "stack" }
    }
    return base
  })

  // Bucketed lines share their x positions, so Chart.js fills between them.
  if (asLine && !payload.time_axis) {
    ;(payload.areas || []).forEach(function(area) {
      const low = shown.findIndex(function(ds) { return ds.label === area.low })
      const high = shown.findIndex(function(ds) { return ds.label === area.high })
      if (low < 0 || high < 0) { return }
      datasets[high].fill = { target: low }
      datasets[high].backgroundColor = withAlpha(area.color, 0.22)
    })
  }

  const scales = {
    y: {
      // Payloads saved before the option existed have no key, and get the default.
      type: payload.break_outliers === false ? "linear" : "broken",
      stacked: stacked,
      // Payloads saved before the option existed start at zero, as they always did.
      beginAtZero: payload.zero_based !== false,
      suggestedMin: payload.y_min == null ? undefined : payload.y_min,
      suggestedMax: payload.y_max == null ? undefined : payload.y_max,
      ticks: { color: "#C9D1D9", callback: function(v) { return fmtValue(v, unit) } },
      grid: { color: "rgba(255,255,255,0.05)" },
    },
    x: {
      stacked: stacked,
      ticks: { color: "#C9D1D9", maxRotation: 0, autoSkip: true },
      grid: { color: "rgba(255,255,255,0.05)" },
    },
  }
  if (payload.time_axis) {
    scales.x.type = "time"
    scales.x.time = { tooltipFormat: "PP p" }
    // Pin the axis to the selected range so data and markers span the full
    // window, not just where events happen to fall (else edge markers clip).
    if (payload.window) {
      scales.x.min = payload.window.start
      scales.x.max = payload.window.end
    }
  }

  return {
    type: type,
    data: { labels: payload.labels || undefined, datasets: datasets },
    options: {
      responsive: true,
      maintainAspectRatio: false,
      interaction: { mode: "index", intersect: false },
      scales: scales,
      plugins: {
        legend: { display: false },
        tooltip: {
          // Biggest first, matching the legend. A 22-series chart's readout
          // runs off the canvas, so whatever gets cut has to be the part
          // that matters least — in dataset order that was arbitrary.
          // Magnitude, so a burn series sorts by how much it moved rather
          // than by sitting below zero.
          itemSort: function(a, b) { return Math.abs(b.parsed.y) - Math.abs(a.parsed.y) },
          // A stacked segment worth zero draws nothing in the bar being
          // hovered, so listing it describes something that isn't there —
          // and in a month that used four categories, it is eighteen lines
          // of "$0.00" pushing the four real ones off the bottom. Stacked
          // only: on a line or plain bar a zero is a measurement that was
          // taken, and belongs in the readout.
          filter: stacked ? function(ctx) { return !!ctx.parsed.y } : undefined,
          callbacks: {
            label: function(ctx) { return ctx.dataset.label + ": " + fmtValue(ctx.parsed.y, unit) },
          },
        },
      },
    },
    plugins: [bandPlugin(payload), areaPlugin(payload), markerPlugin(payload)],
  }
}

// Each yes/no series shades the full height of the chart in its own color
// wherever it was true, so a charger's sessions sit behind the battery line
// they explain. Drawn before the lines so they stay on top.
function bandPlugin(payload) {
  return {
    id: "ccBands",
    beforeDatasetsDraw: function(c) {
      const bands = (payload.datasets || []).filter(function(ds) { return ds.band && !ds.hidden })
      if (!bands.length || !payload.time_axis) { return }
      const area = c.chartArea
      const xScale = c.scales.x
      const ctx = c.ctx
      ctx.save()
      bands.forEach(function(ds) {
        ctx.fillStyle = withAlpha(ds.color, 0.16)
        ;(ds.spans || []).forEach(function(span) {
          const left = Math.max(area.left, xScale.getPixelForValue(span[0]))
          const right = Math.min(area.right, xScale.getPixelForValue(span[1]))
          if (right <= left) { return }
          ctx.fillRect(left, area.top, Math.max(right - left, 2), area.bottom - area.top)
        })
      })
      ctx.restore()
    },
  }
}

// A shade between two held series on a time axis: one block per stretch both
// were known, from the low value up to the high one.
function areaPlugin(payload) {
  return {
    id: "ccAreas",
    beforeDatasetsDraw: function(c) {
      const areas = (payload.areas || []).filter(function(area) { return area.steps && !area.hidden })
      if (!areas.length || !payload.time_axis) { return }
      const box = c.chartArea
      const xScale = c.scales.x
      const yScale = c.scales.y
      const ctx = c.ctx
      ctx.save()
      ctx.beginPath()
      ctx.rect(box.left, box.top, box.right - box.left, box.bottom - box.top)
      ctx.clip()
      areas.forEach(function(area) {
        ctx.fillStyle = withAlpha(area.color, 0.22)
        area.steps.forEach(function(step) {
          const left = xScale.getPixelForValue(step[0])
          const right = xScale.getPixelForValue(step[1])
          const top = yScale.getPixelForValue(Math.max(step[2], step[3]))
          const bottom = yScale.getPixelForValue(Math.min(step[2], step[3]))
          ctx.fillRect(left, top, Math.max(right - left, 1), Math.max(bottom - top, 1))
        })
      })
      ctx.restore()
    },
  }
}

// How long a band was true, for a legend: "45m", "6.5h", "3.2d".
export function bandDuration(ds) {
  const ms = (ds.spans || []).reduce(function(sum, span) { return sum + span[1] - span[0] }, 0)
  const hours = ms / 3600000
  if (hours < 1) { return Math.round(hours * 60) + "m" }
  if (hours < 48) { return (Math.round(hours * 10) / 10) + "h" }
  return (Math.round(hours / 2.4) / 10) + "d"
}

// Draws a dashed vertical reference line for each marker-query event, in its
// event's color.
function markerPlugin(payload) {
  return {
    id: "ccMarkers",
    afterDatasetsDraw: function(c) {
      const marks = payload.markers || []
      if (!marks.length) { return }
      const area = c.chartArea
      const ctx = c.ctx
      ctx.save()
      ctx.lineWidth = 1.5
      ctx.setLineDash([5, 4])
      marks.forEach(function(m) {
        const px = markerPx(c, payload, m.ts)
        if (px === null || px < area.left || px > area.right) { return }
        ctx.strokeStyle = markerColor(m)
        ctx.beginPath()
        ctx.moveTo(px, area.top)
        ctx.lineTo(px, area.bottom)
        ctx.stroke()
      })
      ctx.restore()
    },
  }
}

// The x-pixel for a marker: direct on a time axis, mapped into its bucket on a
// category axis. Returns null when it can't be placed.
export function markerPx(c, payload, ms) {
  const xScale = c.scales.x
  if (payload.time_axis) {
    const px = xScale.getPixelForValue(ms)
    return (px === undefined) ? null : px
  }
  const idx = bucketIndexFor(ms, payload.buckets_ms)
  if (idx === null) { return null }
  // getPixelForValue(index) is math-based (offset-aware, immune to autoSkipped
  // ticks) and matches where the bars/points sit. getPixelForTick misses when
  // Chart.js skips ticks on dense axes.
  const px = xScale.getPixelForValue(idx)
  return (px === undefined || px === null || !isFinite(px)) ? null : px
}

// Index of the bucket a marker falls into (last start <= ms); null if before the first.
function bucketIndexFor(ms, buckets) {
  if (!buckets || !buckets.length) { return null }
  let idx = null
  for (let i = 0; i < buckets.length; i++) {
    if (buckets[i] <= ms) { idx = i } else { break }
  }
  return idx
}

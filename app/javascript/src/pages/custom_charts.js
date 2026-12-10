import { chartConfig as buildConfig, bandDuration, fmtValue, markerColor, markerPx, withAlpha, FLAG_COLOR } from "../support/chart_config.js"

$(document).ready(function() {
  if ($(".ctr-custom_charts").length == 0) { return }
  if (typeof Chart === "undefined") { return }

  const root = document.querySelector("[data-cc-view]")
  if (!root) { return }

  const view = root.dataset.ccView            // "show" | "editor"
  const endpoint = root.dataset.ccEndpoint
  const canvas = root.querySelector("[data-cc-canvas]")
  let chart = null
  let currentPayload = null

  const state = {
    range:  root.dataset.ccRange || "12mo",
    bucket: root.dataset.ccBucket || "month",
    start:  null,
    end:    null,
    from:   null,
    to:     null,
    window: null,
  }

  function csrfToken() {
    const el = document.querySelector('meta[name="csrf-token"]')
    return el ? el.getAttribute("content") : ""
  }

  function escapeHtml(s) {
    return String(s == null ? "" : s).replace(/[&<>"']/g, function(c) {
      return { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]
    })
  }

  function isoDate(d) {
    return d.getFullYear() + "-" +
      String(d.getMonth() + 1).padStart(2, "0") + "-" +
      String(d.getDate()).padStart(2, "0")
  }

  function renderStats(payload) {
    const el = root.querySelector("[data-cc-stats]")
    if (!el) { return }
    const s = payload.stats || {}
    // A total of held values (a tire at 38 all week) means nothing.
    const tiles = payload.readings ? [
      ["Low", fmtValue(s.low, payload.unit)],
      ["Average", fmtValue(s.average, payload.unit)],
      ["High", fmtValue(s.high, payload.unit)],
    ] : [
      ["Total", fmtValue(s.total, payload.unit)],
      ["Average", fmtValue(s.average, payload.unit)],
      ["Count", (s.count || 0).toLocaleString()],
    ]
    el.innerHTML = tiles.map(function(t) {
      return '<div class="cc-stat"><div class="cc-stat-value">' + t[1] +
        '</div><div class="cc-stat-label">' + t[0] + "</div></div>"
    }).join("")
  }

  function datasetTotal(ds) {
    if (ds.band) { return (ds.spans || []).reduce(function(sum, span) { return sum + span[1] - span[0] }, 0) }
    return (ds.data || []).reduce(function(sum, pt) {
      if (pt === null || pt === undefined) { return sum }
      const v = typeof pt === "number" ? pt : pt.y
      return sum + (typeof v === "number" ? v : 0)
    }, 0)
  }

  // What a legend row says: how long a yes/no was true, a reading's latest
  // value, or everything else's total.
  function legendValue(ds) {
    if (ds.band) { return datasetTotal(ds) }
    if (ds.latest !== undefined && ds.latest !== null) { return ds.latest }
    return datasetTotal(ds)
  }

  function legendText(ds, unit) {
    if (ds.band) { return bandDuration(ds) }
    return fmtValue(legendValue(ds), unit)
  }

  function areaRow(area, unit) {
    const latest = area.latest || []
    const range = latest[0] == null || latest[1] == null ? "" :
      fmtValue(latest[0], unit) + "–" + fmtValue(latest[1], unit)
    return legendRow(area.label, '<span class="cc-swatch" style="background-color:' +
      escapeHtml(withAlpha(area.color, 0.45)) + '"></span><span class="cc-legend-label">' +
      escapeHtml(area.label) + '</span><span class="cc-legend-total">' + range + "</span>")
  }

  // A legend row hides its series when clicked, and shows it again on a second
  // click. Which ones are hidden lasts until the page reloads, across ranges.
  const hiddenLabels = new Set()

  function legendRow(label, inner) {
    const off = hiddenLabels.has(label) ? " cc-legend-off" : ""
    return '<button type="button" class="cc-legend-row' + off + '" data-cc-toggle="' +
      escapeHtml(label) + '" aria-pressed="' + (off ? "false" : "true") + '">' + inner + "</button>"
  }

  function applyHidden(payload) {
    const areas = payload.areas || []
    const hiddenEdges = new Set()
    areas.forEach(function(area) {
      area.hidden = hiddenLabels.has(area.label)
      if (area.hidden) { hiddenEdges.add(area.low); hiddenEdges.add(area.high) }
    })
    ;(payload.datasets || []).forEach(function(ds) {
      ds.hidden = hiddenLabels.has(ds.label) || (ds.edge && hiddenEdges.has(ds.label))
    })
  }

  function swatchStyle(ds) {
    const ring = ds.flagged ? ";box-shadow:0 0 0 2.5px " + FLAG_COLOR : ""
    return "background-color:" + escapeHtml(ds.color) + ring
  }

  function renderLegend(payload) {
    const el = root.querySelector("[data-cc-legend]")
    if (!el) { return }
    // A shade's low and high show as the shade's own row.
    const sets = (payload.datasets || []).filter(function(ds) { return !ds.edge })
    const areaRows = (payload.areas || []).map(function(area) { return areaRow(area, payload.unit) })
    // One row per marker name, so lines of different colors say what they are.
    const marks = {}
    ;(payload.markers || []).forEach(function(m) { marks[m.name] = markerColor(m) })
    const markRows = Object.keys(marks).map(function(name) {
      return '<div class="cc-legend-row"><span class="cc-swatch cc-swatch-marker" style="border-color:' +
        escapeHtml(marks[name]) + '"></span><span class="cc-legend-label">' + escapeHtml(name) + "</span></div>"
    })
    if (sets.length + areaRows.length < 2 && !markRows.length) { el.innerHTML = ""; return }

    // Legend ordering is presentational only — highest total first. The dataset
    // order (and thus chart stacking) is untouched.
    // Bands follow the lines, since their total is time rather than a value.
    const rows = sets.length + areaRows.length < 2 ? [] : sets.slice().sort(function(a, b) {
      if (!!a.band !== !!b.band) { return a.band ? 1 : -1 }
      return legendValue(b) - legendValue(a)
    })
    el.innerHTML = rows.map(function(ds) {
      return legendRow(ds.label, '<span class="cc-swatch" style="' + swatchStyle(ds) +
        '"></span><span class="cc-legend-label">' + escapeHtml(ds.label) +
        '</span><span class="cc-legend-total">' + legendText(ds, payload.unit) + "</span>")
    }).concat(areaRows, markRows).join("")
    el.querySelectorAll("[data-cc-toggle]").forEach(function(row) {
      row.addEventListener("click", function() {
        const label = row.dataset.ccToggle
        if (hiddenLabels.has(label)) { hiddenLabels.delete(label) } else { hiddenLabels.add(label) }
        renderLegend(currentPayload)
        draw(currentPayload)
      })
    })
  }

  function totalPoints(payload) {
    return (payload.datasets || []).reduce(function(sum, ds) {
      if (ds.band) { return sum + (ds.spans || []).length }
      return sum + (ds.data || []).filter(function(pt) {
        if (pt === null || pt === undefined) { return false }
        return typeof pt === "number" ? true : pt.y !== null && pt.y !== undefined
      }).length
    }, 0)
  }

  function setEmpty(msg) {
    const wrapper = canvas.closest(".chart-wrapper")
    if (!wrapper) { return }
    let el = wrapper.querySelector(".cc-empty-overlay")
    if (!el) {
      el = document.createElement("div")
      el.className = "cc-empty-overlay"
      wrapper.appendChild(el)
    }
    el.textContent = msg || ""
    el.style.display = msg ? "flex" : "none"
  }

  function render(payload) {
    currentPayload = payload
    const rangeLabelEl = root.querySelector("[data-cc-range-label]")
    if (rangeLabelEl) { rangeLabelEl.textContent = payload.error ? payload.error : (payload.range_label || "") }
    if (payload.window) { state.window = payload.window }
    renderStats(payload)
    renderLegend(payload)

    if (payload.error) {
      setEmpty(payload.error)
    } else if (totalPoints(payload) === 0) {
      setEmpty("No matching events for this filter and range.")
    } else {
      setEmpty(null)
    }

    draw(payload)
  }

  function draw(payload) {
    applyHidden(payload)
    if (chart) { chart.destroy() }
    chart = new Chart(canvas, buildConfig(payload))
  }

  // Hover a marker line to reveal the underlying event's name/date/notes. Chart.js
  // tooltips don't cover custom-drawn lines, so this is a lightweight own tooltip.
  function setupMarkerHover() {
    const wrapper = canvas.closest(".chart-wrapper")
    if (!wrapper) { return }
    const tip = document.createElement("div")
    tip.className = "cc-marker-tip"
    wrapper.appendChild(tip)

    canvas.addEventListener("mousemove", function(e) {
      const marks = (currentPayload && currentPayload.markers) || []
      if (!chart || !marks.length) { tip.style.display = "none"; return }

      const rect = canvas.getBoundingClientRect()
      const mx = e.clientX - rect.left
      const my = e.clientY - rect.top
      const area = chart.chartArea
      if (my < area.top || my > area.bottom) { tip.style.display = "none"; return }

      let hit = null
      let hitPx = null
      for (let i = 0; i < marks.length; i++) {
        const px = markerPx(chart, currentPayload, marks[i].ts)
        if (px !== null && Math.abs(mx - px) <= 6) { hit = marks[i]; hitPx = px; break }
      }
      if (!hit) { tip.style.display = "none"; return }

      const notes = hit.notes ? "<br>" + escapeHtml(hit.notes) : ""
      tip.innerHTML = "<strong>" + escapeHtml(hit.name) + "</strong><br>" + escapeHtml(hit.date) + notes
      tip.style.display = "block"
      tip.style.left = (canvas.offsetLeft + hitPx + 8) + "px"
      tip.style.top = (canvas.offsetTop + my) + "px"
    })
    canvas.addEventListener("mouseleave", function() { tip.style.display = "none" })
  }
  setupMarkerHover()

  function overrideParams() {
    const p = new URLSearchParams()
    if (state.from && state.to) {
      p.set("from_ms", state.from)
      p.set("to_ms", state.to)
    } else if (state.start && state.end) {
      p.set("start_date", state.start)
      p.set("end_date", state.end)
    } else if (state.range) {
      p.set("range", state.range)
    }
    if (state.bucket) { p.set("bucket", state.bucket) }
    return p
  }

  function fetchShow() {
    fetch(endpoint + "?" + overrideParams().toString(), { headers: { Accept: "application/json" } })
      .then(function(r) { return r.json() })
      .then(render)
  }

  function fetchPreview(form) {
    const fd = new FormData(form)
    const body = new URLSearchParams()
    fd.forEach(function(v, k) {
      // Drop Rails' method-override so the edit form's PATCH doesn't hijack the
      // preview POST route.
      if (k === "_method") { return }
      body.append(k, v)
    })

    fetch(endpoint, {
      method: "POST",
      headers: {
        Accept: "application/json",
        "Content-Type": "application/x-www-form-urlencoded",
        "X-CSRF-Token": csrfToken(),
      },
      body: body.toString(),
    }).then(function(r) { return r.json() }).then(render)
  }

  // ---- Show: initial payload + live controls ----
  if (view === "show") {
    const payloadEl = document.querySelector("[data-cc-payload]")
    const initial = payloadEl ? JSON.parse(payloadEl.textContent) : null

    const bucketSel = root.querySelector("[data-cc-bucket-select]")
    if (bucketSel) { bucketSel.value = state.bucket }

    const dateStart = root.querySelector("[data-cc-date-start]")
    const dateEnd = root.querySelector("[data-cc-date-end]")

    function markActiveRange() {
      root.querySelectorAll("[data-cc-range-btn]").forEach(function(btn) {
        const custom = state.start || state.from
        btn.classList.toggle("active", !custom && btn.dataset.ccRangeBtn === state.range)
      })
    }

    // Reflect the resolved window in the date inputs so the user sees the active
    // span (whether it came from a preset, nav shift, or a custom range).
    function syncDateInputs() {
      if (!state.window) { return }
      if (dateStart) { dateStart.value = isoDate(new Date(state.window.start)) }
      if (dateEnd) { dateEnd.value = isoDate(new Date(state.window.end)) }
    }

    const baseRender = render
    render = function(payload) {
      baseRender(payload)
      syncDateInputs()
    }

    markActiveRange()
    if (initial) { render(initial) }

    root.querySelectorAll("[data-cc-range-btn]").forEach(function(btn) {
      btn.addEventListener("click", function() {
        state.range = btn.dataset.ccRangeBtn
        state.start = null
        state.end = null
        state.from = null
        state.to = null
        markActiveRange()
        fetchShow()
      })
    })

    if (bucketSel) {
      bucketSel.addEventListener("change", function() {
        state.bucket = bucketSel.value
        fetchShow()
      })
    }

    function applyDateRange() {
      if (!dateStart || !dateEnd || !dateStart.value || !dateEnd.value) { return }
      // Guard against an inverted range; the picker leaves both editable.
      if (dateStart.value > dateEnd.value) { return }
      state.start = dateStart.value
      state.end = dateEnd.value
      state.from = null
      state.to = null
      markActiveRange()
      fetchShow()
    }
    if (dateStart) { dateStart.addEventListener("change", applyDateRange) }
    if (dateEnd) { dateEnd.addEventListener("change", applyDateRange) }

    root.querySelectorAll("[data-cc-nav]").forEach(function(btn) {
      btn.addEventListener("click", function() {
        if (!state.window) { return }
        const dir = btn.dataset.ccNav === "prev" ? -1 : 1
        const from = new Date(state.window.start)
        const to = new Date(state.window.end)
        if (from.getHours() || from.getMinutes()) {
          // A rolling window (the last day) moves by exactly its own length.
          const span = state.window.end - state.window.start
          state.from = state.window.start + dir * span
          state.to = state.window.end + dir * span
          state.start = null
          state.end = null
        } else {
          // Whole days, counted on the calendar so a clock change can't slip a day.
          const days = Math.round((state.window.end - state.window.start) / 86400000)
          from.setDate(from.getDate() + dir * days)
          to.setDate(to.getDate() + dir * days)
          state.start = isoDate(from)
          state.end = isoDate(to)
          state.from = null
          state.to = null
        }
        markActiveRange()
        fetchShow()
      })
    })
  }

  // ---- Editor: live preview from the form config ----
  if (view === "editor") {
    const form = root.querySelector("[data-cc-form]")
    if (form) {
      let timer = null
      function schedulePreview() {
        clearTimeout(timer)
        timer = setTimeout(function() { fetchPreview(form) }, 350)
      }
      form.addEventListener("input", schedulePreview)
      form.addEventListener("change", schedulePreview)
      fetchPreview(form)
    }
  }
})

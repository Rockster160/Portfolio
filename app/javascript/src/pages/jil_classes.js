// The Jil class pages save each change as it's made. Every field names where
// it lives in the class's definition (data-sm-field="timers.2.at.amount"): a
// change writes it into a copy of the definition and PATCHes the whole thing,
// and the server answers with the definition it saved or why it refused it.
// Once saved, the page is fetched again and its editor swapped in, so what
// shows is always what the server drew from the saved definition.
//
// A field greys out until the server answers. A refused change stays on screen,
// outlined, with the server's reasons above the editor.
//
// Durations use the app's one duration box (routine_step.js): its shorthand,
// its placeholder and its readback, and go to the server as whole seconds.

import { parseDuration, formatDurationShort } from "./timers/duration.js"
import { DURATION_PLACEHOLDER, durationRead } from "./byte/buddy/routine_step.js"

// --- Duration boxes ---

// A duration box may also name a duration value, so the timer follows it.
function smDurationName(input) {
  const raw = input.value.trim()
  const names = (input.dataset.smNames || "").split(" ")
  return raw && names.includes(raw) ? raw : null
}

// Whole seconds, a value's name, null when blank, or undefined when it can't
// be read.
function smDurationValue(input) {
  const raw = input.value.trim()
  if (!raw) return null
  const name = smDurationName(input)
  if (name) return name
  const seconds = parseDuration(raw)
  return seconds == null ? undefined : seconds
}

function smPaintDuration(input) {
  const read = input.parentElement.querySelector(".byte-arg-read")
  if (!read) return
  const name = smDurationName(input)
  read.textContent = name ? "follows " + name : durationRead(input.value)
  read.dataset.unreadable = String(smDurationValue(input) === undefined)
}

function smPaintDurations(scope) {
  scope.querySelectorAll("[data-sm-duration]").forEach(function(input) {
    input.placeholder = DURATION_PLACEHOLDER
    if (input.dataset.smSeconds && !input.value) {
      input.value = formatDurationShort(Number(input.dataset.smSeconds))
    }
    smPaintDuration(input)
  })
}

if (document.readyState === "loading") {
  document.addEventListener("DOMContentLoaded", function() { smPaintDurations(document) })
} else {
  smPaintDurations(document)
}

document.addEventListener("input", function(evt) {
  if (evt.target.matches("[data-sm-duration]")) smPaintDuration(evt.target)
})

function smRoot() {
  return document.querySelector("[data-sm-root]")
}

function smDefinition() {
  return JSON.parse(smRoot().querySelector("[data-sm-definition]").textContent)
}

function smKeys(path) {
  return path.split(".").map(function(key) { return /^\d+$/.test(key) ? Number(key) : key })
}

function smDig(object, keys, create) {
  let node = object
  for (const key of keys) {
    if (node[key] === undefined || node[key] === null) {
      if (!create) return undefined
      node[key] = {}
    }
    node = node[key]
  }
  return node
}

function smRemovePath(object, path) {
  const keys = smKeys(path)
  const last = keys.pop()
  const parent = smDig(object, keys, false)
  if (!parent) return
  if (Array.isArray(parent)) {
    parent.splice(last, 1)
  } else {
    delete parent[last]
  }
}

function smValue(input) {
  if ("smDuration" in input.dataset) return smDurationValue(input)
  // An "on" box stores `disabled`, so it saves the opposite of what it shows.
  if (input.type === "checkbox") return "smInvert" in input.dataset ? !input.checked : input.checked
  return input.value === "" ? null : input.value
}

// "is:napping" or "check:around", as a part of a check holds it.
function smTarget(part, target) {
  delete part.is
  delete part.check
  if (!target) return
  const at = target.indexOf(":")
  part[target.slice(0, at)] = target.slice(at + 1)
}

// An adder's shape with each "$name" swapped for that input's value.
function smFill(shape, values) {
  if (Array.isArray(shape)) return shape.map(function(item) { return smFill(item, values) })
  if (shape && typeof shape === "object") {
    const out = {}
    Object.keys(shape).forEach(function(key) { out[key] = smFill(shape[key], values) })
    if ("_target" in out) {
      const target = out._target
      delete out._target
      smTarget(out, target)
    }
    return out
  }
  if (typeof shape === "string" && shape.startsWith("$")) {
    const value = values[shape.slice(1)]
    return value === undefined || value === "" ? null : value
  }
  return shape
}

function smEscape(text) {
  const span = document.createElement("span")
  span.textContent = text
  return span.innerHTML
}

function smShowErrors(errors) {
  const box = smRoot().querySelector("[data-sm-errors]")
  if (!box) return
  if (!errors || errors.length === 0) {
    box.innerHTML = ""
    return
  }
  box.innerHTML = "<div class=\"panel-errors sm-errors\"><ul>" + errors.map(function(error) {
    return "<li>" + smEscape(error) + "</li>"
  }).join("") + "</ul></div>"
  box.scrollIntoView({ block: "nearest", behavior: "smooth" })
}

// A follow address carries {value} where the new name goes. One written for a
// page with no query yet starts its query with & - that becomes the ?.
function smFollowUrl(template, value) {
  let url = template.replace("{value}", encodeURIComponent(value))
  if (url.indexOf("?") === -1 && url.indexOf("&") !== -1) url = url.replace("&", "?")
  return url
}

// --- Rows that open into their forms ---
//
// Each part shows as a row; tapping it (data-sm-toggle) opens its form
// (data-sm-panel with the same key) in its place. One is open at a time:
// opening one closes every other open form that doesn't hold it, so a "+ Route"
// inside an open event leaves the event open.

function smSetOpen(key, open) {
  const page = smRoot()
  if (!page) return
  page.querySelectorAll("[data-sm-panel=\"" + key + "\"]").forEach(function(panel) {
    panel.hidden = !open
    if (panel.parentElement.matches(".sm-item")) panel.parentElement.classList.toggle("sm-open", open)
  })
  page.querySelectorAll("[data-sm-toggle=\"" + key + "\"]").forEach(function(toggle) {
    toggle.setAttribute("aria-expanded", String(open))
  })
}

function smToggle(key) {
  const page = smRoot()
  const panel = page.querySelector("[data-sm-panel=\"" + key + "\"]")
  if (!panel) return
  const opening = panel.hidden
  if (opening) {
    page.querySelectorAll("[data-sm-panel]:not([hidden])").forEach(function(other) {
      if (!other.contains(panel)) smSetOpen(other.dataset.smPanel, false)
    })
  }
  smSetOpen(key, opening)
  // An add form starts on its first box, ready to type a name.
  if (opening && panel.matches(".sm-new")) {
    const first = panel.querySelector("input[type=text], select")
    if (first) first.focus()
  }
}

function smOpenKeys() {
  return Array.from(smRoot().querySelectorAll("[data-sm-panel]:not([hidden])")).map(function(panel) {
    return panel.dataset.smPanel
  })
}

// Draws the editor again from the page as the server now renders it, keeping
// the field that has focus and whichever forms were open, less `close`.
function smRefresh(close) {
  const page = smRoot()
  const active = document.activeElement
  const focusField = active && active.closest("[data-sm-root]") ? active.getAttribute("data-sm-field") : null
  const openKeys = smOpenKeys().filter(function(key) { return !(close || []).includes(key) })
  const openDetails = Array.from(page.querySelectorAll("details")).map(function(node) { return node.open })

  return fetch(window.location.href, { headers: { "Accept": "text/html" } }).then(function(response) {
    return response.text()
  }).then(function(html) {
    const fresh = new DOMParser().parseFromString(html, "text/html").querySelector("[data-sm-root]")
    if (!fresh) {
      window.location.reload()
      return
    }
    page.innerHTML = fresh.innerHTML
    smPaintDurations(page)
    page.querySelectorAll("details").forEach(function(node, index) {
      if (index < openDetails.length) node.open = openDetails[index]
    })
    openKeys.forEach(function(key) { smSetOpen(key, true) })
    if (focusField) {
      const field = page.querySelector("[data-sm-field=\"" + focusField + "\"]")
      if (field) field.focus()
    }
  })
}

function smSave(definition, extra, busy) {
  const page = smRoot()
  busy.forEach(function(node) { node.disabled = true })
  const body = Object.assign({ definition: definition }, extra || {})
  return fetch(page.dataset.smUrl, {
    method:  "PATCH",
    headers: {
      "Accept":       "application/json",
      "Content-Type": "application/json",
      "X-CSRF-Token": (document.querySelector("meta[name=csrf-token]") || {}).content,
    },
    body: JSON.stringify(body),
  }).then(function(response) {
    return response.json().catch(function() { return {} }).then(function(reply) {
      if (!response.ok) throw reply.errors || ["Not saved"]
      return reply
    })
  }).then(function(reply) {
    smShowErrors([])
    return reply
  }).catch(function(errors) {
    busy.forEach(function(node) {
      node.disabled = false
      node.classList.add("sm-invalid")
    })
    smShowErrors(Array.isArray(errors) ? errors : [String(errors)])
    throw errors
  })
}

function smAfterSave(next, close) {
  if (next) {
    window.location.assign(next)
  } else {
    smRefresh(close)
  }
}

// --- A field changed ---

function smFieldChanged(input) {
  const definition = smDefinition()
  const path = input.dataset.smField
  const keys = smKeys(path)
  const extra = {}
  let next = null

  if ("smTarget" in input.dataset) {
    smTarget(smDig(definition, keys, true), input.value)
  } else {
    const last = keys.pop()
    const parent = smDig(definition, keys, true)
    const value = smValue(input)
    // A duration that can't be read stays in its box, flagged by its readback.
    if (value === undefined) return
    if (input.dataset.smRename) {
      extra.rename = { kind: input.dataset.smRename, from: parent[last], to: value }
      if (input.dataset.smFollow && value) next = smFollowUrl(input.dataset.smFollow, value)
    }
    if ("smExclusive" in input.dataset && value === true) {
      const siblings = smDig(definition, keys.slice(0, -1), false) || []
      siblings.forEach(function(item) { item[last] = false })
    }
    parent[last] = value
    if (input.dataset.smClear) delete parent[input.dataset.smClear]
  }

  const busy = input.type === "radio" ? Array.from(document.getElementsByName(input.name)) : [input]
  smSave(definition, extra, busy).then(function() { smAfterSave(next) }).catch(function() {})
}

// --- An adder's inputs are all filled in ---

function smAdderChanged(adder) {
  const values = {}
  let missing = false
  adder.querySelectorAll("input[name], select[name]").forEach(function(input) {
    if (input.type === "radio" && !input.checked) return
    values[input.name] = input.value.trim()
    if (input.required && !values[input.name]) missing = true
  })
  if (missing) return

  const definition = smDefinition()
  const keys = smKeys(adder.dataset.smAdd)
  const last = keys.pop()
  const parent = smDig(definition, keys, true)
  if (!Array.isArray(parent[last])) parent[last] = []
  parent[last].push(smFill(JSON.parse(adder.dataset.smShape), values))

  const busy = Array.from(adder.querySelectorAll("input, select"))
  const panel = adder.closest("[data-sm-panel]")
  smSave(definition, {}, busy).then(function() {
    smAfterSave(null, panel ? [panel.dataset.smPanel] : [])
  }).catch(function() {})
}

// --- A remove button ---

function smRemove(button) {
  if (button.dataset.smConfirm && !window.confirm(button.dataset.smConfirm)) return

  const definition = smDefinition()
  const extra = {}
  if (button.dataset.smPrune) {
    const at = button.dataset.smPrune.indexOf(":")
    extra.prune = { kind: button.dataset.smPrune.slice(0, at), name: button.dataset.smPrune.slice(at + 1) }
  } else {
    smRemovePath(definition, button.dataset.smRemove)
  }
  // What was removed takes its open form with it; the row that moves up into
  // its place opens closed.
  const panel = button.closest("[data-sm-panel]")
  smSave(definition, extra, [button]).then(function() {
    smAfterSave(button.dataset.smThen || null, panel ? [panel.dataset.smPanel] : [])
  }).catch(function() {})
}

// A row is a div acting as a button, so Enter and Space open it too.
document.addEventListener("keydown", function(evt) {
  if (evt.key !== "Enter" && evt.key !== " ") return
  if (!evt.target.matches("[data-sm-root] .sm-item-row[data-sm-toggle]")) return

  evt.preventDefault()
  smToggle(evt.target.dataset.smToggle)
})

// A task's own on/off, saved to the task rather than the class.
function smTaskEnabled(input) {
  input.disabled = true
  fetch(input.dataset.smTaskEnabled, {
    method:  "PATCH",
    headers: {
      "Accept":       "application/json",
      "Content-Type": "application/json",
      "X-CSRF-Token": (document.querySelector("meta[name=csrf-token]") || {}).content,
    },
    body: JSON.stringify({ task: { enabled: input.checked } }),
  }).then(function(response) {
    if (!response.ok) throw new Error("Not saved")
    input.closest(".sm-task").classList.toggle("sm-task-off", !input.checked)
  }).catch(function() {
    input.checked = !input.checked
    input.classList.add("sm-invalid")
  }).finally(function() {
    input.disabled = false
  })
}

document.addEventListener("change", function(evt) {
  const target = evt.target

  if (target.matches("[data-sm-task-enabled]")) {
    smTaskEnabled(target)
    return
  }

  // A duration box outside the editor hands its seconds to the form's own
  // field, with the unit so the server can't read them as minutes.
  if (target.matches("[data-sm-autosubmit][data-sm-duration]")) {
    const seconds = smDurationValue(target)
    if (seconds === undefined || seconds === null) return
    target.form.querySelector("input[type=hidden][name=value]").value = seconds + "s"
    target.form.requestSubmit()
    return
  }

  if (target.matches("[data-sm-autosubmit]")) {
    target.form.requestSubmit()
    return
  }

  if (!target.closest("[data-sm-root]")) return

  const adder = target.closest("[data-sm-add]")
  if (adder) {
    smAdderChanged(adder)
  } else if (target.matches("[data-sm-field]")) {
    target.classList.remove("sm-invalid")
    smFieldChanged(target)
  }
})

document.addEventListener("click", function(evt) {
  const remove = evt.target.closest("[data-sm-root] [data-sm-remove]")
  if (remove) {
    evt.preventDefault()
    smRemove(remove)
    return
  }

  const toggle = evt.target.closest("[data-sm-root] [data-sm-toggle]")
  if (toggle && !evt.target.closest("a, .panel-info, .panel-info-tip")) {
    evt.preventDefault()
    smToggle(toggle.dataset.smToggle)
    return
  }

  const copy = evt.target.closest(".sm-app [data-sm-copy]")
  if (copy) {
    const text = copy.closest("details").querySelector("[data-sm-copy-text]")
    const done = function() {
      copy.textContent = "Copied"
      setTimeout(function() { copy.textContent = "Copy" }, 1500)
    }
    if (navigator.clipboard) {
      navigator.clipboard.writeText(text.value).then(done)
    } else {
      text.select()
      document.execCommand("copy")
      done()
    }
  }
})

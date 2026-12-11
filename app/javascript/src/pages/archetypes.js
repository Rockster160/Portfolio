// The archetype pages save each change as it's made. Every field names where
// it lives in the archetype's definition (data-ench-field="timers.2.at.amount"): a
// change writes it into a copy of the definition and PATCHes the whole thing,
// and the server answers with the definition it saved or why it refused it.
// Once saved, the page is fetched again and its editor swapped in, so what
// shows is always what the server drew from the saved definition.
//
// A field greys out until the server answers. A refused change stays on screen,
// outlined, with the server's reasons above the editor.
//
// Durations use the app's one duration box (ritual_step.js): its shorthand,
// its placeholder and its readback, and go to the server as whole seconds.

import { parseDuration, formatDurationShort } from "./timers/duration.js"
import { DURATION_PLACEHOLDER, durationRead } from "./familiar/ritual_step.js"

// --- Duration boxes ---

// A duration box may also name a duration trait, so the timer follows it.
function enchDurationName(input) {
  const raw = input.value.trim()
  const names = (input.dataset.enchNames || "").split(" ")
  return raw && names.includes(raw) ? raw : null
}

// Whole seconds, a trait's name, null when blank, or undefined when it can't
// be read.
function enchDurationValue(input) {
  const raw = input.value.trim()
  if (!raw) return null
  const name = enchDurationName(input)
  if (name) return name
  const seconds = parseDuration(raw)
  return seconds == null ? undefined : seconds
}

function enchPaintDuration(input) {
  const read = input.parentElement.querySelector(".familiar-arg-read")
  if (!read) return
  const name = enchDurationName(input)
  read.textContent = name ? "follows " + name : durationRead(input.value)
  read.dataset.unreadable = String(enchDurationValue(input) === undefined)
}

function enchPaintDurations(scope) {
  scope.querySelectorAll("[data-ench-duration]").forEach(function(input) {
    input.placeholder = DURATION_PLACEHOLDER
    if (input.dataset.enchSeconds && !input.value) {
      input.value = formatDurationShort(Number(input.dataset.enchSeconds))
    }
    enchPaintDuration(input)
  })
}

if (document.readyState === "loading") {
  document.addEventListener("DOMContentLoaded", function() { enchPaintDurations(document) })
} else {
  enchPaintDurations(document)
}

document.addEventListener("input", function(evt) {
  if (evt.target.matches("[data-ench-duration]")) enchPaintDuration(evt.target)
})

function enchRoot() {
  return document.querySelector("[data-ench-root]")
}

function enchDefinition() {
  return JSON.parse(enchRoot().querySelector("[data-ench-definition]").textContent)
}

function enchKeys(path) {
  return path.split(".").map(function(key) { return /^\d+$/.test(key) ? Number(key) : key })
}

function enchDig(object, keys, create) {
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

function enchRemovePath(object, path) {
  const keys = enchKeys(path)
  const last = keys.pop()
  const parent = enchDig(object, keys, false)
  if (!parent) return
  if (Array.isArray(parent)) {
    parent.splice(last, 1)
  } else {
    delete parent[last]
  }
}

function enchValue(input) {
  if ("enchDuration" in input.dataset) return enchDurationValue(input)
  // An "on" box stores `disabled`, so it saves the opposite of what it shows.
  if (input.type === "checkbox") return "enchInvert" in input.dataset ? !input.checked : input.checked
  return input.value === "" ? null : input.value
}

// "is:napping" or "sign:around", as a part of a sign holds it.
function enchTarget(part, target) {
  delete part.is
  delete part.sign
  if (!target) return
  const at = target.indexOf(":")
  part[target.slice(0, at)] = target.slice(at + 1)
}

// An adder's shape with each "$name" swapped for that input's value.
function enchFill(shape, values) {
  if (Array.isArray(shape)) return shape.map(function(item) { return enchFill(item, values) })
  if (shape && typeof shape === "object") {
    const out = {}
    Object.keys(shape).forEach(function(key) { out[key] = enchFill(shape[key], values) })
    if ("_target" in out) {
      const target = out._target
      delete out._target
      enchTarget(out, target)
    }
    return out
  }
  if (typeof shape === "string" && shape.startsWith("$")) {
    const value = values[shape.slice(1)]
    return value === undefined || value === "" ? null : value
  }
  return shape
}

function enchEscape(text) {
  const span = document.createElement("span")
  span.textContent = text
  return span.innerHTML
}

function enchShowErrors(errors) {
  const box = enchRoot().querySelector("[data-ench-errors]")
  if (!box) return
  if (!errors || errors.length === 0) {
    box.innerHTML = ""
    return
  }
  box.innerHTML = "<div class=\"panel-errors ench-errors\"><ul>" + errors.map(function(error) {
    return "<li>" + enchEscape(error) + "</li>"
  }).join("") + "</ul></div>"
  box.scrollIntoView({ block: "nearest", behavior: "smooth" })
}

// A follow address carries {value} where the new name goes. One written for a
// page with no query yet starts its query with & - that becomes the ?.
function enchFollowUrl(template, value) {
  let url = template.replace("{value}", encodeURIComponent(value))
  if (url.indexOf("?") === -1 && url.indexOf("&") !== -1) url = url.replace("&", "?")
  return url
}

// --- Rows that open into their forms ---
//
// Each part shows as a row; tapping it (data-ench-toggle) opens its form
// (data-ench-panel with the same key) in its place. One is open at a time:
// opening one closes every other open form that doesn't hold it, so a "+ Route"
// inside an open shift leaves the shift open.

function enchSetOpen(key, open) {
  const page = enchRoot()
  if (!page) return
  page.querySelectorAll("[data-ench-panel=\"" + key + "\"]").forEach(function(panel) {
    panel.hidden = !open
    if (panel.parentElement.matches(".ench-item")) panel.parentElement.classList.toggle("ench-open", open)
  })
  page.querySelectorAll("[data-ench-toggle=\"" + key + "\"]").forEach(function(toggle) {
    toggle.setAttribute("aria-expanded", String(open))
  })
}

function enchToggle(key) {
  const page = enchRoot()
  const panel = page.querySelector("[data-ench-panel=\"" + key + "\"]")
  if (!panel) return
  const opening = panel.hidden
  if (opening) {
    page.querySelectorAll("[data-ench-panel]:not([hidden])").forEach(function(other) {
      if (!other.contains(panel)) enchSetOpen(other.dataset.enchPanel, false)
    })
  }
  enchSetOpen(key, opening)
  // An add form starts on its first box, ready to type a name.
  if (opening && panel.matches(".ench-new")) {
    const first = panel.querySelector("input[type=text], select")
    if (first) first.focus()
  }
}

function enchOpenKeys() {
  return Array.from(enchRoot().querySelectorAll("[data-ench-panel]:not([hidden])")).map(function(panel) {
    return panel.dataset.enchPanel
  })
}

// Draws the editor again from the page as the server now renders it, keeping
// the field that has focus and whichever forms were open, less `close`.
function enchRefresh(close) {
  const page = enchRoot()
  const active = document.activeElement
  const focusField = active && active.closest("[data-ench-root]") ? active.getAttribute("data-ench-field") : null
  const openKeys = enchOpenKeys().filter(function(key) { return !(close || []).includes(key) })
  const openDetails = Array.from(page.querySelectorAll("details")).map(function(node) { return node.open })

  return fetch(window.location.href, { headers: { "Accept": "text/html" } }).then(function(response) {
    return response.text()
  }).then(function(html) {
    const fresh = new DOMParser().parseFromString(html, "text/html").querySelector("[data-ench-root]")
    if (!fresh) {
      window.location.reload()
      return
    }
    page.innerHTML = fresh.innerHTML
    enchPaintDurations(page)
    page.querySelectorAll("details").forEach(function(node, index) {
      if (index < openDetails.length) node.open = openDetails[index]
    })
    openKeys.forEach(function(key) { enchSetOpen(key, true) })
    if (focusField) {
      const field = page.querySelector("[data-ench-field=\"" + focusField + "\"]")
      if (field) field.focus()
    }
  })
}

function enchSave(definition, extra, busy) {
  const page = enchRoot()
  busy.forEach(function(node) { node.disabled = true })
  const body = Object.assign({ definition: definition }, extra || {})
  return fetch(page.dataset.enchUrl, {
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
    enchShowErrors([])
    return reply
  }).catch(function(errors) {
    busy.forEach(function(node) {
      node.disabled = false
      node.classList.add("ench-invalid")
    })
    enchShowErrors(Array.isArray(errors) ? errors : [String(errors)])
    throw errors
  })
}

function enchAfterSave(next, close) {
  if (next) {
    window.location.assign(next)
  } else {
    enchRefresh(close)
  }
}

// --- A field changed ---

function enchFieldChanged(input) {
  const definition = enchDefinition()
  const path = input.dataset.enchField
  const keys = enchKeys(path)
  const extra = {}
  let next = null

  if ("enchTarget" in input.dataset) {
    enchTarget(enchDig(definition, keys, true), input.value)
  } else {
    const last = keys.pop()
    const parent = enchDig(definition, keys, true)
    const value = enchValue(input)
    // A duration that can't be read stays in its box, flagged by its readback.
    if (value === undefined) return
    if (input.dataset.enchRename) {
      extra.rename = { kind: input.dataset.enchRename, from: parent[last], to: value }
      if (input.dataset.enchFollow && value) next = enchFollowUrl(input.dataset.enchFollow, value)
    }
    if ("enchExclusive" in input.dataset && value === true) {
      const siblings = enchDig(definition, keys.slice(0, -1), false) || []
      siblings.forEach(function(item) { item[last] = false })
    }
    parent[last] = value
    if (input.dataset.enchClear) delete parent[input.dataset.enchClear]
  }

  const busy = input.type === "radio" ? Array.from(document.getElementsByName(input.name)) : [input]
  enchSave(definition, extra, busy).then(function() { enchAfterSave(next) }).catch(function() {})
}

// --- An adder's inputs are all filled in ---

function enchAdderChanged(adder) {
  const values = {}
  let missing = false
  adder.querySelectorAll("input[name], select[name]").forEach(function(input) {
    if (input.type === "radio" && !input.checked) return
    values[input.name] = input.value.trim()
    if (input.required && !values[input.name]) missing = true
  })
  if (missing) return

  const definition = enchDefinition()
  const keys = enchKeys(adder.dataset.enchAdd)
  const last = keys.pop()
  const parent = enchDig(definition, keys, true)
  if (!Array.isArray(parent[last])) parent[last] = []
  parent[last].push(enchFill(JSON.parse(adder.dataset.enchShape), values))

  const busy = Array.from(adder.querySelectorAll("input, select"))
  const panel = adder.closest("[data-ench-panel]")
  enchSave(definition, {}, busy).then(function() {
    enchAfterSave(null, panel ? [panel.dataset.enchPanel] : [])
  }).catch(function() {})
}

// --- A remove button ---

function enchRemove(button) {
  if (button.dataset.enchConfirm && !window.confirm(button.dataset.enchConfirm)) return

  const definition = enchDefinition()
  const extra = {}
  if (button.dataset.enchPrune) {
    const at = button.dataset.enchPrune.indexOf(":")
    extra.prune = { kind: button.dataset.enchPrune.slice(0, at), name: button.dataset.enchPrune.slice(at + 1) }
  } else {
    enchRemovePath(definition, button.dataset.enchRemove)
  }
  // What was removed takes its open form with it; the row that moves up into
  // its place opens closed.
  const panel = button.closest("[data-ench-panel]")
  enchSave(definition, extra, [button]).then(function() {
    enchAfterSave(button.dataset.enchThen || null, panel ? [panel.dataset.enchPanel] : [])
  }).catch(function() {})
}

// A row is a div acting as a button, so Enter and Space open it too.
document.addEventListener("keydown", function(evt) {
  if (evt.key !== "Enter" && evt.key !== " ") return
  if (!evt.target.matches("[data-ench-root] .ench-item-row[data-ench-toggle]")) return

  evt.preventDefault()
  enchToggle(evt.target.dataset.enchToggle)
})

// A spell's own on/off, saved to the spell rather than the archetype.
function enchSpellEnabled(input) {
  input.disabled = true
  fetch(input.dataset.enchSpellEnabled, {
    method:  "PATCH",
    headers: {
      "Accept":       "application/json",
      "Content-Type": "application/json",
      "X-CSRF-Token": (document.querySelector("meta[name=csrf-token]") || {}).content,
    },
    body: JSON.stringify({ spell: { enabled: input.checked } }),
  }).then(function(response) {
    if (!response.ok) throw new Error("Not saved")
    input.closest(".ench-spell").classList.toggle("ench-spell-off", !input.checked)
  }).catch(function() {
    input.checked = !input.checked
    input.classList.add("ench-invalid")
  }).finally(function() {
    input.disabled = false
  })
}

document.addEventListener("change", function(evt) {
  const target = evt.target

  if (target.matches("[data-ench-spell-enabled]")) {
    enchSpellEnabled(target)
    return
  }

  // A duration box outside the editor hands its seconds to the form's own
  // field, with the unit so the server can't read them as minutes.
  if (target.matches("[data-ench-autosubmit][data-ench-duration]")) {
    const seconds = enchDurationValue(target)
    if (seconds === undefined || seconds === null) return
    target.form.querySelector("input[type=hidden][name=value]").value = seconds + "s"
    target.form.requestSubmit()
    return
  }

  if (target.matches("[data-ench-autosubmit]")) {
    target.form.requestSubmit()
    return
  }

  if (!target.closest("[data-ench-root]")) return

  const adder = target.closest("[data-ench-add]")
  if (adder) {
    enchAdderChanged(adder)
  } else if (target.matches("[data-ench-field]")) {
    target.classList.remove("ench-invalid")
    enchFieldChanged(target)
  }
})

document.addEventListener("click", function(evt) {
  const remove = evt.target.closest("[data-ench-root] [data-ench-remove]")
  if (remove) {
    evt.preventDefault()
    enchRemove(remove)
    return
  }

  const toggle = evt.target.closest("[data-ench-root] [data-ench-toggle]")
  if (toggle && !evt.target.closest("a, .panel-info, .panel-info-tip")) {
    evt.preventDefault()
    enchToggle(toggle.dataset.enchToggle)
    return
  }

  const copy = evt.target.closest(".ench-app [data-ench-copy]")
  if (copy) {
    const text = copy.closest("details").querySelector("[data-ench-copy-text]")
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

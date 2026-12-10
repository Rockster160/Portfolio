// The readings page saves each change as it's made. A control greys out until
// the server answers, then shows what it saved; a refused save puts it back.
$(document).ready(function() {
  const page = document.querySelector("[data-readings]")
  if (!page) return

  const csrfToken = (document.querySelector("meta[name=csrf-token]") || {}).content

  function request(url, method, body) {
    return fetch(url, {
      method: method,
      headers: { "Accept": "application/json", "Content-Type": "application/json", "X-CSRF-Token": csrfToken },
      body: body ? JSON.stringify(body) : undefined,
    }).then(function(response) {
      return response.json().catch(function() { return {} }).then(function(reply) {
        if (!response.ok) throw new Error(reply.message || "Not saved")
        return reply
      })
    })
  }

  function failed(error) {
    addFlashAlert((error && error.message) || String(error))
  }

  function busy(nodes, on) {
    nodes.forEach(function(node) { node.disabled = on })
  }

  // --- Keys: name and unit, and deleting one ---

  page.querySelectorAll("[data-reading-key]").forEach(function(row) {
    const url = row.dataset.readingKey

    row.querySelectorAll("[data-reading-key-field]").forEach(function(input) {
      let saved = input.value
      input.addEventListener("change", function() {
        busy([input], true)
        const body = { reading_key: {} }
        body.reading_key[input.name] = input.value
        request(url, "PATCH", body).then(function(reply) {
          saved = reply[input.name] || ""
          input.value = saved
          if (input.name === "name") {
            const label = row.querySelector("[data-reading-key-label]")
            label.textContent = saved || label.dataset.fallback
          }
        }).catch(function(error) {
          input.value = saved
          failed(error)
        }).finally(function() { busy([input], false) })
      })
    })

    const remove = row.querySelector("[data-reading-key-delete]")
    remove.addEventListener("click", function() {
      if (!window.confirm(remove.dataset.message)) return

      busy([remove], true)
      request(url, "DELETE").then(function() {
        const group = row.closest(".readings-group")
        row.remove()
        if (group && !group.querySelector("[data-reading-key]")) group.remove()
      }).catch(function(error) {
        busy([remove], false)
        failed(error)
      })
    })
  })

  // --- Rules: every field of a row saves together; the blank last row creates ---

  const rules = page.querySelector("[data-reading-rules]")
  const blank = rules.querySelector("[data-reading-rule-new]").cloneNode(true)

  function fields(row) {
    return Array.from(row.querySelectorAll("input, select"))
  }

  function read(row) {
    const values = {}
    fields(row).forEach(function(input) { values[input.name] = input.value })
    return values
  }

  function write(row, values) {
    fields(row).forEach(function(input) {
      const value = values[input.name]
      input.value = (value === null || value === undefined) ? "" : value
    })
    showThreshold(row)
  }

  // A threshold only means something to the two modes that compare by amount.
  function showThreshold(row) {
    const mode = row.querySelector("[name=mode]").value
    const threshold = row.querySelector("[name=threshold]")
    threshold.hidden = mode !== "delta" && mode !== "distance"
    threshold.placeholder = mode === "distance" ? "Meters" : "Amount"
  }

  function wire(row) {
    let saved = read(row)
    showThreshold(row)

    fields(row).forEach(function(input) {
      input.addEventListener("change", function() {
        showThreshold(row)
        const values = read(row)
        const creating = !row.dataset.readingRule
        if (creating && !values.pattern.trim()) return

        busy(fields(row), true)
        const url = creating ? rules.dataset.createUrl : row.dataset.readingRule
        request(url, creating ? "POST" : "PATCH", { reading_rule: values }).then(function(reply) {
          saved = {
            pattern: reply.pattern,
            mode: reply.mode,
            threshold: reply.threshold,
            minimum: reply.minimum,
            maximum: reply.maximum,
            spike: reply.spike,
          }
          write(row, saved)
          if (creating) settle(row, reply.id)
        }).catch(function(error) {
          if (!creating) write(row, saved)
          failed(error)
        }).finally(function() { busy(fields(row), false) })
      })
    })

    const remove = row.querySelector("[data-reading-rule-delete]")
    if (remove) wireDelete(row, remove)
  }

  function wireDelete(row, remove) {
    remove.addEventListener("click", function() {
      busy([remove], true)
      request(row.dataset.readingRule, "DELETE").then(function() {
        row.remove()
      }).catch(function(error) {
        busy([remove], false)
        failed(error)
      })
    })
  }

  // The new row became a saved rule: give it its address and a delete button,
  // and put a fresh blank row under it.
  function settle(row, id) {
    row.removeAttribute("data-reading-rule-new")
    row.dataset.readingRule = rules.dataset.createUrl + "/" + id
    const remove = document.createElement("button")
    remove.type = "button"
    remove.className = "panel-row-action"
    remove.setAttribute("data-reading-rule-delete", "")
    remove.setAttribute("aria-label", "Delete rule")
    remove.textContent = "×"
    row.querySelector("span.panel-row-action").replaceWith(remove)
    wireDelete(row, remove)

    const fresh = blank.cloneNode(true)
    rules.appendChild(fresh)
    wire(fresh)
  }

  rules.querySelectorAll(".readings-rule").forEach(wire)
})

// A saved invoice saves as it's typed in, a moment after the last key, and
// swaps in the sheet the server drew from what it saved. A new one saves
// nothing until Save: typing only redraws the sheet, and picking a company
// fills the form in as that company's next invoice. Requests go one at a time,
// in order, so a slow reply never draws over a newer one.
(function() {
  let timer = null
  let chain = Promise.resolve()
  let filledFor = null

  function csrfToken() {
    return (document.querySelector("meta[name=csrf-token]") || {}).content
  }

  function field(form, name) {
    return form.querySelector("[name=" + name + "]")
  }

  function collect(form) {
    const value = function(name) { return field(form, name).value }
    const rows = Array.from(form.querySelectorAll("[data-invoice-item]"))

    return {
      invoice: {
        company:   value("company"),
        number:    value("number"),
        issued_on: value("issued_on"),
        due_on:    value("due_on"),
        sender:    value("sender"),
        recipient: value("recipient"),
        notes:     value("notes"),
        items:     rows.map(function(row) {
          const cell = function(name) { return row.querySelector("[data-field=" + name + "]").value }
          return { description: cell("description"), quantity: cell("quantity"), rate: cell("rate") }
        }),
      },
    }
  }

  function request(url, method, body, keepalive) {
    return fetch(url, {
      method:    method,
      keepalive: !!keepalive,
      headers:   {
        "Accept":       "application/json",
        "Content-Type": "application/json",
        "X-CSRF-Token": csrfToken(),
      },
      body: body ? JSON.stringify(body) : undefined,
    })
  }

  function answer(response) {
    return response.json().catch(function() { return {} }).then(function(reply) {
      if (!response.ok) throw new Error(reply.message || "Not saved")
      return reply
    })
  }

  function drawSheet(reply) {
    const sheet = document.querySelector("[data-invoice-sheet]")
    if (sheet && reply.sheet) sheet.innerHTML = reply.sheet
  }

  function inOrder(step) {
    chain = chain.then(step).catch(function(error) { addFlashAlert(error.message) })
    return chain
  }

  function refresh(form) {
    clearTimeout(timer)
    timer = null

    if (form.dataset.invoiceForm) {
      return inOrder(function() {
        return request(form.dataset.invoiceForm, "PATCH", collect(form)).then(answer).then(function(reply) {
          drawSheet(reply)
          const number = field(form, "number")
          if (reply.number && number !== document.activeElement) number.value = reply.number
        })
      })
    }

    return inOrder(function() {
      return request(form.dataset.invoicePreview, "POST", collect(form)).then(answer).then(drawSheet)
    })
  }

  function queue(form) {
    clearTimeout(timer)
    timer = setTimeout(function() { refresh(form) }, 400)
  }

  function setItems(form, items) {
    const template = form.querySelector("[data-invoice-item-template]")
    const list = form.querySelector("[data-invoice-items]")
    list.innerHTML = ""

    items.forEach(function(item) {
      list.appendChild(template.content.cloneNode(true))
      const row = list.lastElementChild
      row.querySelector("[data-field=description]").value = item.description || ""
      row.querySelector("[data-field=quantity]").value = item.quantity == null ? "" : item.quantity
      row.querySelector("[data-field=rate]").value = item.rate == null ? "" : item.rate
    })
  }

  // A company picked on the New form fills in everything about its next
  // invoice; the sender stays as it is.
  function fillFor(form, name) {
    name = name.trim()
    if (!name || name === filledFor) return
    filledFor = name
    clearTimeout(timer)
    timer = null

    inOrder(function() {
      const url = form.dataset.invoiceStart + "?company=" + encodeURIComponent(name)
      return fetch(url, { headers: { "Accept": "application/json" } }).then(answer).then(function(reply) {
        if (field(form, "company").value.trim() !== name) return

        ;["number", "issued_on", "due_on", "recipient", "notes"].forEach(function(key) {
          field(form, key).value = reply[key] || ""
        })
        setItems(form, reply.items || [])
        drawSheet(reply)
      })
    })
  }

  function knownCompany(input) {
    const name = input.value.trim().toLowerCase()
    return !!name && Array.from(input.list ? input.list.options : []).some(function(option) {
      return option.value.toLowerCase() === name
    })
  }

  // The company only counts once it's picked or left, so typing a name never
  // fills the form in or saves a company for every letter.
  function companyPicked(form, input) {
    if (form.dataset.invoiceForm) {
      refresh(form)
    } else {
      fillFor(form, input.value)
    }
  }

  document.addEventListener("input", function(evt) {
    const form = evt.target.closest("[data-invoice-form], [data-invoice-new]")
    if (!form) return

    if (evt.target.name === "company") {
      if (knownCompany(evt.target)) companyPicked(form, evt.target)
      return
    }
    queue(form)
  })

  document.addEventListener("change", function(evt) {
    const form = evt.target.closest("[data-invoice-form], [data-invoice-new]")
    if (form && evt.target.name === "company") companyPicked(form, evt.target)
  })

  document.addEventListener("submit", function(evt) {
    if (evt.target.closest("[data-invoice-form], [data-invoice-new]")) evt.preventDefault()
  })

  document.addEventListener("click", function(evt) {
    const form = document.querySelector("[data-invoice-form], [data-invoice-new]")
    if (!form) return

    if (evt.target.closest("[data-invoice-item-add]")) {
      const template = form.querySelector("[data-invoice-item-template]")
      const list = form.querySelector("[data-invoice-items]")
      list.appendChild(template.content.cloneNode(true))
      list.lastElementChild.querySelector("[data-field=description]").focus()
      refresh(form)
      return
    }

    const remove = evt.target.closest("[data-invoice-item-remove]")
    if (remove) {
      remove.closest("[data-invoice-item]").remove()
      refresh(form)
      return
    }

    const save = evt.target.closest("[data-invoice-save]")
    if (save) {
      clearTimeout(timer)
      timer = null
      save.disabled = true
      inOrder(function() {
        return request(form.dataset.invoiceNew, "POST", collect(form)).then(answer).then(function(reply) {
          window.location = reply.url
        })
      }).then(function() { save.disabled = false })
      return
    }

    // The download waits for whatever was just typed to land first.
    const download = evt.target.closest("[data-invoice-download]")
    if (download && timer) {
      evt.preventDefault()
      refresh(form).then(function() { window.location = download.href })
    }
  })

  // Leaving a saved invoice with a save still waiting sends it on the way out.
  window.addEventListener("pagehide", function() {
    const form = document.querySelector("[data-invoice-form]")
    if (form && timer) request(form.dataset.invoiceForm, "PATCH", collect(form), true)
  })
})()

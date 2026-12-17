// The feature roles page saves each change as it's made. A control greys out
// until the server answers, then shows what it saved; a refused save puts it back.
$(document).ready(function() {
  const page = document.querySelector("[data-feature-roles]")
  if (!page) return

  const csrfToken = (document.querySelector("meta[name=csrf-token]") || {}).content
  const list = page.querySelector("[data-feature-role-list]")
  const empty = page.querySelector("[data-feature-roles-empty]")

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

  function holderChip(username, url) {
    const chip = document.createElement("span")
    chip.className = "panel-chip"
    chip.dataset.featureRoleHolder = url
    chip.append(username + " ")
    const remove = document.createElement("button")
    remove.type = "button"
    remove.className = "feature-role-holder-remove"
    remove.dataset.featureRoleHolderRemove = ""
    remove.setAttribute("aria-label", "Remove " + username)
    remove.textContent = "×"
    chip.append(remove)
    return chip
  }

  function wire(role) {
    const url = role.dataset.featureRole
    const title = role.querySelector("[data-feature-role-title]")
    const summary = role.querySelector("[data-feature-role-summary]")
    const holders = role.querySelector("[data-feature-role-holders]")

    // The closed row's second line, redrawn from what the server last confirmed.
    function summarize() {
      const givenTo = role.querySelector("[data-feature-role-given-to]:checked")
      const flags = Array.from(role.querySelectorAll("[data-feature-role-flag]:checked")).map(function(input) {
        return input.dataset.label
      })
      const count = holders.querySelectorAll("[data-feature-role-holder]").length
      const parts = []
      if (givenTo && givenTo.value !== "hand_picked") parts.push(givenTo.dataset.label)
      if (count) parts.push(count + (count === 1 ? " person" : " people"))
      parts.push(flags.length ? flags.join(", ") : "No flags")
      summary.textContent = parts.join(" · ")
    }

    function save(body, controls) {
      busy(controls, true)
      return request(url, "PATCH", { feature_role: body }).finally(function() { busy(controls, false) })
    }

    const name = role.querySelector("[data-feature-role-name]")
    let savedName = name.value
    name.addEventListener("change", function() {
      save({ name: name.value }, [name]).then(function(reply) {
        savedName = reply.name
        name.value = savedName
        title.textContent = savedName
      }).catch(function(error) {
        name.value = savedName
        failed(error)
      })
    })

    const givenTos = Array.from(role.querySelectorAll("[data-feature-role-given-to]"))
    let savedGivenTo = (givenTos.find(function(input) { return input.checked }) || {}).value
    givenTos.forEach(function(input) {
      input.addEventListener("change", function() {
        save({ given_to: input.value }, givenTos).then(function(reply) {
          savedGivenTo = reply.given_to
        }).catch(failed).finally(function() {
          givenTos.forEach(function(other) { other.checked = other.value === savedGivenTo })
          summarize()
        })
      })
    })

    role.querySelectorAll("[data-feature-role-flag]").forEach(function(input) {
      input.addEventListener("change", function() {
        const held = input.checked
        save({ flag: input.value, held: held }, [input]).then(function(reply) {
          input.checked = reply.flags.includes(input.value)
        }).catch(function(error) {
          input.checked = !held
          failed(error)
        }).finally(summarize)
      })
    })

    const add = role.querySelector("[data-feature-role-add]")
    add.addEventListener("change", function() {
      const username = add.value.trim()
      if (!username) return

      busy([add], true)
      request(add.dataset.featureRoleAdd, "POST", { username: username }).then(function(reply) {
        const known = holders.querySelector("[data-feature-role-holder='" + reply.path + "']")
        if (!known) holders.append(holderChip(reply.username, reply.path))
        add.value = ""
        summarize()
      }).catch(failed).finally(function() { busy([add], false) })
    })

    holders.addEventListener("click", function(evt) {
      const remove = evt.target.closest("[data-feature-role-holder-remove]")
      if (!remove) return

      const chip = remove.closest("[data-feature-role-holder]")
      busy([remove], true)
      request(chip.dataset.featureRoleHolder, "DELETE").then(function() {
        chip.remove()
        summarize()
      }).catch(function(error) {
        busy([remove], false)
        failed(error)
      })
    })

    const destroy = role.querySelector("[data-feature-role-delete]")
    destroy.addEventListener("click", function() {
      if (!window.confirm(destroy.dataset.message)) return

      busy([destroy], true)
      request(url, "DELETE").then(function() {
        role.remove()
        empty.hidden = !!list.querySelector("[data-feature-role]")
      }).catch(function(error) {
        busy([destroy], false)
        failed(error)
      })
    })
  }

  list.querySelectorAll("[data-feature-role]").forEach(wire)

  const create = page.querySelector("[data-feature-role-new]")
  create.addEventListener("click", function() {
    busy([create], true)
    request(page.dataset.createUrl, "POST", { feature_role: { name: "New role" } }).then(function(reply) {
      const holder = document.createElement("div")
      holder.innerHTML = reply.html.trim()
      const role = holder.firstElementChild
      list.prepend(role)
      empty.hidden = true
      wire(role)
      const name = role.querySelector("[data-feature-role-name]")
      name.focus()
      name.select()
    }).catch(failed).finally(function() { busy([create], false) })
  })
})

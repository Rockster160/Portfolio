import Sortable from "../../arcana/Sortable.min.js"
import { bindIconStack } from "../icon_stack"
import { loadIconPool, renderIconValue } from "../icon_picker"
import { createSearchPicker } from "../summons_search"

// The apps' pages. Inside Familiar, `window.FamiliarNative` is set before the page
// loads and `familiar` is a message handler whose replies come back as promises;
// inside Lists the same are `window.ListsNative` and `lists`, and inside Agenda
// `window.AgendaNative` and `agenda`. That's how a page
// reaches what lives only on the phone (the send queue, permissions, what's
// being shared). Elsewhere the same pages say to open them in the app.
FamiliarApp = {
  apps: [["FamiliarNative", "familiar"], ["ListsNative", "lists"], ["AgendaNative", "agenda"]],
  handler: function() {
    const handlers = window.webkit && window.webkit.messageHandlers
    if (!handlers) return null

    const app = FamiliarApp.apps.find(function(pair) { return window[pair[0]] && handlers[pair[1]] })
    return app ? handlers[app[1]] : null
  },
  // What the app set before the page loaded: which device this is.
  info: function() {
    return window.FamiliarNative || window.ListsNative || window.AgendaNative || {}
  },
  native: function() {
    return !!FamiliarApp.handler()
  },
  // A save from a page that stays put: JSON both ways, and the server's
  // message as the error when it refuses.
  request: function(url, method, body) {
    const csrfToken = (document.querySelector("meta[name=csrf-token]") || {}).content
    const form = body instanceof FormData
    return fetch(url, {
      method: method,
      headers: Object.assign(
        { "Accept": "application/json", "X-CSRF-Token": csrfToken },
        form ? {} : { "Content-Type": "application/json" },
      ),
      body: form ? body : (body ? JSON.stringify(body) : undefined),
    }).then(function(response) {
      return response.json().catch(function() { return {} }).then(function(reply) {
        if (!response.ok) throw new Error(reply.message || "Not saved")
        return reply
      })
    })
  },
  call: function(name, args) {
    return FamiliarApp.handler().postMessage({ name: name, args: args || {} })
  },
  // The site's modal holding a panel dialog, answering true or false;
  // closing it any other way is a no.
  confirm: function(message) {
    return new Promise(function(resolve) {
      const modal = $(
        "<div class='modal modal-wrapper hidden' tabindex='-1'>" +
          "<div class='modal-content panel-app panel-dialog'>" +
            "<h3 class='panel-dialog-title'>Are you sure?</h3>" +
            "<p></p>" +
            "<div class='panel-buttons'>" +
              "<button type='button' class='panel-btn' data-answer='no'>Cancel</button>" +
              "<button type='button' class='panel-btn panel-btn-primary' data-answer='yes'>OK</button>" +
            "</div>" +
          "</div>" +
        "</div>"
      )
      let answer = false
      modal.find("p").text(message)
      modal.on("click", "[data-answer]", function(evt) {
        evt.stopPropagation()
        answer = this.dataset.answer === "yes"
        hideModal(modal)
      })
      modal.on("modal.hidden", function() {
        resolve(answer)
        setTimeout(function() { modal.remove() }, 400)
      })
      $("body").append(modal)
      showModal(modal)
    })
  },
}

// Inside the app, a link's data-confirm asks in the site's modal instead of the
// phone's alert, and alert() shows as the site's flash.
if (FamiliarApp.native()) {
  window.alert = function(message) { addFlashNotice(String(message)) }

  document.addEventListener("click", function(evt) {
    const target = evt.target.closest && evt.target.closest("[data-confirm]")
    if (!target) return

    evt.preventDefault()
    evt.stopImmediatePropagation()
    const message = target.getAttribute("data-confirm")
    FamiliarApp.confirm(message).then(function(confirmed) {
      if (!confirmed) return

      target.removeAttribute("data-confirm")
      target.click()
      target.setAttribute("data-confirm", message)
    })
  }, true)
}

$(document).ready(function() {
  const html = document.documentElement
  if (FamiliarApp.native()) html.classList.add("familiar-native")

  const page = document.querySelector("[data-familiar-device]")
  if (page && FamiliarApp.native() && String(FamiliarApp.info().deviceId) === page.dataset.familiarDevice) {
    html.classList.add("familiar-this-device")
    // Signing out the phone in hand goes through the app, which signs it out on the server and
    // goes to its login. Signed out here instead, the app would stay on a page it can no longer
    // use until its next check with the server.
    page.querySelector("[data-familiar-sign-out]")?.addEventListener("click", function(evt) {
      if (this.hasAttribute("data-confirm")) return

      evt.preventDefault()
      evt.stopPropagation()
      FamiliarApp.call("signOut")
    })
  }

  function element(tag, className, text) {
    const node = document.createElement(tag)
    if (className) node.className = className
    if (text !== undefined && text !== null) node.textContent = text
    return node
  }

  function when(at) {
    const date = new Date(at)
    return isNaN(date) ? "" : date.toLocaleString()
  }

  function failed(error) {
    addFlashAlert((error && error.message) || String(error))
  }

  const request = FamiliarApp.request

  // Login: hand the new device token to the app.
  const signedIn = document.querySelector("[data-familiar-signed-in]")
  if (signedIn && FamiliarApp.native()) {
    FamiliarApp.call("signedIn", JSON.parse(signedIn.dataset.familiarSignedIn)).catch(failed)
  }

  // Inside the app, ‹ goes back to the app screen it came from: Familiar, or the
  // settings a page was opened from. A page opened straight from a widget or a
  // notification came from nowhere, so ‹ opens its parent in its place.
  function cameFromAppPage() {
    if (!document.referrer) return false
    try {
      const from = new URL(document.referrer)
      const site = location.hostname.replace(/^familiar\./, "")
      if (from.hostname !== site && from.hostname !== "familiar." + site) return false

      // Familiar, or the hearth the app opens to: the only Familiar pages the app keeps.
      if (from.hostname === "familiar." + site && (from.pathname === "/" || from.pathname.startsWith("/hearth/"))) return true

      return /^\/(app\/|account\/app_devices|agenda)/.test(from.pathname)
    } catch (error) {
      return false
    }
  }

  $(document).on("click", "[data-back]", function(evt) {
    if (!FamiliarApp.native()) return

    evt.preventDefault()
    if (cameFromAppPage() && window.history.length > 1) {
      window.history.back()
    } else {
      window.location.replace(this.href)
    }
  })

  // A phone's settings save as they change. The control greys out until the
  // server answers with what it saved, and then shows that; a save that fails
  // puts the control back the way it was.
  const settings = document.querySelector("[data-familiar-settings]")
  if (settings) {
    // Every input of one option: a switch, a row of choices, or a set of pills.
    function inputsFor(name) {
      return Array.from(settings.querySelectorAll("[name]")).filter(function(input) { return input.name === name })
    }

    function read(inputs) {
      const first = inputs[0]
      if (first.name.endsWith("[]")) return inputs.filter(function(input) { return input.checked }).map(function(input) { return input.value })
      if (first.type === "radio") return (inputs.find(function(input) { return input.checked }) || {}).value
      if (first.type === "checkbox") return first.checked
      return first.value
    }

    function write(inputs, value) {
      const first = inputs[0]
      if (first.name.endsWith("[]")) {
        const picked = (value || []).map(String)
        inputs.forEach(function(input) { input.checked = picked.includes(input.value) })
      } else if (first.type === "radio") {
        inputs.forEach(function(input) { input.checked = input.value === String(value) })
      } else if (first.type === "checkbox") {
        first.checked = value === true || value === "true"
      } else {
        first.value = value
      }
    }

    const saved = {}
    function remember(root) {
      root.querySelectorAll("[name^='preferences[']").forEach(function(input) {
        saved[input.name] = read(inputsFor(input.name))
      })
    }
    remember(settings)

    // Swaps `node` for `fresh` without moving what's on screen: a card above
    // the view that grows or shrinks would otherwise push everything below it,
    // and the app's web view doesn't anchor the scroll by itself.
    function replaceInPlace(node, fresh) {
      const before = node.getBoundingClientRect().bottom
      node.replaceWith(fresh)
      if (before > 0) return

      window.scrollBy(0, fresh.getBoundingClientRect().bottom - before)
    }

    // A feature's panel drawn again as the server has it now: on, or waiting
    // on a permission and saying where to allow it.
    function redraw(key) {
      return fetch(window.location.href, { headers: { "Accept": "text/html" } }).then(function(response) {
        return response.text()
      }).then(function(page) {
        const fresh = new DOMParser().parseFromString(page, "text/html").getElementById("feature-" + key)
        const current = document.getElementById("feature-" + key)
        if (!fresh || !current || fresh.outerHTML === current.outerHTML) return

        replaceInPlace(current, fresh)
        remember(fresh)
      })
    }

    // Why a feature isn't on, under its name and as a banner, so a switch
    // never just flips back without a word.
    function problem(key, message) {
      const panel = document.getElementById("feature-" + key)
      const text = panel?.querySelector(".panel-setting-text")
      let note = panel?.querySelector("[data-familiar-permission-note]")
      if (text && !note) {
        note = element("span", "panel-setting-sub")
        note.setAttribute("data-familiar-permission-note", "")
        text.append(note)
      }
      if (note) {
        note.hidden = false
        note.textContent = message
      }
      failed(message)
    }

    // What the app said about a permission it asked for and didn't get.
    const NOT_ALLOWED = {
      denied:       "Not allowed: it's turned off for Familiar in Settings",
      undetermined: "Not allowed yet",
    }

    // The feature shows as on, its options open, the moment Allow is tapped;
    // iOS can take a while to answer (Location asks twice). Not allowed yet,
    // it waits rather than going back to off: the panel says where to allow
    // it, and it switches on by itself once the app is back in front with it
    // allowed. Allowed, the panel is drawn again for what the phone has just
    // sent (its calendars and lists).
    $(settings).on("click", "[data-familiar-allow]", function() {
      const button = this
      const key = button.dataset.familiarAllow
      const panel = document.getElementById("feature-" + key)
      const toggle = panel.querySelector("[name='features[]']")
      const options = panel.querySelector("[data-familiar-options]")

      const label = button.textContent
      button.disabled = true
      button.textContent = "Checking…"
      options.hidden = false
      toggle.checked = true
      FamiliarApp.call("requestPermission", { feature: key }).then(function(reply) {
        return redraw(key).then(function() {
          const now = document.getElementById("feature-" + key)
          const on = now?.querySelector("[name='features[]']")?.checked
          if (reply && reply.state !== "granted" && !on) problem(key, NOT_ALLOWED[reply.state] || "Not allowed")
        })
      }).catch(function(error) {
        failed(error)
        return redraw(key)
      }).finally(function() {
        button.disabled = false
        button.textContent = label
        // Drawn the same as before: say so, or the press looks like it did nothing.
        const now = document.getElementById("feature-" + key)
        const note = now?.hasAttribute("data-familiar-waiting") && now.querySelector("[data-familiar-permission-note]")
        if (note) note.textContent = "Still waiting for permission"
      })
    })

    // The app reports what's allowed each time it comes back to the front,
    // which is when something waiting may have just switched on.
    window.addEventListener("familiar:device-synced", function() {
      settings.querySelectorAll("[data-familiar-waiting]").forEach(function(panel) {
        redraw(panel.id.replace(/^feature-/, ""))
      })
    })

    settings.addEventListener("change", function(evt) {
      const input = evt.target
      let inputs, body, savedValue
      if (input.name === "features[]") {
        inputs = [input]
        body = { feature: input.value, on: input.checked }
        savedValue = function(reply) { return reply.features.includes(input.value) }
      } else {
        const key = (input.name.match(/^preferences\[(\w+)\]/) || [])[1]
        if (!key) return

        inputs = inputsFor(input.name)
        body = { preferences: { [key]: read(inputs) } }
        savedValue = function(reply) { return reply.preferences[key] }
      }
      const before = input.name === "features[]" ? !input.checked : saved[input.name]
      inputs.forEach(function(each) { each.disabled = true })
      request(settings.dataset.familiarSettings, "PATCH", body).then(function(reply) {
        saved[input.name] = savedValue(reply)
        write(inputs, saved[input.name])
        if (input.name !== "features[]") return

        // Switched on and waiting on a permission, or switching off one that
        // was: drawn again either way, to say so or to stop saying so.
        const waitingNow = (reply.waiting_on || []).includes(input.value)
        if (waitingNow || input.closest("[data-familiar-waiting]")) return redraw(input.value)
        if (body.on && !saved[input.name]) problem(input.value, reply.refused || "Not switched on")
      }).catch(function(error) {
        write(inputs, before)
        failed(error)
      }).finally(function() {
        inputs.forEach(function(each) { each.disabled = false })
      })
    })

    // A task on the phone this page is open on runs straight away; anything
    // else goes to the phone through a push.
    $(settings).on("click", "[data-familiar-post]", function() {
      const button = this
      const task = button.dataset.familiarTask
      button.disabled = true
      const sent = task && html.classList.contains("familiar-this-device")
        ? FamiliarApp.call("runTask", { task: task }).then(function() { return { message: "Done" } })
        : request(button.dataset.familiarPost, "POST")
      sent.then(function(reply) { addFlashNotice(reply.message) }).catch(failed).finally(function() {
        button.disabled = false
      })
    })
  }

  // The Lists app's long-press menu: up to `max` lists in order, picked from
  // every list the person has. The whole order saves on each change; one made
  // while a save is out goes in the next, and only the last reply is drawn, so
  // a slow save can't undo a later pick. A save that fails puts back the last
  // order the server took.
  const listsMenu = document.querySelector("[data-lists-menu]")
  if (listsMenu) {
    const lists = JSON.parse(listsMenu.dataset.lists)
    const max = Number(listsMenu.dataset.max)
    const rows = listsMenu.querySelector("[data-hot-link-place-rows]")
    const results = listsMenu.querySelector("[data-place-results]")
    const search = listsMenu.querySelector("[data-menu-search]")
    let ids = JSON.parse(listsMenu.dataset.ids)
    let savedIds = ids
    let saving = false
    let again = false

    function listRow(list, action, text, label) {
      const row = element("div", "familiar-app-hot-link-place")
      row.dataset.id = list.id
      row.appendChild(element("span", "panel-setting-title", list.name))
      const button = element("button", "panel-icon-btn", text)
      button.type = "button"
      button.dataset[action] = ""
      button.setAttribute("aria-label", label)
      row.appendChild(button)
      return row
    }

    function drawMenu() {
      const picked = ids.map(function(id) {
        return lists.find(function(list) { return list.id === id })
      }).filter(Boolean)
      rows.replaceChildren(...picked.map(function(list) {
        const row = listRow(list, "menuRemove", "×", "Remove")
        const grip = element("span", "familiar-app-hot-link-grip", "⠿")
        grip.setAttribute("aria-hidden", "true")
        row.prepend(grip)
        return row
      }))
      rows.classList.toggle("hidden", picked.length === 0)
      listsMenu.querySelector("[data-place-count]").textContent = picked.length + " of " + max

      const query = search.value.trim().toLowerCase()
      const left = lists.filter(function(list) { return !ids.includes(list.id) })
      const found = left.filter(function(list) { return list.name.toLowerCase().includes(query) })
      results.replaceChildren(...found.map(function(list) { return listRow(list, "menuPick", "+", "Add") }))
      results.classList.toggle("hidden", found.length === 0)
      listsMenu.querySelector("[data-place-add]").classList.toggle("hidden", left.length === 0 || ids.length >= max)
    }

    function saveMenu() {
      if (saving) {
        again = true
        return
      }
      saving = true
      request(listsMenu.dataset.listsMenu, "PATCH", { list_ids: ids }).then(function(reply) {
        savedIds = reply.menu || ids
        // The phone this page is open on takes it now; any other gets a push.
        if (html.classList.contains("familiar-this-device")) FamiliarApp.call("syncSettings").catch(function() {})
        if (again) return

        ids = savedIds
        drawMenu()
      }).catch(function(error) {
        failed(error)
        if (again) return

        ids = savedIds
        drawMenu()
      }).finally(function() {
        saving = false
        if (again) {
          again = false
          saveMenu()
        }
      })
    }

    function pickMenu(next) {
      ids = next.slice(0, max)
      drawMenu()
      saveMenu()
    }

    // The native HTML5 drag is unreliable in a scrolling web view on iOS, as
    // on the hot links page.
    Sortable.create(rows, {
      animation:         150,
      handle:            ".familiar-app-hot-link-grip",
      ghostClass:        "familiar-app-hot-link-ghost",
      forceFallback:     true,
      fallbackOnBody:    false,
      fallbackTolerance: 0,
      onEnd:             function() {
        pickMenu(Array.from(rows.children, function(row) { return Number(row.dataset.id) }))
      },
    })

    listsMenu.querySelector("[data-menu-toggle]").addEventListener("click", function() {
      const open = this.getAttribute("aria-expanded") !== "true"
      this.setAttribute("aria-expanded", String(open))
      listsMenu.querySelector("[data-place-editor]").hidden = !open
    })
    search.addEventListener("input", drawMenu)
    search.addEventListener("keydown", function(evt) {
      if (evt.key === "Enter") evt.preventDefault()
    })
    $(listsMenu).on("click", "[data-menu-pick]", function() {
      pickMenu([Number(this.closest("[data-id]").dataset.id)].concat(ids))
    })
    $(listsMenu).on("click", "[data-menu-remove]", function() {
      const id = Number(this.closest("[data-id]").dataset.id)
      pickMenu(ids.filter(function(picked) { return picked !== id }))
    })
    drawMenu()
  }

  // The Lists app's Opens to: a search over every list, with the choices that
  // aren't a list always first. A pick saves at once. The field shows what's
  // saved, and goes back to it when nothing is picked or the save fails. The
  // icon count belongs to a picked list, so it shows only while one is.
  const opensTo = document.querySelector("[data-lists-opens-to]")
  if (opensTo) {
    // Enough to scroll through on a phone; typing narrows the rest.
    const shown = 30
    const fixed = JSON.parse(opensTo.dataset.fixed)
    const choices = fixed.concat(JSON.parse(opensTo.dataset.lists).map(function(list) {
      return { value: "list:" + list.id, name: list.name }
    }))
    const search = opensTo.querySelector("[data-opens-search]")
    const results = opensTo.querySelector("[data-opens-results]")
    const badgeRow = opensTo.querySelector("[data-list-badge-row]")
    let value = opensTo.dataset.value

    function nameOf(choice) {
      const found = choices.find(function(each) { return each.value === choice })
      return found ? found.name : fixed[0].name
    }

    function drawResults() {
      const query = search.value.trim().toLowerCase()
      // Untouched, the field still holds the saved name, which isn't a search.
      const searching = query !== "" && query !== nameOf(value).toLowerCase()
      const found = choices.filter(function(choice) {
        return !searching || choice.name.toLowerCase().includes(query)
      }).slice(0, shown)
      results.replaceChildren(...found.map(function(choice) {
        const row = element("button", "familiar-app-hot-link-place")
        row.type = "button"
        row.dataset.value = choice.value
        row.appendChild(element("span", "panel-setting-title", choice.name))
        if (choice.value === value) {
          row.setAttribute("aria-current", "true")
          row.appendChild(element("span", "panel-setting-sub", "✓"))
        }
        return row
      }))
      results.hidden = found.length === 0
    }

    function settle() {
      search.value = nameOf(value)
      results.hidden = true
      badgeRow.hidden = !value.startsWith("list:")
    }

    function pick(choice) {
      const before = value
      value = choice
      search.blur()
      settle()
      search.disabled = true
      request(opensTo.dataset.listsOpensTo, "PATCH", { preferences: { opens_to: choice } }).then(function(reply) {
        value = reply.preferences.opens_to
      }).catch(function(error) {
        value = before
        failed(error)
      }).finally(function() {
        search.disabled = false
        settle()
      })
    }

    search.addEventListener("focus", function() {
      search.select()
      drawResults()
    })
    search.addEventListener("input", drawResults)
    search.addEventListener("blur", settle)
    search.addEventListener("keydown", function(evt) {
      if (evt.key === "Escape") search.blur()
      if (evt.key !== "Enter") return

      evt.preventDefault()
      const first = results.querySelector("[data-value]")
      if (first && !results.hidden) pick(first.dataset.value)
    })
    // Keeps the field focused through a tap on a result, so the blur doesn't
    // close the results before the tap lands.
    results.addEventListener("mousedown", function(evt) { evt.preventDefault() })
    $(results).on("click", "[data-value]", function() { pick(this.dataset.value) })
  }

  function exchange(list, kind, text, reply) {
    const row = element("div", "panel-row")
    row.appendChild(element("div", "panel-row-title", (kind === "command" ? "Command: " : "Familiar: ") + text))
    const answer = element("div", "familiar-app-reply", reply)
    row.appendChild(answer)
    list.prepend(row)
    return answer
  }

  function send(args, list) {
    const answer = exchange(list, args.kind, (args.prefix || "") + args.text, args.inline ? "Sending…" : "Queued")
    return FamiliarApp.call("send", args).then(function(result) {
      const shown = { replied: result.reply || "Sent", sent: "Sent", opened: "Opened" }
      answer.textContent = shown[result.status] || "Queued, sends when it can"
    }).catch(function(error) {
      answer.textContent = (error && error.message) || String(error)
    })
  }

  // Commands: the console, the queue and the activity log.
  const commands = document.querySelector("[data-familiar-commands]")
  if (commands && FamiliarApp.native()) {
    const consoleForm = commands.querySelector("[data-familiar-console]")
    const exchanges = commands.querySelector("[data-familiar-exchanges]")
    const outbox = commands.querySelector("[data-familiar-outbox]")
    const activity = commands.querySelector("[data-familiar-activity]")

    consoleForm.addEventListener("submit", function(evt) {
      evt.preventDefault()
      const input = consoleForm.querySelector("[name=text]")
      const text = input.value.trim()
      if (!text) return

      input.value = ""
      send({
        kind:   consoleForm.querySelector("[name=kind]:checked").value,
        text:   text,
        inline: consoleForm.querySelector("[name=inline]").checked,
      }, exchanges)
    })

    function renderOutbox() {
      FamiliarApp.call("outbox").then(function(items) {
        outbox.innerHTML = ""
        if (items.length === 0) outbox.appendChild(element("div", "panel-empty", "Nothing waiting"))
        items.forEach(function(item) {
          const row = element("div", "panel-row")
          const head = element("div", "panel-row-head")
          head.appendChild(element("div", "panel-row-title", item.summary))
          if (item.state === "rejected") {
            const retry = element("button", "panel-row-action", "↻")
            retry.type = "button"
            retry.setAttribute("aria-label", "Retry")
            retry.addEventListener("click", function() { FamiliarApp.call("outboxRetry", { id: item.id }).catch(failed) })
            head.appendChild(retry)
          }
          const remove = element("button", "panel-row-action", "×")
          remove.type = "button"
          remove.setAttribute("aria-label", "Delete")
          remove.addEventListener("click", function() { FamiliarApp.call("outboxRemove", { id: item.id }).catch(failed) })
          head.appendChild(remove)
          row.appendChild(head)
          const detail = [when(item.pressed_at), item.source]
          if (item.attempts > 0) detail.push(item.attempts + (item.attempts === 1 ? " try" : " tries"))
          row.appendChild(element("div", "panel-row-detail", detail.join(" · ")))
          if (item.last_error) {
            row.appendChild(element("div", item.state === "rejected" ? "panel-row-error" : "panel-row-detail", item.last_error))
          }
          outbox.appendChild(row)
        })
      }).catch(failed)
    }

    function renderActivity() {
      FamiliarApp.call("activity").then(function(entries) {
        activity.innerHTML = ""
        if (entries.length === 0) activity.appendChild(element("div", "panel-empty", "Nothing yet"))
        entries.forEach(function(entry) {
          const row = element("div", "panel-row")
          row.appendChild(element("div", null, entry.text))
          row.appendChild(element("div", "panel-row-detail", when(entry.at) + " · " + entry.process))
          activity.appendChild(row)
        })
      }).catch(failed)
    }

    commands.querySelector("[data-familiar-outbox-flush]").addEventListener("click", function() {
      FamiliarApp.call("outboxFlush").catch(failed)
    })
    commands.querySelector("[data-familiar-activity-details]").addEventListener("toggle", function() {
      if (this.open) renderActivity()
    })
    commands.querySelector("[data-familiar-activity-clear]").addEventListener("click", function() {
      FamiliarApp.call("clearActivity").then(renderActivity).catch(failed)
    })
    window.addEventListener("familiar:outbox", renderOutbox)
    renderOutbox()
  }

  // The share sheet: what's being shared comes from the extension, and the
  // extension sends it once a destination is picked.
  const share = document.querySelector("[data-familiar-share]")
  if (share && FamiliarApp.native()) {
    const list = share.querySelector("[data-familiar-share-items]")

    FamiliarApp.call("shareItems").then(function(shared) {
      const has = { text: false, place: false }
      const rows = element("div", "panel-rows")
      shared.items.forEach(function(item) {
        const row = element("div", "panel-row")
        if (item.image) {
          const image = element("img", "familiar-app-shared-image")
          image.src = item.image
          row.appendChild(image)
        }
        if (item.place) {
          has.place = true
          row.appendChild(element("div", "panel-row-title", item.place.name || "A place"))
          if (item.place.address) row.appendChild(element("div", "panel-row-detail", item.place.address))
        }
        if (item.text || item.url) {
          has.text = true
          row.appendChild(element("div", null, item.url || item.text))
        }
        rows.appendChild(row)
      })
      list.appendChild(rows)
      share.querySelectorAll("[data-familiar-share-needs]").forEach(function(button) {
        button.classList.toggle("hidden", !has[button.dataset.familiarShareNeeds])
      })
    }).catch(failed)

    $(share).on("click", "[data-familiar-share-to]", function() {
      share.querySelectorAll("button").forEach(function(button) { button.disabled = true })
      FamiliarApp.call("share", {
        destination: this.dataset.familiarShareTo,
        caption:     share.querySelector("[data-familiar-share-caption]").value.trim(),
      }).catch(failed)
    })
    $(share).on("click", "[data-familiar-share-cancel]", function() {
      FamiliarApp.call("cancelShare").catch(failed)
    })
  }

  // A hot link's symbol, the only icon the app icon's menu can show, is an SF
  // Symbol. The phone draws the previews in color; a browser elsewhere shows
  // the same shapes drawn ahead of time, as masks painted in the text color.
  // The picker hands back the one picked, for a link's own icon or for what a
  // list shows instead.
  let pickSymbol = null
  let symbolNames = {}
  let paintSymbols = function() {}
  const symbolsRoot = document.querySelector("[data-hot-link-symbols]")
  if (symbolsRoot) {
    const symbols = JSON.parse(symbolsRoot.dataset.hotLinkSymbols)
    const masks = JSON.parse(symbolsRoot.dataset.hotLinkSymbolImages || "{}")
    const previews = {}

    function loadPreviews(names) {
      const missing = names.filter(function(name) { return !(name in previews) })
      if (!FamiliarApp.native() || missing.length === 0) return Promise.resolve()

      const color = getComputedStyle(symbolsRoot).getPropertyValue("--panel-text").trim()
      return FamiliarApp.call("symbols", { names: missing, color: color }).then(function(images) {
        Object.assign(previews, images)
      }).catch(failed)
    }

    function paint(root) {
      root.querySelectorAll("[data-symbol]").forEach(function(holder) {
        holder.replaceChildren()
        const src = previews[holder.dataset.symbol]
        if (!src) {
          const mask = masks[holder.dataset.symbol]
          if (!mask) return

          const shape = element("span", "panel-symbol-mask")
          shape.style.setProperty("--symbol", "url(\"" + mask + "\")")
          holder.appendChild(shape)
          return
        }

        const image = element("img")
        image.src = src
        image.alt = ""
        holder.appendChild(image)
      })
    }

    function tile(name, label) {
      const button = element("button", "panel-symbol-tile")
      button.type = "button"
      button.dataset.pick = name
      button.dataset.search = (label + " " + name).toLowerCase()
      const preview = element("span", "panel-symbol")
      preview.dataset.symbol = name
      button.appendChild(preview)
      button.appendChild(element("span", null, label))
      return button
    }

    function openPicker(onPick) {
      const modal = $(
        "<div class='modal modal-wrapper hidden' tabindex='-1'>" +
          "<div class='modal-content panel-app panel-dialog'>" +
            "<input type='search' placeholder='Search' autocomplete='off' autocapitalize='none'>" +
            "<div class='panel-symbol-grid'></div>" +
          "</div>" +
        "</div>"
      )
      const grid = modal.find(".panel-symbol-grid")[0]
      Object.entries(symbols).forEach(function([name, label]) { grid.appendChild(tile(name, label)) })
      modal.find("input").on("input", function() {
        const query = this.value.trim().toLowerCase()
        grid.querySelectorAll("[data-pick]").forEach(function(button) {
          button.classList.toggle("hidden", query !== "" && !button.dataset.search.includes(query))
        })
      })
      modal.on("click", "[data-pick]", function(evt) {
        evt.stopPropagation()
        onPick(this.dataset.pick)
        hideModal(modal)
      })
      modal.on("modal.hidden", function() { setTimeout(function() { modal.remove() }, 400) })
      $("body").append(modal)
      showModal(modal)
      modal.find("input").trigger("focus")
      loadPreviews(Object.keys(symbols)).then(function() { paint(grid) })
    }

    const shown = Array.from(document.querySelectorAll("[data-symbol]"), function(holder) { return holder.dataset.symbol })
    loadPreviews(Array.from(new Set(shown))).then(function() { paint(document) })
    pickSymbol = openPicker
    symbolNames = symbols
    paintSymbols = function(root) {
      const names = Array.from(root.querySelectorAll("[data-symbol]"), function(holder) { return holder.dataset.symbol })
      loadPreviews(names.filter(Boolean)).then(function() { paint(root) })
    }
    // A symbol picked for the link's own icon takes the square's place.
    // Stopped outright: the site's own click-outside handler on the document
    // would otherwise close the picker on the click that opened it.
    $(document).on("click", "[data-hot-link-icon-pick]", function(evt) {
      evt.stopImmediatePropagation()
      const field = this
      openPicker(function(name) {
        const input = field.parentNode.querySelector("[data-hot-link-icon]")
        input.value = name
        field.querySelector("[data-symbol]").dataset.symbol = name
        field.querySelector("[data-symbol-name]").textContent = symbols[name] || name
        paint(field)
        const stack = field.closest("[data-hot-link]").querySelector("[data-icon-stack]")
        if (stack && stack.__setIconValue) stack.__setIconValue("", { silent: true })
        input.dispatchEvent(new Event("change", { bubbles: true }))
      })
    })
  }

  // Hot links: each row shows only the fields its kind of action uses, and the
  // hidden ones are disabled so they don't send a second value.
  const hotLinks = document.querySelector("[data-hot-links]")
  if (hotLinks) {
    const labels = {
      command:    "Command",
      log:        "Event",
      familiar:   "Message",
      invocation: "Invocation",
      check_in:   "Summons ID",
      open:       "Path",
      url:        "Link",
    }

    function showFields(row) {
      const kind = row.querySelector("[data-hot-link-kind]").value
      row.querySelectorAll("[data-hot-link-for]").forEach(function(field) {
        const shown = field.dataset.hotLinkFor.split(" ").includes(kind)
        field.classList.toggle("hidden", !shown)
        field.querySelectorAll("input, select, textarea").forEach(function(input) { input.disabled = !shown })
      })
      const label = row.querySelector("[data-hot-link-label]")
      if (label) label.textContent = labels[kind] || "Value"
      hideVoiceListUnlessPicked(row)
      hideHoldWhenHeldToRun(row)
      showHoldFields(row)
    }

    // The link's own icon: an emoji, a site icon or an upload, picked in the
    // same square as a chore's, or a symbol beside it. Picking one empties
    // the other.
    function bindIcon(row) {
      const stack = row.querySelector("[data-icon-stack]")
      const bound = stack && bindIconStack(stack)
      if (bound) loadIconPool().then(function() { bound.render() })
    }

    function iconOf(row) {
      const hidden = row.querySelector("[data-icon-stack] [data-icon-hidden]")
      return hidden ? hidden.value : ""
    }

    function symbolOf(row) {
      return row.querySelector("[data-hot-link-icon]").value || (iconOf(row) ? "" : "bolt.fill")
    }

    function clearSymbol(row) {
      const field = row.querySelector("[data-hot-link-icon-pick]")
      row.querySelector("[data-hot-link-icon]").value = ""
      field.querySelector("[data-symbol]").dataset.symbol = ""
      field.querySelector("[data-symbol]").replaceChildren()
      field.querySelector("[data-symbol-name]").textContent = "Symbol"
    }

    // A voice link names a list only when that's where its words go.
    function hideVoiceListUnlessPicked(row) {
      const list = row.querySelector("[data-hot-link-voice-list]")
      if (!list || list.classList.contains("hidden")) return

      const picked = row.querySelector("[data-hot-link-voice-send]:checked")
      if (picked && picked.value === "list_toggle") return

      list.classList.add("hidden")
      list.querySelectorAll("select").forEach(function(input) { input.disabled = true })
    }

    // A link held to run on the watch has no other hold.
    function hideHoldWhenHeldToRun(row) {
      const holdToRun = row.querySelector("[data-hot-link-hold-to-run]")
      const hold = row.querySelector("[data-hot-link-hold]")
      if (!holdToRun || !hold || !holdToRun.checked || holdToRun.disabled) return

      hold.classList.add("hidden")
      hold.querySelectorAll("input, select, textarea").forEach(function(input) { input.disabled = true })
    }

    // The hold's own fields follow its kind, and stay off with the rest of it
    // when the tap is one the watch can't hold.
    function showHoldFields(row) {
      const hold = row.querySelector("[data-hot-link-hold]")
      if (!hold) return

      const kind = hold.querySelector("[data-hot-link-hold-kind]").value
      const on = !hold.classList.contains("hidden")
      hold.querySelectorAll("[data-hot-link-hold-for]").forEach(function(field) {
        const shown = on && field.dataset.hotLinkHoldFor.split(" ").includes(kind)
        field.classList.toggle("hidden", !shown)
        field.querySelectorAll("input, select, textarea").forEach(function(input) { input.disabled = !shown })
      })
      const label = hold.querySelector("[data-hot-link-hold-label]")
      if (label) label.textContent = labels[kind] || "Value"
    }

    // A list is picked by searching for it with the shared search picker. The
    // select stays, hidden, as the field that's sent, and a pick is its change.
    // A row copied from another is given a picker of its own.
    function searchLists(row) {
      row.querySelectorAll("[data-hot-link-list]").forEach(function(select) {
        const copied = select.parentNode.querySelector(".psearch")
        if (copied) copied.remove()
        select.classList.add("hidden")
        const chosen = select.selectedOptions[0]
        const picker = createSearchPicker({
          config:   {
            placeholder: "Search lists…",
            options:     Array.from(select.options).filter(function(option) { return option.value }).map(function(option) {
              return { id: option.value, title: option.text }
            }),
          },
          value:    chosen && chosen.value ? { id: chosen.value, title: chosen.text } : null,
          onChange: function(pick) {
            select.value = pick ? pick.id : ""
            select.dispatchEvent(new Event("change", { bubbles: true }))
          },
        })
        select.after(picker)
      })
    }

    hotLinks.querySelectorAll("[data-hot-link]").forEach(function(row) {
      showFields(row)
      bindIcon(row)
      searchLists(row)
    })

    // The list saves as it's edited, all of it each time since its order is
    // part of it. A row with no title is still being filled in and waits. A
    // change made while a save is out goes in the next one.
    const form = hotLinks.closest("form")
    const saved = hotLinks.querySelector("[data-hot-links-saved]")
    const blankRow = saved.querySelector("[data-hot-link-new]")
    const template = blankRow && blankRow.cloneNode(true)
    let saving = false
    let again = false

    function rowButtons() {
      const buttons = element("div", "panel-buttons")
      const duplicate = element("button", "panel-btn", "Duplicate")
      duplicate.type = "button"
      duplicate.dataset.hotLinkDuplicate = ""
      const remove = element("button", "panel-btn panel-btn-danger", "Remove")
      remove.type = "button"
      remove.dataset.hotLinkRemove = ""
      buttons.append(duplicate, remove)
      return buttons
    }

    // A saved link's row says what it is: its icon on its color, its title,
    // and what a tap does. It follows the fields as they're edited. The new
    // row keeps saying "New hot link" until it saves and gets one of these.
    function summarize(row) {
      const summary = row.querySelector("[data-hot-link-toggle]:not([data-hot-link-new-summary])")
      if (!summary) return

      const kind = row.querySelector("[data-hot-link-kind]")
      summary.querySelector("[data-hot-link-summary-title]").textContent = row.querySelector("[name$='[title]']").value
      summary.querySelector("[data-hot-link-summary-kind]").textContent = kind.options[kind.selectedIndex].text
      row.style.setProperty("--hot-link-color", row.querySelector("[data-hot-link-color]").value)
      const badge = summary.querySelector("[data-hot-link-badge]")
      const image = iconOf(row)
      if (image) {
        const own = element("span", "familiar-app-hot-link-image")
        renderIconValue(own, image)
        badge.replaceChildren(own)
      } else {
        badge.replaceChildren(row.querySelector("[data-hot-link-icon-pick] [data-symbol]").cloneNode(true))
      }
    }

    function summaryFor(row, open) {
      const summary = element("button", "familiar-app-hot-link-summary")
      summary.type = "button"
      summary.dataset.hotLinkToggle = ""
      summary.setAttribute("aria-expanded", String(open))
      const grip = element("span", "familiar-app-hot-link-grip", "⠿")
      grip.setAttribute("aria-hidden", "true")
      const badge = element("span", "familiar-app-hot-link-badge")
      badge.dataset.hotLinkBadge = ""
      const text = element("span", "panel-setting-text")
      const title = element("span", "panel-setting-title")
      title.dataset.hotLinkSummaryTitle = ""
      const kind = element("span", "panel-setting-sub")
      kind.dataset.hotLinkSummaryKind = ""
      text.append(title, kind)
      summary.append(grip, badge, text)
      row.prepend(summary)
      summarize(row)
    }

    // A new row that saved becomes a link like the rest where it stands, still
    // open, and a fresh blank one goes under it. Nothing above it moves.
    function settle(links) {
      const titled = Array.from(hotLinks.querySelectorAll("[data-hot-link]")).filter(function(row) {
        return row.querySelector("[name$='[title]']").value.trim() !== ""
      })
      titled.forEach(function(row, index) {
        if (!links[index]) return

        row.querySelector("[name$='[id]']").value = links[index].id
        if (!row.hasAttribute("data-hot-link-new")) return

        row.removeAttribute("data-hot-link-new")
        const was = row.querySelector("[data-hot-link-new-summary]")
        const open = was.getAttribute("aria-expanded") === "true"
        was.remove()
        row.querySelector("[data-hot-link-editor]").appendChild(rowButtons())
        summaryFor(row, open)
        if (template) {
          const fresh = template.cloneNode(true)
          const index = "hot_links[" + Date.now() + "]"
          fresh.querySelectorAll("[name]").forEach(function(input) {
            input.name = input.name.replace(/^hot_links\[\d+\]/, index)
          })
          saved.appendChild(fresh)
          showFields(fresh)
          bindIcon(fresh)
          searchLists(fresh)
        }
      })
    }

    // Saved inside the app, the app takes the new list straight away. The site
    // also pushes it to every phone, but iOS stops passing on silent pushes
    // after a burst of them, so a run of edits would otherwise stall. Once
    // edits pause, so a run of them is one sync. An app from before this call
    // refuses it, and waits for the push as before.
    let syncTimer
    function syncApp() {
      if (!FamiliarApp.native()) return

      clearTimeout(syncTimer)
      syncTimer = setTimeout(function() {
        FamiliarApp.call("syncSettings").catch(function() {})
      }, 1000)
    }

    function save(changed) {
      if (saving) {
        again = true
        return
      }
      saving = true
      if (changed) changed.classList.add("is-saving")
      request(form.action, "POST", new FormData(form)).then(function(reply) {
        settle(reply.hot_links || [])
        joinFolders()
        keepInstead(reply.hot_links || [])
        placed(reply.places)
        regroup()
        syncApp()
      }).catch(failed).finally(function() {
        if (changed) changed.classList.remove("is-saving")
        saving = false
        if (again) {
          again = false
          save()
        }
      })
    }

    form.addEventListener("submit", function(evt) {
      evt.preventDefault()
      save()
    })
    // A search narrows what's offered and is never saved (a picked list saves
    // through its own select), and an icon's file saves once it's cropped into
    // an upload.
    $(hotLinks).on("change", "input:not([data-place-search], [data-icon-file], .psearch-input), select, textarea", function() {
      const row = this.closest("[data-hot-link]")
      if (this.matches("[data-hot-link-kind]")) {
        showFields(row)
        drawPicker(row.querySelector("[data-hot-link-folder]"))
        regroup()
      }
      if (this.matches("[data-hot-link-hold-kind]")) showHoldFields(row)
      if (this.matches("[data-hot-link-hold-to-run], [data-hot-link-voice-send]")) showFields(row)
      summarize(row)
      save(this)
    })
    $(hotLinks).on("icon-stack-change", "[data-icon-stack]", function() {
      const row = this.closest("[data-hot-link]")
      if (iconOf(row)) clearSymbol(row)
      summarize(row)
      save(this)
    })
    $(hotLinks).on("click", "[data-hot-link-toggle]", function(evt) {
      if (dragged || evt.target.closest(".familiar-app-hot-link-grip")) return
      const count = evt.target.closest("[data-hot-link-folder-open]")
      if (count) {
        toggleFolder(this.closest("[data-hot-link]"))
        return
      }

      const open = this.getAttribute("aria-expanded") !== "true"
      this.setAttribute("aria-expanded", String(open))
      this.closest("[data-hot-link]").querySelector("[data-hot-link-editor]").hidden = !open
    })
    // A copy is the row as it stands, under a name of its own and with no id,
    // so the save gives it one the way it does a new link. A select's choice
    // and a folder's picks are copied by hand: cloning keeps neither.
    $(hotLinks).on("click", "[data-hot-link-duplicate]", function() {
      const row = this.closest("[data-hot-link]")
      const copy = row.cloneNode(true)
      const index = "hot_links[" + Date.now() + "]"
      const fields = row.querySelectorAll("select")
      copy.querySelectorAll("select").forEach(function(select, at) { select.value = fields[at].value })
      copy.querySelectorAll("[name]").forEach(function(input) {
        input.name = input.name.replace(/^hot_links\[\d+\]/, index)
      })
      copy.querySelector("[name$='[id]']").value = ""
      copy.querySelector("[data-folder-inputs]").replaceChildren()
      copy.dataset.hotLinkCopyOf = linkId(row)
      copy.classList.remove("is-saving")
      row.querySelector("[data-hot-link-toggle]").setAttribute("aria-expanded", "false")
      row.querySelector("[data-hot-link-editor]").hidden = true
      copy.querySelector("[data-hot-link-toggle]").setAttribute("aria-expanded", "true")
      copy.querySelector("[data-hot-link-editor]").hidden = false
      const after = childrenOf(row) || row
      after.after(copy)
      showFields(copy)
      drawPicker(copy.querySelector("[data-hot-link-folder]"))
      bindIcon(copy)
      searchLists(copy)
      copy.querySelector("[name$='[title]']").focus()
      save(copy)
    })

    // Once a copy has its id, it joins each folder its original is in, right
    // after it, where the folder has room.
    function joinFolders() {
      saved.querySelectorAll("[data-hot-link-copy-of]").forEach(function(copy) {
        const id = linkId(copy)
        if (!id) return

        const original = copy.dataset.hotLinkCopyOf
        delete copy.dataset.hotLinkCopyOf
        saved.querySelectorAll("[data-hot-link-folder]").forEach(function(picker) {
          const ids = pickedIds(picker)
          const at = ids.indexOf(original)
          if (at < 0 || ids.length >= parseInt(picker.dataset.max, 10)) return

          ids.splice(at + 1, 0, id)
          pick(picker, ids)
        })
      })
    }

    $(hotLinks).on("click", "[data-hot-link-remove]", function() {
      // A removed folder's links go back to the list where it was.
      this.closest("[data-hot-link]").remove()
      regroup()
      save()
    })

    // The list's own order is dragged by each row's grip, the same as a place's,
    // and so is each open folder's, as one list: a link dragged into an open
    // folder joins it there, and one dragged out leaves it. Dropped on a
    // folder's own row, a link joins the end of that folder. The new link stays
    // last, and the tap that ends a drag doesn't open a row.
    let dragged = false
    let dropOn = null
    let joinable = null

    function folderPicker(row) {
      if (!row || row.querySelector("[data-hot-link-kind]").value !== "folder") return null
      return row.querySelector("[data-hot-link-folder]")
    }

    // Which links each folder can hold, read once when a drag starts rather
    // than on every move.
    function canJoin(picker, item) {
      const id = linkId(item)
      if (!picker || !id) return false
      if (!joinable.has(picker)) {
        joinable.set(picker, new Set(pickable(picker).map(function(link) { return link.id })))
      }
      return joinable.get(picker).has(id)
    }

    function folderOfBox(container) {
      const id = container.dataset.hotLinkChildren
      return id ? folderPicker(rowFor(id)) : null
    }

    function markDrop(row) {
      if (dropOn === row) return
      if (dropOn) dropOn.classList.remove("is-drop-target")
      dropOn = row
      if (dropOn) dropOn.classList.add("is-drop-target")
    }

    // The middle of a folder's row is dropping into it; its edges still move
    // the link above or below it.
    function overMiddle(row, y) {
      const rect = row.getBoundingClientRect()
      return y > rect.top + rect.height / 4 && y < rect.bottom - rect.height / 4
    }

    function pointerY(evt) {
      const point = (evt.touches && evt.touches[0]) || evt
      return point.clientY
    }

    function leaveDrop(evt) {
      if (dropOn && !overMiddle(dropOn, pointerY(evt))) markDrop(null)
    }

    function moved(evt) {
      const related = evt.related
      if (related.hasAttribute("data-hot-link-new")) return false

      // A folder's row moves aside only once the link is dragged past its far
      // edge, so its middle can be reached from the row next to it.
      const into = folderPicker(related)
      if (into && canJoin(into, evt.dragged)) {
        const y = pointerY(evt.originalEvent)
        const rect = related.getBoundingClientRect()
        const edge = rect.height / 4
        const past = evt.willInsertAfter ? y > rect.bottom - edge : y < rect.top + edge
        if (!past) {
          markDrop(overMiddle(related, y) ? related : null)
          return false
        }
      }
      markDrop(null)
      if (evt.to === evt.from || evt.to === saved) return true

      return canJoin(folderOfBox(evt.to), evt.dragged)
    }

    function shownIn(box) {
      return Array.from(box.children).filter(function(node) {
        return node.matches("[data-hot-link]")
      }).map(linkId)
    }

    // A folder's links in the order its open list shows them. One it holds but
    // shows under another folder keeps its place among them.
    function reordered(picker, box) {
      const shown = shownIn(box)
      let next = 0
      const ordered = pickedIds(picker).map(function(id) {
        return shown.includes(id) ? shown[next++] : id
      })
      return ordered.concat(shown.slice(next))
    }

    function dropped(evt) {
      setTimeout(function() { dragged = false }, 0)
      document.removeEventListener("pointermove", leaveDrop)
      document.removeEventListener("touchmove", leaveDrop)
      const id = linkId(evt.item)
      const from = folderOfBox(evt.from)
      const target = dropOn
      markDrop(null)

      if (target) {
        const into = folderPicker(target)
        if (from && from !== into) fill(from, pickedIds(from).filter(function(held) { return held !== id }))
        if (into !== from || !pickedIds(into).includes(id)) {
          fill(into, pickedIds(into).filter(function(held) { return held !== id }).concat(id))
        }
        regroup()
        save()
        return
      }

      const to = folderOfBox(evt.to)
      if (from && from !== to) fill(from, pickedIds(from).filter(function(held) { return held !== id }))
      if (to) fill(to, reordered(to, evt.to))
      regroup()
      if (evt.from !== evt.to || evt.oldIndex !== evt.newIndex) save()
    }

    function sortLibrary(list) {
      Sortable.create(list, {
        group:             "hot-link-library",
        animation:         150,
        handle:            ".familiar-app-hot-link-grip",
        draggable:         "[data-hot-link]:not([data-hot-link-new])",
        ghostClass:        "familiar-app-hot-link-ghost",
        forceFallback:     true,
        fallbackOnBody:    false,
        fallbackTolerance: 0,
        onStart:           function(evt) {
          dragged = true
          joinable = new Map()
          const box = childrenOf(evt.item)
          if (box) box.hidden = true
          document.addEventListener("pointermove", leaveDrop)
          document.addEventListener("touchmove", leaveDrop, { passive: true })
        },
        onMove:            moved,
        onEnd:             dropped,
      })
    }
    sortLibrary(saved)

    // Which links each place shows, and each folder opens, in its own order,
    // picked from the library. Each row is drawn from the library's own row, so
    // a rename or a new icon shows here once it's saved. A place saves on its
    // own; a folder's picks are inputs in its link's row and save with the list.
    function pickers() {
      return Array.from(form.querySelectorAll("[data-hot-link-place], [data-hot-link-folder]"))
    }

    function isFolder(picker) {
      return picker.hasAttribute("data-hot-link-folder")
    }

    function libraryLinks() {
      return Array.from(saved.querySelectorAll("[data-hot-link]"), function(row) {
        return {
          id:      row.querySelector("[name$='[id]']").value,
          title:   row.querySelector("[name$='[title]']").value,
          kind:    row.querySelector("[data-hot-link-kind]").value,
          symbol:  symbolOf(row),
          instead: JSON.parse(row.dataset.instead || "{}"),
          row:     row,
        }
      }).filter(function(link) { return link.id })
    }

    // A place offers every link, and marks the ones it can't show or run as
    // they are. A folder opens on the watch, so it offers what runs there, and
    // never itself.
    function pickable(picker) {
      if (!isFolder(picker)) return libraryLinks()

      const kinds = picker.dataset.kinds.split(" ")
      const own = picker.closest("[data-hot-link]")
      return libraryLinks().filter(function(link) {
        const swap = (link.instead.watch || {}).action
        return (kinds.includes(link.kind) || (swap && kinds.includes(swap.kind))) && link.row !== own
      })
    }

    function pickedIds(picker) {
      if (!isFolder(picker)) return JSON.parse(picker.dataset.ids)

      return Array.from(picker.querySelectorAll("[data-folder-inputs] input"), function(input) {
        return input.value
      })
    }

    // A list that shows a symbol in place of the link's own icon draws that.
    function linkRow(link, picker) {
      const row = element("div", "familiar-app-hot-link-place")
      row.dataset.id = link.id
      row.style.setProperty("--hot-link-color", link.row.style.getPropertyValue("--hot-link-color"))
      const badge = link.row.querySelector(".familiar-app-hot-link-badge")
      if (badge) row.appendChild(badge.cloneNode(true))
      const symbol = picker && needs(picker, link).includes("icon") && swapFor(picker, link).icon
      if (badge && symbol) {
        const shape = element("span", "panel-symbol")
        shape.dataset.symbol = symbol
        row.querySelector(".familiar-app-hot-link-badge").replaceChildren(shape)
      }
      row.appendChild(element("span", "panel-setting-title", link.title))
      if (link.kind === "folder") row.appendChild(element("span", "familiar-app-hot-link-folder-mark", "Folder"))
      return row
    }

    // What a list can't do with a link as it is: show its icon, where only
    // symbols draw, or run its kind. Each is something the list picks a
    // stand-in for, kept on the link under the list's own name.
    function needs(picker, link) {
      const out = []
      if (picker.hasAttribute("data-symbols-only") && !link.symbol) out.push("icon")
      if (!picker.dataset.kinds.split(" ").includes(link.kind)) out.push("action")
      return out
    }

    function swapFor(picker, link) {
      return link.instead[picker.dataset.hotLinkPlace] || {}
    }

    function waiting(picker, link) {
      const swap = swapFor(picker, link)
      return needs(picker, link).some(function(need) { return !swap[need] })
    }

    function keepInstead(links) {
      const byId = Object.fromEntries(links.map(function(link) { return [link.id, link] }))
      saved.querySelectorAll("[data-hot-link]").forEach(function(row) {
        const link = byId[row.querySelector("[name$='[id]']").value]
        if (link) row.dataset.instead = JSON.stringify(link.instead || {})
      })
    }

    const cant = {
      open:     "open a page",
      url:      "open a link",
      check_in: "open a check-in",
      folder:   "open a folder",
      voice:    "record a voice link",
    }
    const insteadKinds = JSON.parse(hotLinks.dataset.insteadKinds || "{}")

    // Under the link in the list: what the list can't do with it, and what it
    // does there instead. A stand-in saves once it's whole, so picking a kind
    // waits for what it runs.
    function insteadEditor(picker, link) {
      const box = element("div", "familiar-app-hot-link-instead")
      const swap = swapFor(picker, link)
      const name = picker.dataset.placeName
      needs(picker, link).forEach(function(need) {
        if (need === "icon") {
          box.appendChild(element("div", "familiar-app-hot-link-instead-why", name + " shows symbols only."))
          const button = element("button", "panel-btn panel-symbol-field")
          button.type = "button"
          const shape = element("span", "panel-symbol")
          shape.dataset.symbol = swap.icon || ""
          button.append(shape, element("span", null, swap.icon ? (symbolNames[swap.icon] || swap.icon) : "Pick a symbol"))
          button.addEventListener("click", function(evt) {
            evt.stopPropagation()
            if (pickSymbol) pickSymbol(function(symbol) { sendInstead(picker, link, Object.assign({}, swap, { icon: symbol })) })
          })
          box.appendChild(labelled("Show instead", button))
          return
        }

        box.appendChild(element("div", "familiar-app-hot-link-instead-why", name + " can't " + (cant[link.kind] || "run this") + "."))
        const action = swap.action || {}
        const select = element("select")
        select.appendChild(new Option("Nothing", ""))
        const runs = picker.dataset.kinds.split(" ")
        Object.entries(insteadKinds).forEach(function([kind, text]) {
          if (runs.includes(kind)) select.appendChild(new Option(text, kind))
        })
        select.value = action.kind || ""
        const holder = element("div")
        const send = function(value) {
          const kind = select.value
          const next = Object.assign({}, swap)
          delete next.action
          if (kind) next.action = kind === "prompt" ? { kind: kind, placeholder: value } : { kind: kind, value: value }
          sendInstead(picker, link, next)
        }
        const drawValue = function() {
          holder.replaceChildren()
          const kind = select.value
          if (!kind) return

          const kept = action.kind === kind ? (kind === "prompt" ? action.placeholder : action.value) || "" : ""
          const shared = template && template.querySelector("[data-hot-link-for='" + kind + "'] select")
          const input = shared ? shared.cloneNode(true) : element("input")
          input.removeAttribute("name")
          input.disabled = false
          if (!shared) input.type = "text"
          input.value = kept
          input.addEventListener("change", function() { if (input.value.trim()) send(input.value.trim()) })
          holder.appendChild(labelled(kind === "prompt" ? "Question" : (labels[kind] || insteadKinds[kind]), input))
        }
        select.addEventListener("change", function() {
          drawValue()
          if (!select.value) send()
        })
        drawValue()
        box.appendChild(labelled("Instead", select))
        box.appendChild(holder)
      })
      return box
    }

    function labelled(text, control) {
      const wrap = element("div")
      wrap.appendChild(element("div", "panel-setting-label", text))
      wrap.appendChild(control)
      return wrap
    }

    function sendInstead(picker, link, swap) {
      const body = { id: link.id, place: picker.dataset.hotLinkPlace, instead: swap }
      request(hotLinks.dataset.hotLinkInsteadUrl, "PATCH", body).then(function(reply) {
        keepInstead(reply.hot_links || [])
        drawPicker(picker)
        syncApp()
      }).catch(failed)
    }

    function placeButton(data, text, label) {
      const button = element("button", "panel-icon-btn", text)
      button.type = "button"
      button.dataset[data] = ""
      button.setAttribute("aria-label", label)
      return button
    }

    function shownIds(picker) {
      return Array.from(picker.querySelectorAll("[data-hot-link-place-rows] > [data-id]"), function(row) {
        return row.dataset.id
      })
    }

    function drawPicker(picker) {
      const byId = Object.fromEntries(pickable(picker).map(function(link) { return [link.id, link] }))
      const ids = pickedIds(picker).filter(function(id) { return byId[id] })
      const rows = picker.querySelector("[data-hot-link-place-rows]")
      const place = !isFolder(picker)
      rows.replaceChildren(...ids.map(function(id) {
        const link = byId[id]
        const row = linkRow(link, place && picker)
        const grip = element("span", "familiar-app-hot-link-grip", "⠿")
        grip.setAttribute("aria-hidden", "true")
        row.prepend(grip)
        if (place && needs(picker, link).length) {
          row.classList.add("has-instead")
          if (waiting(picker, link)) row.appendChild(element("span", "familiar-app-hot-link-alert", "!"))
        }
        row.appendChild(placeButton("placeRemove", "×", "Remove"))
        if (place && picker.openId === id && needs(picker, link).length) row.appendChild(insteadEditor(picker, link))
        return row
      }))
      paintSymbols(rows)
      rows.classList.toggle("hidden", ids.length === 0)
      const count = picker.querySelector("[data-place-count]")
      if (count) count.textContent = ids.length + " of " + picker.dataset.max
      picker.classList.toggle("is-waiting", place && ids.some(function(id) { return waiting(picker, byId[id]) }))
      drawResults(picker)
      sortable(picker)
    }

    // The library's links not picked yet, narrowed by the search. One added
    // goes at the top, to be dragged from there.
    function drawResults(picker) {
      const ids = shownIds(picker)
      const query = picker.querySelector("[data-place-search]").value.trim().toLowerCase()
      const left = pickable(picker).filter(function(link) { return !ids.includes(link.id) })
      const found = left.filter(function(link) { return link.title.toLowerCase().includes(query) })
      const results = picker.querySelector("[data-place-results]")
      results.replaceChildren(...found.map(function(link) {
        const row = linkRow(link)
        row.appendChild(placeButton("placeAddLink", "+", "Add"))
        return row
      }))
      results.classList.toggle("hidden", found.length === 0)
      picker.querySelector("[data-place-add]").classList.toggle(
        "hidden",
        left.length === 0 || ids.length >= Number(picker.dataset.max),
      )
    }

    // A place with a save out keeps what's on screen; its own reply settles it.
    function placed(chosen) {
      pickers().forEach(function(picker) {
        if (picker.saving) return
        const key = picker.dataset.hotLinkPlace
        if (key && chosen && chosen[key]) picker.dataset.ids = JSON.stringify(chosen[key])
        drawPicker(picker)
      })
    }

    function pick(picker, ids) {
      if (!isFolder(picker)) return savePlace(picker, ids)

      fill(picker, ids)
      regroup()
      save(picker)
    }

    // A folder's picks are inputs in its link's row, saved with the list.
    function fill(picker, ids) {
      const name = picker.closest("[data-hot-link]").querySelector("[name$='[id]']").name
      picker.querySelector("[data-folder-inputs]").replaceChildren(...ids.map(function(id) {
        const input = element("input")
        input.type = "hidden"
        input.name = name.replace(/\[id\]$/, "[action][links][]")
        input.value = id
        return input
      }))
      drawPicker(picker)
    }

    // The whole order each time. A change made while a save is out goes in the
    // next one, and only the last reply is drawn, so a slow one can't undo a
    // later change.
    function savePlace(place, ids) {
      place.dataset.ids = JSON.stringify(ids)
      drawPicker(place)
      sendPlace(place)
    }

    function sendPlace(place) {
      if (place.saving) {
        place.again = true
        return
      }
      place.saving = true
      place.classList.add("is-saving")
      const key = place.dataset.hotLinkPlace
      const body = { place: key, ids: JSON.parse(place.dataset.ids) }
      request(hotLinks.dataset.hotLinkPlacesUrl, "PATCH", body).then(function(reply) {
        syncApp()
        if (place.again || !reply.places) return

        place.dataset.ids = JSON.stringify(reply.places[key])
        drawPicker(place)
      }).catch(failed).finally(function() {
        place.saving = false
        place.classList.remove("is-saving")
        if (place.again) {
          place.again = false
          sendPlace(place)
        }
      })
    }

    // Matches the timers hearth: the native HTML5 drag is unreliable in a
    // scrolling web view on iOS. The dragged copy stays in its list, inside the
    // page's styles. A folder in a new row gets its own once drawn.
    function sortable(picker) {
      if (picker.sorting) return

      picker.sorting = true
      Sortable.create(picker.querySelector("[data-hot-link-place-rows]"), {
        animation:         150,
        handle:            ".familiar-app-hot-link-grip",
        ghostClass:        "familiar-app-hot-link-ghost",
        forceFallback:     true,
        fallbackOnBody:    false,
        fallbackTolerance: 0,
        onEnd:             function() { pick(picker, shownIds(picker)) },
      })
    }
    placed()

    // In the library a folder's links sit under it, out of the way until its
    // count is tapped, so a folder of drinks is one row. A link in several
    // folders sits under the first of them in the list, and a folder never
    // under one it holds. Only a row out of place moves, so a field being typed
    // in keeps its focus. Saved in the order shown, each folder's links after it.
    const openFolders = new Set()

    function linkId(row) {
      return row.querySelector("[name$='[id]']").value
    }

    function rowFor(id) {
      return Array.from(saved.querySelectorAll("[data-hot-link]")).find(function(row) { return linkId(row) === id })
    }

    function childrenOf(row) {
      const id = linkId(row)
      return id ? saved.querySelector("[data-hot-link-children='" + id + "']") : null
    }

    function regroup() {
      const rows = Array.from(saved.querySelectorAll("[data-hot-link]")).filter(function(row) {
        return linkId(row)
      })
      const byId = Object.fromEntries(rows.map(function(row) { return [linkId(row), row] }))
      const parent = {}
      const holds = {}
      const above = function(folder, id) {
        for (let up = folder; up; up = parent[up]) if (up === id) return true
        return false
      }
      rows.forEach(function(row) {
        const picker = row.querySelector("[data-hot-link-folder]")
        if (!picker || row.querySelector("[data-hot-link-kind]").value !== "folder") return

        const folder = linkId(row)
        const runs = new Set(pickable(picker).map(function(link) { return link.id }))
        holds[folder] = pickedIds(picker).filter(function(id) {
          if (!runs.has(id) || !byId[id] || id in parent || above(folder, id)) return false

          parent[id] = folder
          return true
        })
      })

      const boxes = {}
      const order = []
      function lay(row) {
        const id = linkId(row)
        const held = holds[id] || []
        const nodes = [row]
        drawCount(row, held.length)
        if (held.length === 0) return nodes

        const box = childrenOf(row) || element("div", "familiar-app-hot-link-children")
        box.dataset.hotLinkChildren = id
        box.hidden = !openFolders.has(id)
        boxes[id] = box
        order.push([box, held.flatMap(function(child) { return lay(byId[child]) })])
        return nodes.concat(box)
      }
      const top = rows.filter(function(row) { return !(linkId(row) in parent) }).flatMap(lay)
      const fresh = saved.querySelector("[data-hot-link-new]")
      if (fresh) top.push(fresh)

      // Innermost first (each folder's links are laid before it is), so a link
      // moving into a folder has left the list above before the rows around it
      // are checked.
      order.forEach(function([box, nodes]) { arrange(box, nodes) })
      arrange(saved, top)
      saved.querySelectorAll("[data-hot-link-children]").forEach(function(box) {
        if (boxes[box.dataset.hotLinkChildren] !== box) box.remove()
      })
      Object.values(boxes).forEach(sortFolder)
    }

    function arrange(container, nodes) {
      nodes.forEach(function(node, index) {
        if (container.children[index] !== node) container.insertBefore(node, container.children[index] || null)
      })
    }

    // How many links a folder holds, on its row, tapped to show them.
    function drawCount(row, size) {
      const summary = row.querySelector("[data-hot-link-toggle]")
      let count = summary && summary.querySelector("[data-hot-link-folder-open]")
      if (size === 0 || !summary) {
        if (count) count.remove()
        return
      }
      if (!count) {
        count = element("span", "familiar-app-hot-link-count")
        count.dataset.hotLinkFolderOpen = ""
        summary.querySelector(".panel-setting-text").after(count)
      }
      count.textContent = String(size)
      count.setAttribute("aria-expanded", String(openFolders.has(linkId(row))))
      count.setAttribute("aria-label", (openFolders.has(linkId(row)) ? "Hide " : "Show ") + "the " + size + " in this folder")
    }

    function toggleFolder(row) {
      const id = linkId(row)
      if (openFolders.has(id)) openFolders.delete(id)
      else openFolders.add(id)
      regroup()
    }

    // A folder's open list drags with the library's (`sortLibrary`).
    function sortFolder(box) {
      if (box.sorting) return

      box.sorting = true
      sortLibrary(box)
    }
    regroup()

    function pickerOf(node) {
      return node.closest("[data-hot-link-place], [data-hot-link-folder]")
    }

    $(form).on("click", "[data-place-toggle]", function() {
      const open = this.getAttribute("aria-expanded") !== "true"
      this.setAttribute("aria-expanded", String(open))
      this.closest("[data-hot-link-place]").querySelector("[data-place-editor]").hidden = !open
    })
    $(form).on("input", "[data-place-search]", function() {
      drawResults(pickerOf(this))
    })
    // Enter in the search would submit the library's form.
    $(form).on("keydown", "[data-place-search]", function(evt) {
      if (evt.key === "Enter") evt.preventDefault()
    })
    // A link the list can't take as it is opens under itself to say what it
    // does there instead.
    $(form).on("click", ".familiar-app-hot-link-place.has-instead", function(evt) {
      if (evt.target.closest(".familiar-app-hot-link-instead, .familiar-app-hot-link-grip, [data-place-remove]")) return

      const picker = pickerOf(this)
      picker.openId = picker.openId === this.dataset.id ? null : this.dataset.id
      drawPicker(picker)
    })
    $(form).on("click", "[data-place-add-link]", function() {
      const picker = pickerOf(this)
      pick(picker, [this.closest("[data-id]").dataset.id].concat(shownIds(picker)))
    })
    $(form).on("click", "[data-place-remove]", function() {
      const picker = pickerOf(this)
      const id = this.closest("[data-id]").dataset.id
      pick(picker, shownIds(picker).filter(function(shown) { return shown !== id }))
    })

    // Hot link pages are places with names. A name saves when it's left or
    // Enter is pressed; a new page is drawn by the site and opens above the
    // New page row, ready to pick its links.
    const newPage = form.querySelector("[data-page-new]")

    function pageUrl(page) {
      return newPage.dataset.url + "/" + encodeURIComponent(page.dataset.hotLinkPlace)
    }

    function typedName(input) {
      return input.value.replace(/\s+/g, " ").trim()
    }

    function createPage(input) {
      const name = typedName(input)
      if (!name || newPage.saving) return

      newPage.saving = true
      request(newPage.dataset.url, "POST", { name: name }).then(function(reply) {
        const holder = document.createElement("div")
        holder.innerHTML = reply.html
        const page = holder.querySelector("[data-hot-link-page]")
        newPage.before(page)
        input.value = ""
        newPage.querySelector("[data-page-new-editor]").hidden = true
        newPage.querySelector("[data-page-new-toggle]").setAttribute("aria-expanded", "false")
        page.querySelector("[data-place-toggle]").setAttribute("aria-expanded", "true")
        page.querySelector("[data-place-editor]").hidden = false
        drawPicker(page)
      }).catch(failed).finally(function() {
        newPage.saving = false
      })
    }

    // A refused name goes back to the one saved.
    function renamePage(page, input) {
      const title = page.querySelector("[data-page-title]")
      const name = typedName(input)
      if (!name || name === title.textContent) {
        input.value = title.textContent
        return
      }
      request(pageUrl(page), "PATCH", { name: name }).then(function(reply) {
        title.textContent = reply.page.name
        input.value = reply.page.name
        page.querySelector("[data-page-open]").href = reply.path
      }).catch(function(error) {
        input.value = title.textContent
        failed(error)
      })
    }

    $(form).on("click", "[data-page-new-toggle]", function() {
      const open = this.getAttribute("aria-expanded") !== "true"
      this.setAttribute("aria-expanded", String(open))
      const editor = newPage.querySelector("[data-page-new-editor]")
      editor.hidden = !open
      if (open) editor.querySelector("[data-page-name]").focus()
    })
    // Enter would submit the library's form.
    $(form).on("keydown", "[data-page-name]", function(evt) {
      if (evt.key !== "Enter") return

      evt.preventDefault()
      this.blur()
    })
    $(form).on("change", "[data-page-name]", function() {
      const page = this.closest("[data-hot-link-page]")
      if (page) renamePage(page, this)
      else createPage(this)
    })
    $(form).on("click", "[data-page-remove]", function() {
      const page = this.closest("[data-hot-link-page]")
      request(pageUrl(page), "DELETE").then(function() {
        page.remove()
      }).catch(failed)
    })
  }

  // The Briefing page: the prompt saves when it's left, and a spell picked
  // goes in where the cursor was. A refusal keeps what was typed and says why.
  const briefing = document.querySelector("[data-briefing-settings]")
  if (briefing) {
    const prompt = briefing.querySelector("[data-briefing-prompt]")
    const spellPick = briefing.querySelector("[data-briefing-spell]")
    let savedPrompt = prompt.value

    function saveBriefing() {
      if (prompt.value === savedPrompt) return

      prompt.disabled = true
      request(briefing.dataset.url, "PATCH", { prompt: prompt.value }).then(function(reply) {
        savedPrompt = reply.prompt
        prompt.value = reply.prompt
      }).catch(failed).finally(function() {
        prompt.disabled = false
      })
    }

    prompt.addEventListener("blur", saveBriefing)

    // Picking a name from the list fills the field with it exactly, which is
    // when its marker goes in.
    if (spellPick) {
      let at = prompt.value.length
      prompt.addEventListener("blur", function() { at = prompt.selectionEnd })
      spellPick.addEventListener("input", function() {
        const option = Array.from(spellPick.list.options).find(function(each) { return each.value === spellPick.value })
        if (!option) return

        const marker = "[arcana:" + option.dataset.id + "]"
        prompt.value = prompt.value.slice(0, at) + marker + prompt.value.slice(at)
        at += marker.length
        spellPick.value = ""
        saveBriefing()
      })
    }
  }
})

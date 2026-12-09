// The ⓘ beside a panel setting: a tap shows its note, and a tap anywhere else
// closes it. Inside a <label>, a tap on the note would flip the label's switch,
// so that tap goes no further.

function closeAll(except = null) {
  document.querySelectorAll("[data-panel-info][aria-expanded=true]").forEach(function(open) {
    if (open === except) return

    open.setAttribute("aria-expanded", "false")
    open.nextElementSibling.hidden = true
  })
}

// Closing goes on the press rather than the click: in the app's web view, a
// tap on plain text or empty space sends no click at all.
document.addEventListener("pointerdown", function(evt) {
  if (evt.target.closest(".panel-info-tip, [data-panel-info]")) return

  closeAll()
})

document.addEventListener("click", function(evt) {
  if (evt.target.closest(".panel-info-tip")) {
    evt.preventDefault()
    return
  }

  // The ⓘ comes before the switch in its label, so the browser hands a tap on
  // the label's words to the ⓘ. It's meant for the switch.
  const label = evt.target.closest("label")
  const interactive = evt.target.closest("input, select, textarea, button, a")
  if (label && !interactive && label.control?.matches("[data-panel-info]")) {
    evt.preventDefault()
    closeAll()
    const input = label.querySelector("input:not([type=hidden]), select, textarea")
    if (input && !input.disabled) input.click()
    return
  }

  const button = evt.target.closest("[data-panel-info]")
  closeAll(button)
  if (!button) return

  evt.preventDefault()
  const showing = button.getAttribute("aria-expanded") === "true"
  button.setAttribute("aria-expanded", String(!showing))
  button.nextElementSibling.hidden = showing
})

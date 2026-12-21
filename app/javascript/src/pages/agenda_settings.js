// Agenda's settings pages: a calendar's name and color, and the account's
// email and appearance. Each saves as it changes, greyed out until the server answers, and a
// refused change goes back to what was saved. Inside the app, signing out or
// deleting the account signs the app out, which takes it back to its login.
// Blank is "Match device".
function showTheme(choice) {
  const dark = choice === "" ? window.matchMedia("(prefers-color-scheme: dark)").matches : choice === "true"
  document.documentElement.classList.toggle("dark-mode", dark)
}

$(document).ready(function() {
  if (document.querySelector("[data-agenda-account-deleted]")) {
    if (FamiliarApp.native()) FamiliarApp.call("signOut")
    return
  }

  document.querySelector("[data-agenda-sign-out]")?.addEventListener("submit", function(evt) {
    if (!FamiliarApp.native()) return

    evt.preventDefault()
    FamiliarApp.call("signOut")
  })

  const page = document.querySelector("[data-agenda-settings]")
  if (!page) return

  const title = page.querySelector("[data-agenda-settings-title]")
  page.querySelectorAll("[data-agenda-setting]").forEach(function(input) {
    const [, model, field] = input.name.match(/^(\w+)\[(\w+)\]$/)
    let saved = input.value

    input.addEventListener("change", function() {
      const value = input.value.trim()
      if (value === "" && input.required) {
        input.value = saved
        return
      }

      input.disabled = true
      FamiliarApp.request(page.dataset.agendaSettings, "PATCH", { [model]: { [field]: value } }).then(function(reply) {
        saved = reply[field] ?? value
        input.value = saved
        if (field === "name" && title) title.textContent = saved
        if (field === "dark_mode") showTheme(saved)
      }).catch(function(error) {
        input.value = saved
        addFlashAlert(error.message)
      }).finally(function() {
        input.disabled = false
      })
    })
  })
})

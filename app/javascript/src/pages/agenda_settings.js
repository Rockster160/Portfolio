import { onAgendaScreen } from "../agenda/screens"
import { bindReminderField } from "../agenda/reminder_field"

// Agenda's settings pages: a calendar's name and color, and the account's
// email and appearance. Each saves as it changes, greyed out until the server answers, and a
// refused change goes back to what was saved. Inside the app, signing out or
// deleting the account signs the app out, which takes it back to its login.
// Blank is "Match device".
// Following the device keeps following it from here on, as layouts/_device_theme does on a page
// that loads that way; a picked theme stops.
const deviceDark = window.matchMedia("(prefers-color-scheme: dark)")
let themeChoice = null

deviceDark.addEventListener("change", function() {
  if (themeChoice === "") document.documentElement.classList.toggle("dark-mode", deviceDark.matches)
})

function showTheme(choice) {
  themeChoice = choice
  const root = document.documentElement
  root.toggleAttribute("data-follows-device", choice === "")
  root.classList.toggle("dark-mode", choice === "" ? deviceDark.matches : choice === "true")
}

$(document).ready(function() {
  if (document.querySelector("[data-agenda-account-deleted]") && FamiliarApp.native()) FamiliarApp.call("signOut")
})

onAgendaScreen("[data-agenda-sign-out]", function(form) {
  form.addEventListener("submit", function(evt) {
    if (!FamiliarApp.native()) return

    evt.preventDefault()
    FamiliarApp.call("signOut")
  })
})

// Through the calendar's own queue, so it's there with no connection and events show it at once.
onAgendaScreen("[data-agenda-default-reminder]", function(el) {
  const store = window.AgendaStore
  const queue = window.AgendaMutationQueue
  const drawn = el.dataset.minutes
  const field = bindReminderField(el, {
    onChange: function(minutes) {
      store.setPreferences({ ...store.getPreferences(), default_reminder_minutes: minutes })
      queue.enqueue({
        kind:      "preferences",
        url:       "/agenda_preference",
        method:    "PATCH",
        target_id: "preferences",
        dedup_key: "preferences:reminder",
        body:      { agenda_preference: { default_reminder_minutes: minutes } },
      })
      queue.flush()
    },
  })
  const kept = queue.hasPendingFor("preferences") ? store.getPreferences()?.default_reminder_minutes : undefined
  const minutes = kept === undefined ? JSON.parse(drawn) : kept
  field.set({ minutes: minutes, own: true })
})

onAgendaScreen("[data-agenda-settings]", function(page) {
  const title = page.querySelector("[data-agenda-settings-title]")
  page.querySelectorAll("[data-agenda-setting]").forEach(function(input) {
    const [, model, field] = input.name.match(/^(\w+)\[(\w+)\]$/)
    // A switch saves whether it's on; everything else saves its text.
    const switched = input.type === "checkbox"
    const read = function() { return switched ? input.checked : input.value.trim() }
    const show = function(value) {
      if (switched) input.checked = !!value
      else input.value = value
    }
    let saved = read()

    input.addEventListener("change", function() {
      const value = read()
      if (value === "" && input.required) {
        show(saved)
        return
      }

      input.disabled = true
      FamiliarApp.request(page.dataset.agendaSettings, "PATCH", { [model]: { [field]: value } }).then(function(reply) {
        saved = reply[field] ?? value
        show(saved)
        if (field === "name" && title) title.textContent = saved
        if (field === "dark_mode") showTheme(saved)
      }).catch(function(error) {
        show(saved)
        addFlashAlert(error.message)
      }).finally(function() {
        input.disabled = false
      })
    })
  })
})

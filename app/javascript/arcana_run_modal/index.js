// Wires the sigil spells' Cast buttons on standalone pages (lists, whisper,
// invoke). Opens the shared modal for collecting args, then POSTs to the
// spell's cast endpoint.

import promptForArgs from "../arcana/run_args_modal.js"
import { element } from "../arcana/form_helpers.js"

function csrfToken() {
  return document.querySelector("meta[name=csrf-token]")?.content || ""
}

function buildFormBody(data) {
  const body = new URLSearchParams()
  body.append("authenticity_token", csrfToken())
  const walk = (prefix, value) => {
    if (Array.isArray(value)) {
      value.forEach((v) => walk(`${prefix}[]`, v))
    } else if (value !== null && typeof value === "object") {
      Object.entries(value).forEach(([k, v]) => walk(`${prefix}[${k}]`, v))
    } else if (value !== null && value !== undefined) {
      body.append(prefix, String(value))
    }
  }
  Object.entries(data).forEach(([k, v]) => walk(`data[${k}]`, v))
  return body
}

function flashCast(wrapper) {
  const messageWrapper = wrapper.querySelector(".message-wrapper")
  if (!messageWrapper) { return }
  wrapper.querySelectorAll(".execute-success-msg").forEach((n) => n.remove())
  const msg = element("span", { innerText: "Cast!", class: "execute-success-msg" })
  messageWrapper.appendChild(msg)
  const prev = wrapper.dataset.msgTimeoutId
  if (prev) { clearTimeout(Number(prev)) }
  const id = setTimeout(() => msg.remove(), 1500)
  wrapper.dataset.msgTimeoutId = String(id)
}

async function openModalFor(wrapper) {
  const argsStr = wrapper.dataset.sigilArgs
  const url = wrapper.dataset.runUrl
  const spellName = wrapper.dataset.spellName
  if (!argsStr || !url) { return }

  const data = await promptForArgs({ argsStr, spellName })
  if (data === null) { return }

  const res = await fetch(url, {
    method: "POST",
    headers: {
      "Accept": "application/json",
      "Content-Type": "application/x-www-form-urlencoded",
      "X-CSRF-Token": csrfToken(),
      "X-Requested-With": "XMLHttpRequest",
    },
    credentials: "same-origin",
    body: buildFormBody(data).toString(),
  }).catch((err) => {
    console.error("Cast error:", err)
    return null
  })

  if (res && res.ok) {
    flashCast(wrapper)
    wrapper.dispatchEvent(new CustomEvent("execute:cast", { bubbles: true }))
  } else {
    if (res) { console.error("Cast failed:", res.status, res.statusText) }
    wrapper.dispatchEvent(new CustomEvent("execute:failed", { bubbles: true }))
  }
}

document.addEventListener("click", (evt) => {
  const btn = evt.target.closest(".execute-btn")
  if (!btn) { return }
  const wrapper = btn.closest(".execute-btn-wrapper[data-sigil-args]")
  if (!wrapper) { return }

  evt.preventDefault()
  evt.stopPropagation()
  openModalFor(wrapper)
})

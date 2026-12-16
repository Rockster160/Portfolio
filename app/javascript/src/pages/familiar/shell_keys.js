// Keys under a shell command that is still running: the ones a phone keyboard
// has no way to send. Typed text needs none of this, because while a command
// runs whatever is sent in the thread goes to it as a line.
//
// Sticky to the left edge, since the output scrolls sideways and the keys
// shouldn't scroll away with it.

const KEYS = [
  { key: "enter", label: "⏎", title: "Enter" },
  { key: "ctrl_c", label: "^C", title: "Interrupt (Ctrl-C)" },
  { key: "ctrl_d", label: "^D", title: "End of input (Ctrl-D)" },
  { key: "tab", label: "⇥", title: "Tab" },
];

export function renderShellKeys(bodyEl, message) {
  const row = document.createElement("div");
  row.className = "familiar-shell-keys";
  KEYS.forEach(({ key, label, title }) => {
    const button = document.createElement("button");
    button.type = "button";
    button.className = "familiar-shell-key";
    button.textContent = label;
    button.title = title;
    button.setAttribute("aria-label", title);
    button.addEventListener("click", () => press(message.conversation_id, key, button));
    row.appendChild(button);
  });
  bodyEl.appendChild(row);
}

async function press(conversationId, key, button) {
  if (!conversationId || button.disabled) return;

  button.disabled = true;
  try {
    const csrf = document.querySelector('meta[name="csrf-token"]')?.getAttribute("content") || "";
    await fetch(`/familiar/conversations/${encodeURIComponent(conversationId)}/shell_key`, {
      method: "POST",
      credentials: "same-origin",
      headers: {
        "Content-Type": "application/json",
        Accept: "application/json",
        "X-CSRF-Token": csrf,
      },
      body: JSON.stringify({ key }),
    });
  } catch (_e) {
    // The output not moving is the answer; there is nothing to retry.
  } finally {
    button.disabled = false;
  }
}

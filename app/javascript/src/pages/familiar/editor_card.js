// The editor a shell thread opens in place of nano: a command on the Mac ran
// `$EDITOR` (a `deploy` queue, a `git commit` message, `notes`), and the file
// arrives here as a card with its text in a box. Save sends the box back as the
// decision's value and the command carries on with it; Cancel sends nothing,
// which the Mac reads as quitting without saving.
//
// Drawn from `metadata.editor` ({ path, text }) on an action-request message.
// Edits live in DRAFTS so a repaint (a history refetch, coming back to the app)
// doesn't throw them away, and a box being typed in is left alone entirely so
// the caret doesn't jump.

const DRAFTS = new Map();

export function isEditorCard(message) {
  return Boolean(message?.metadata?.editor);
}

export function renderEditorCard(container, message, submitAction) {
  const meta = message.metadata || {};
  const requestId = meta.action_request_id;
  const editor = meta.editor || {};
  const state = meta.action_state || "pending";
  const pending = state === "pending";

  const open = container.querySelector(`textarea[data-editor-request="${CSS.escape(String(requestId))}"]`);
  if (pending && open && document.activeElement === open) return;

  const card = document.createElement("div");
  card.className = "familiar-msg-form familiar-editor-card";
  card.dataset.status = pending ? "open" : "submitted";

  const head = document.createElement("div");
  head.className = "familiar-editor-head";
  const name = document.createElement("span");
  name.className = "familiar-editor-name";
  name.textContent = `✎ ${meta.title || "Edit"}`;
  const path = document.createElement("span");
  path.className = "familiar-editor-path";
  path.textContent = editor.path || "";
  head.append(name, path);
  card.appendChild(head);

  if (!pending) {
    const note = document.createElement("div");
    note.className = "familiar-msg-form-receipt";
    note.textContent = settledNote(meta);
    card.appendChild(note);
    DRAFTS.delete(requestId);
    container.replaceChildren(card);
    return;
  }

  const box = document.createElement("textarea");
  box.className = "familiar-msg-form-input familiar-editor-text";
  box.dataset.editorRequest = String(requestId);
  box.spellcheck = false;
  box.autocomplete = "off";
  box.setAttribute("autocapitalize", "none");
  box.setAttribute("autocorrect", "off");
  box.rows = Math.min(18, Math.max(4, String(editor.text || "").split("\n").length + 1));
  box.value = DRAFTS.has(requestId) ? DRAFTS.get(requestId) : String(editor.text || "");
  box.addEventListener("input", () => DRAFTS.set(requestId, box.value));
  card.appendChild(box);

  const footer = document.createElement("div");
  footer.className = "familiar-msg-form-footer";
  const cancel = footerButton("Cancel", "danger");
  const save = footerButton("Save", "primary");
  const settle = (value) => {
    cancel.disabled = true;
    save.disabled = true;
    box.disabled = true;
    submitAction(requestId, value, container);
  };
  cancel.addEventListener("click", () => settle(null));
  save.addEventListener("click", () => settle(box.value));
  footer.append(cancel, save);
  card.appendChild(footer);

  container.replaceChildren(card);
}

function footerButton(label, style) {
  const button = document.createElement("button");
  button.type = "button";
  button.className = "familiar-msg-form-btn basic";
  button.dataset.style = style;
  button.textContent = label;
  return button;
}

function settledNote(meta) {
  if (meta.action_state === "decided") {
    return typeof meta.action_decision?.value === "string" ? "✓ Saved" : "Cancelled, the file was left as it was";
  }
  return "Nobody answered, so the file was left as it was";
}

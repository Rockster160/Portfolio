// Cmd+Enter (Ctrl+Enter off a Mac) in a textarea saves what it's in, the way
// Enter does in a one-line box. Inside a form it submits through the button
// Enter would have pressed there, the form's first submit, and not at all
// while that button is disabled. A textarea that saves without a form marks
// the button that finishes it with data-submit-shortcut, found by searching
// outward from the textarea short of the whole page, so a stray textarea
// never presses some unrelated button. A page handling these keys itself
// sees them first and keeps them by calling preventDefault.
function defaultSubmit(form) {
  return [...form.elements].find((el) => el.matches("button, input") && el.type === "submit");
}

function shortcutButton(textarea) {
  for (let el = textarea.parentElement; el && el !== document.body; el = el.parentElement) {
    const button = el.querySelector("[data-submit-shortcut]");
    if (button) return button;
  }
  return null;
}

document.addEventListener("keydown", (e) => {
  if (e.key !== "Enter" || !(e.metaKey || e.ctrlKey) || e.defaultPrevented || e.isComposing) return;
  const textarea = e.target;
  if (!(textarea instanceof HTMLTextAreaElement)) return;

  if (textarea.form) {
    const button = defaultSubmit(textarea.form);
    if (button?.disabled) return;
    e.preventDefault();
    textarea.form.requestSubmit(button);
    return;
  }

  const button = shortcutButton(textarea);
  if (!button || button.disabled) return;
  e.preventDefault();
  button.click();
});

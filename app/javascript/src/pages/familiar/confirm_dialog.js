// A yes-or-no question drawn as one of the Familiar's own dialogs, in place of
// window.confirm. confirm() blocks the page, so in the app the shell has to draw
// it natively, in the site's card style and at a fixed size; this one is a page
// element like every other Familiar modal, so it takes the theme and Text size.
//
// Resolves true for the confirming button, false for Cancel, Escape or a tap on
// the backdrop.
export function confirmDialog(message, { title = "", ok = "OK", danger = false } = {}) {
  return new Promise((resolve) => {
    const dialog = document.createElement("dialog");
    dialog.className = "familiar-modal familiar-confirm";

    const body = document.createElement("div");
    body.className = "familiar-modal-form";
    if (title) {
      const heading = document.createElement("h3");
      heading.className = "familiar-modal-title";
      heading.textContent = title;
      body.appendChild(heading);
    }
    const text = document.createElement("p");
    text.className = "familiar-confirm-message";
    text.textContent = message;
    body.appendChild(text);

    const actions = document.createElement("div");
    actions.className = "familiar-modal-actions";
    const cancel = document.createElement("button");
    cancel.type = "button";
    cancel.className = "familiar-modal-btn";
    cancel.textContent = "Cancel";
    const yes = document.createElement("button");
    yes.type = "button";
    yes.className = `familiar-modal-btn ${danger ? "familiar-modal-btn-danger" : "familiar-modal-btn-primary"}`;
    yes.textContent = ok;
    actions.append(cancel, yes);
    body.appendChild(actions);
    dialog.appendChild(body);

    let answer = false;
    cancel.addEventListener("click", () => dialog.close());
    yes.addEventListener("click", () => {
      answer = true;
      dialog.close();
    });
    // A click whose target is the dialog itself landed on the backdrop: the
    // body covers every pixel of the dialog's own box.
    dialog.addEventListener("click", (evt) => {
      if (evt.target === dialog) dialog.close();
    });
    dialog.addEventListener("close", () => {
      dialog.remove();
      resolve(answer);
    });

    document.body.appendChild(dialog);
    dialog.showModal();
    // Enter on a question about deleting something shouldn't be the delete.
    (danger ? cancel : yes).focus();
  });
}

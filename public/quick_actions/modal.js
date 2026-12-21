export function showModal(id) {
  const modal = document.querySelector(`#${id}`);
  if (!modal?.classList.contains("show")) {
    modal?.classList?.add("show");
    console.log("Dispatch", modal);
    modal.dispatchEvent(new CustomEvent("modal:show", { bubbles: true }));
  }
}
export function hideModal(id) {
  const modal = document.querySelector(`#${id}`);
  if (modal?.classList.contains("show")) {
    modal?.classList?.remove("show");
    console.log("Dispatch", modal);
    modal.dispatchEvent(new CustomEvent("modal:hide", { bubbles: true }));
  }
}
export function hideCurrentModal() {
  let open_modals = document.querySelectorAll(".modal.show");
  open_modals[open_modals.length - 1]?.classList?.remove("show");
}

export function openedModal() {
  return document.querySelector(".modal.show");
}

// A native dialog (the icon picker, the cropper) opens over a modal, and a tap
// or Escape in it is only for it.
function inDialog(target) {
  return !!target.closest?.("dialog");
}

document.addEventListener("click", function (evt) {
  if (inDialog(evt.target)) return;
  if (evt.target.closest(".close")) {
    evt.target.closest(".modal").classList.remove("show");
  }
  if (evt.target.tagName == "BODY") {
    hideCurrentModal();
  }
});

document.addEventListener("keydown", function (event) {
  if (event.key === "Escape" && !document.querySelector("dialog[open]")) {
    hideCurrentModal();
  }
});

document.addEventListener("click", function (evt) {
  if (evt.cancelBubble || inDialog(evt.target)) {
    return;
  }

  let x = evt.clientX,
    y = evt.clientY;
  let w = window.innerWidth,
    h = window.innerHeight;

  if (x < 30 || y < 30 || x > w - 30 || y > h - 30) {
    hideCurrentModal();
  }
  let modal_id = evt.target.closest("[data-modal]")?.getAttribute("data-modal");
  if (modal_id) {
    showModal(modal_id);
  }
});

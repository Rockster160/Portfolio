// The picker a quest that fills in a rotation opens on a tap: every option of
// that rotation, marked the way its card marks them, with what's already here
// today ringed. A tap on one hands it back and the quest counts; Cancel hands
// back nothing and the tap never happens.

import QuestRotation from "./rotation";
import { optionMark } from "./rotation_card";

function el(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text != null) node.textContent = text;
  return node;
}

export function setupFillModal(modal) {
  const title = modal.querySelector("[data-fill-title]");
  const grid = modal.querySelector("[data-fill-options]");
  let pending = null;

  function close() {
    modal.classList.add("hidden");
    grid.replaceChildren();
    pending = null;
  }

  function open({ name, board, rotation, date, onPick }) {
    pending = onPick;
    title.textContent = name || rotation.name || "Quest";
    const here = new Set([QuestRotation.mainOn(board, rotation, date), ...QuestRotation.extrasOn(board, rotation, date)]);
    grid.replaceChildren(...QuestRotation.standings(board, rotation, date).map(option => {
      const button = el("button", "qr-option quests-fill-option");
      button.type = "button";
      button.dataset.fillOption = option.id;
      button.classList.toggle("chosen", here.has(option.id));
      button.appendChild(optionMark(option));
      if (QuestRotation.isExtra(option)) button.appendChild(el("span", "qr-badge extra", "⊕"));
      button.appendChild(el("span", "quests-fill-name", option.name || ""));
      return button;
    }));
    if (!grid.children.length) grid.appendChild(el("p", "qr-empty", "That rotation has no options yet."));
    modal.classList.remove("hidden");
  }

  modal.addEventListener("click", e => {
    const button = e.target.closest("[data-fill-option]");
    if (button) {
      const onPick = pending;
      close();
      onPick?.(button.dataset.fillOption);
      return;
    }
    if (e.target === modal || e.target.closest('[data-action="cancel"]')) close();
  });

  return { open, close };
}

// A row of summons chips that may be left unanswered (shared/_dynamic_form_fields).
// They are radios, which never let go once picked, so tapping the picked one
// again clears it; a blank field ahead of them then posts "nothing picked".
//
// Delegated from the document because the summons page re-renders its fields
// after its load step.
const RADIO = ".summons-chips.optional input[type=radio]";
let pickedBefore = null;

document.addEventListener("pointerdown", (evt) => {
  const radio = evt.target.closest?.(".summons-chip")?.querySelector(RADIO);
  pickedBefore = radio?.checked ? radio : null;
}, true);

// Tapping the label clicks the radio too, so this hears either.
document.addEventListener("click", (evt) => {
  const radio = evt.target;
  if (!radio.matches?.(RADIO) || radio !== pickedBefore) return;

  pickedBefore = null;
  radio.checked = false;
  radio.dispatchEvent(new Event("change", { bubbles: true }));
});

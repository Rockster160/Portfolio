import { inMacApp } from "./keyboard.js";

// Two gaps in the web view of an app built from the iPhone's and run on a Mac,
// both WebKit's own.
//
// Tab never moves between fields: the Mac's setting for it doesn't exist in
// that web view, so the page moves focus itself, the way Safari does (fields
// and pop-ups, plus anything given a tabindex), staying inside an open dialog.
//
// And a field can hold focus without the web view's typing session behind it,
// most often after the window has been away. Letters still land, slowly, but
// no cursor shows and Space scrolls the page instead of typing. Focusing the
// field again from script starts a fresh session (the app allows a script's
// focus on the Mac), so a Space that never arrives as typing puts the space in
// itself and refocuses the field, and everything typed after it works.

const TEXT_TYPES = /^(text|search|url|email|tel|password)$/;
// The ones whose cursor a script can read and set: an email field's can't be.
const CURSOR_TYPES = /^(text|search|url|tel|password)$/;
const TABBABLE = "input:not([type=hidden]), select, textarea, [tabindex]";
// How long a Space has to arrive as typing. A working session answers within a
// few milliseconds; a broken one never does.
const SPACE_WAIT_MS = 300;

const isTextField = (el, types = TEXT_TYPES) =>
  el instanceof HTMLTextAreaElement ||
  (el instanceof HTMLInputElement && types.test(el.type));

const isShown = (el) => {
  if (!el.getClientRects().length) return false;

  return getComputedStyle(el).visibility !== "hidden";
};

const canTabTo = (el) => {
  if (el.disabled || el.tabIndex < 0 || el.closest("[inert], [hidden]"))
    return false;
  if (
    el instanceof HTMLInputElement &&
    /^(button|submit|reset|image)$/.test(el.type)
  ) {
    return el.hasAttribute("tabindex");
  }

  return isShown(el);
};

// Positive tabindexes first in their own order, then everything else as it
// appears on the page, as a browser orders them.
const tabOrder = (scope) => {
  const all = Array.from(scope.querySelectorAll(TABBABLE)).filter(canTabTo);
  const ranked = all
    .filter((el) => el.tabIndex > 0)
    .sort((a, b) => a.tabIndex - b.tabIndex);

  return ranked.concat(all.filter((el) => el.tabIndex === 0));
};

const moveFocus = (backward) => {
  const current = document.activeElement;
  const scope =
    current?.closest?.("dialog[open], .modal:not(.hidden)") || document;
  const order = tabOrder(scope);
  if (!order.length) return false;

  const at = order.indexOf(current);
  const step = backward ? -1 : 1;
  const start = at === -1 ? (backward ? 0 : -1) : at;
  const next = order[(start + step + order.length) % order.length];
  next.focus();
  if (isTextField(next)) next.select();
  return true;
};

const refocus = (field, start, end) => {
  field.blur();
  requestAnimationFrame(() => {
    field.focus({ preventScroll: true });
    field.setSelectionRange(start, end);
  });
};

// Waits for the Space to arrive as typing, and stands in for it when it
// doesn't.
const watchSpace = (field) => {
  const value = field.value;
  const start = field.selectionStart;
  const end = field.selectionEnd;
  let typed = false;
  const heard = () => {
    typed = true;
  };
  field.addEventListener("input", heard, { once: true });
  setTimeout(() => {
    field.removeEventListener("input", heard);
    if (typed || document.activeElement !== field) return;

    // Anything else changed the field in the meantime, so where the space
    // belonged is no longer known: the session is still mended, and only the
    // space is left out.
    if (field.value === value) {
      field.setRangeText(" ", start, end, "end");
      field.dispatchEvent(new Event("input", { bubbles: true }));
    }
    refocus(field, field.selectionStart, field.selectionEnd);
  }, SPACE_WAIT_MS);
};

if (inMacApp()) {
  // Bubbling, so a field's own Tab or Space (an autocomplete taking the
  // highlighted choice) is had first and leaves this alone.
  document.addEventListener("keydown", (e) => {
    if (
      e.defaultPrevented ||
      e.isComposing ||
      e.metaKey ||
      e.ctrlKey ||
      e.altKey
    )
      return;

    if (e.key === "Tab") {
      if (moveFocus(e.shiftKey)) e.preventDefault();
      return;
    }
    if (e.key !== " ") return;

    const field = e.target;
    if (!isTextField(field, CURSOR_TYPES) || field.readOnly || field.disabled)
      return;
    watchSpace(field);
  });
}

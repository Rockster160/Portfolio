import { inMacApp } from "./keyboard.js";

// Tab never moves between fields in the web view of an app built from the
// iPhone's and run on a Mac: the Mac's setting for it doesn't exist there. So
// the page moves focus itself, the way Safari does (fields and pop-ups, plus
// anything given a tabindex), staying inside an open dialog. Every other key is
// left to the web view.

const TEXT_TYPES = /^(text|search|url|email|tel|password)$/;
const TABBABLE = "input:not([type=hidden]), select, textarea, [tabindex]";

const isTextField = (el) =>
  el instanceof HTMLTextAreaElement ||
  (el instanceof HTMLInputElement && TEXT_TYPES.test(el.type));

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

if (inMacApp()) {
  // Bubbling, so a field's own Tab (an autocomplete taking the highlighted
  // choice) is had first and leaves this alone.
  document.addEventListener("keydown", (e) => {
    if (e.key !== "Tab" || e.defaultPrevented || e.isComposing) return;
    if (e.metaKey || e.ctrlKey || e.altKey) return;

    if (moveFocus(e.shiftKey)) e.preventDefault();
  });
}

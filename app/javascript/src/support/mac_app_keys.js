import { reportClientError } from "../../error_reporter.js";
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

// What a stalled Space looked like, sent to the error log so the cause can be
// read off the cases that happen rather than guessed: how late the key reached
// the page, whether the real space turned up after all, what scrolled instead,
// and whether the last refocus mended anything (spaces that typed since).
const REPORT_LIMIT = 4;
const REPORT_AFTER_MS = 3000;
const stalls = { count: 0, at: 0, typedSince: 0, awaiting: null };
const seen = { windowFocus: 0, fieldFocus: 0 };

const describe = (el) => {
  if (!el || el === document || el === document.documentElement) return "page";

  const id = el.id ? `#${el.id}` : "";
  const name = el.getAttribute?.("name")
    ? `[name=${el.getAttribute("name")}]`
    : "";
  return `${el.tagName?.toLowerCase() || "?"}${id}${name}`;
};

const reportStall = (field, keyLag, startedAt, scrolled) => {
  stalls.count += 1;
  const number = stalls.count;
  const since = stalls.at ? Math.round(startedAt - stalls.at) : null;
  const detail = {
    keyLagMs: keyLag,
    lateSpaceMs: null,
    scrolled: [],
    windowFocused: document.hasFocus(),
    visible: document.visibilityState,
    msSinceWindowFocus: seen.windowFocus
      ? Math.round(startedAt - seen.windowFocus)
      : null,
    msSinceFieldFocus: seen.fieldFocus
      ? Math.round(startedAt - seen.fieldFocus)
      : null,
    msSincePreviousStall: since,
    spacesTypedSincePreviousStall: number > 1 ? stalls.typedSince : null,
    field: describe(field),
  };
  stalls.at = startedAt;
  stalls.typedSince = 0;
  // Only until the next Space is pressed, which would otherwise be read as
  // this one turning up late.
  stalls.awaiting = detail;
  const late = (e) => {
    if (stalls.awaiting === detail && e.isTrusted && e.data === " ")
      detail.lateSpaceMs = Math.round(performance.now() - startedAt);
  };
  field.addEventListener("input", late);
  setTimeout(() => {
    field.removeEventListener("input", late);
    detail.scrolled = Array.from(scrolled);
    if (number > REPORT_LIMIT) return;

    reportClientError({
      kind: "diagnostic",
      name: "MacSpaceStalled",
      message: `Space ${number} in the Mac app never typed`,
      stack: JSON.stringify(detail, null, 1),
      source: "",
    });
  }, REPORT_AFTER_MS);
};

// Waits for the Space to arrive as typing, and stands in for it when it
// doesn't.
const watchSpace = (field, keyLag) => {
  stalls.awaiting = null;
  const startedAt = performance.now();
  const value = field.value;
  const start = field.selectionStart;
  const end = field.selectionEnd;
  let typed = false;
  const scrolled = new Set();
  const heard = () => {
    typed = true;
  };
  const scroll = (e) => scrolled.add(describe(e.target));
  field.addEventListener("input", heard, { once: true });
  document.addEventListener("scroll", scroll, true);
  setTimeout(() => document.removeEventListener("scroll", scroll, true), 1000);
  setTimeout(() => {
    field.removeEventListener("input", heard);
    if (typed) {
      stalls.typedSince += 1;
      return;
    }
    if (document.activeElement !== field) return;

    reportStall(field, keyLag, startedAt, scrolled);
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
    watchSpace(field, Math.round(performance.now() - e.timeStamp));
  });

  window.addEventListener("focus", () => {
    seen.windowFocus = performance.now();
  });
  document.addEventListener("focusin", (e) => {
    if (isTextField(e.target)) seen.fieldFocus = performance.now();
  });
}

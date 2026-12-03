import { toggleMarker } from "./markdown_toggle";

// Cmd+B bold, Cmd+I italics, Cmd+E inline code, in every input whose text is
// rendered as markdown - the same `emoji-autocomplete` class that brings the
// `:name` lookup. Each press toggles, so a second one takes the markers off.
//
// Ctrl stands in for Cmd only off a Mac: on one, Ctrl+B and Ctrl+E are the
// text box's own back-a-character and end-of-line.
const MARKERS = { b: "**", i: "_", e: "`" };
const MARKDOWN_INPUTS = "input.emoji-autocomplete, textarea.emoji-autocomplete";
const IS_MAC = /Mac|iPhone|iPad/.test(navigator.platform || navigator.userAgent);

// Through the browser's own insertText so Cmd+Z undoes the press, and so the
// input event every listener on the box relies on fires the same as typing.
function apply(el, edit) {
  el.setSelectionRange(edit.from, edit.to);
  const command = edit.text ? "insertText" : "delete";
  if (!document.execCommand(command, false, edit.text)) {
    el.setRangeText(edit.text, edit.from, edit.to, "end");
    el.dispatchEvent(new Event("input", { bubbles: true }));
  }
  el.setSelectionRange(edit.selectStart, edit.selectEnd);
}

document.addEventListener("keydown", (e) => {
  if (e.defaultPrevented || e.isComposing || e.altKey || e.shiftKey) return;
  if (!(IS_MAC ? e.metaKey : e.ctrlKey)) return;
  const marker = MARKERS[String(e.key).toLowerCase()];
  const el = e.target;
  if (!marker || !el.matches?.(MARKDOWN_INPUTS)) return;

  e.preventDefault();
  const edit = toggleMarker(el.value, el.selectionStart, el.selectionEnd, marker);
  if (edit) apply(el, edit);
});

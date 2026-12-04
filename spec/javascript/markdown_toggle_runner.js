// Feeds selections through the hotkeys' toggle and prints what the box would
// hold afterwards, as JSON for markdown_toggle_spec.rb. A selection is written
// `«like this»` and a bare caret `|`, on the way in and on the way out.
import { toggleMarker } from "../../app/javascript/src/markdown_toggle.js";

function parse(marked) {
  const caret = marked.indexOf("|");
  if (caret >= 0) return { value: marked.replace("|", ""), start: caret, end: caret };
  const start = marked.indexOf("«");
  const end = marked.indexOf("»") - 1;
  return { value: marked.replace("«", "").replace("»", ""), start, end };
}

function press(marked, marker) {
  const { value, start, end } = parse(marked);
  const edit = toggleMarker(value, start, end, marker);
  if (!edit) return null;
  const next = value.slice(0, edit.from) + edit.text + value.slice(edit.to);
  if (edit.selectStart === edit.selectEnd) {
    return next.slice(0, edit.selectStart) + "|" + next.slice(edit.selectStart);
  }
  return next.slice(0, edit.selectStart) + "«" + next.slice(edit.selectStart, edit.selectEnd) +
    "»" + next.slice(edit.selectEnd);
}

const cases = {
  bold_word: ["a «word» here", "*"],
  bold_again_inside: ["a *«word»* here", "*"],
  bold_again_whole: ["a «*word*» here", "*"],
  italic_word: ["a «word» here", "_"],
  code_word: ["run «ls» now", "`"],
  trailing_space_outside: ["«word »next", "*"],
  caret_inserts_pair: ["a | b", "*"],
  caret_in_empty_pair: ["a *|* b", "*"],
  list_marker_outside: ["«- item»", "*"],
  star_list_marker_outside: ["«* item»", "*"],
  heading_marker_outside: ["«## Title»", "_"],
  mid_line_dash_kept: ["x «- y»", "*"],
  lines_each_wrapped: ["«one\n- two\n\nthree»", "*"],
  lines_all_wrapped_unwrap: ["«*one*\n- *two*»", "*"],
  lines_some_wrapped_wrap_rest: ["«*one*\ntwo»", "*"],
  only_space_selected: ["a« »b", "*"],
};

const out = {};
for (const [name, [marked, marker]] of Object.entries(cases)) out[name] = press(marked, marker);
process.stdout.write(JSON.stringify(out));

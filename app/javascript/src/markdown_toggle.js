// Wrapping a selection in markdown markers, or taking them off again: the text
// side of the Cmd+B / Cmd+I / Cmd+E hotkeys, kept free of the DOM so it can be
// tested on its own.
//
// Returns the edit to make - replace `from`..`to` with `text`, then select
// `selectStart`..`selectEnd` - or null when there is nothing to wrap.

// A list, heading or quote marker at the start of a line. The markers go after
// it: `**- item**` is no longer a list item, `- **item**` is.
const LINE_PREFIX = /^[ \t]*(?:[-*•][ \t]+|\d+[.)][ \t]+|#{1,6}[ \t]+|>[ \t]?)?/;

const isWrapped = (text, marker) =>
  text.length >= marker.length * 2 && text.startsWith(marker) && text.endsWith(marker);

// Where the markers go in one line of the selection: inside any surrounding
// whitespace, since neither renderer reads `** word**` as bold, and after any
// line marker when the line starts there.
function core(line, atLineStart) {
  let lead = atLineStart ? line.match(LINE_PREFIX)[0].length : 0;
  lead += line.slice(lead).match(/^\s*/)[0].length;
  const stop = line.trimEnd().length;
  return { lead, stop: Math.max(lead, stop) };
}

function toggleLine(value, start, end, marker) {
  const m = marker.length;
  const selected = value.slice(start, end);
  const { lead, stop } = core(selected, start === 0 || value[start - 1] === "\n");
  const inner = selected.slice(lead, stop);
  if (!inner) return null;

  const from = start + lead;
  const to = start + stop;
  if (isWrapped(inner, marker)) {
    const text = inner.slice(m, -m);
    return { from, to, text, selectStart: from, selectEnd: from + text.length };
  }
  // The markers sit just outside what's selected, the way a wrap leaves it.
  if (value.slice(from - m, from) === marker && value.slice(to, to + m) === marker) {
    return {
      from: from - m,
      to: to + m,
      text: inner,
      selectStart: from - m,
      selectEnd: from - m + inner.length,
    };
  }
  return { from, to, text: marker + inner + marker, selectStart: from + m, selectEnd: to + m };
}

// Each line on its own, since neither renderer carries a marker across a line
// break. Every line already wrapped means the press takes them off.
function toggleLines(value, start, end, marker) {
  const m = marker.length;
  const firstAtLineStart = start === 0 || value[start - 1] === "\n";
  const lines = value.slice(start, end).split("\n").map((line, index) => ({
    line,
    ...core(line, index > 0 || firstAtLineStart),
  }));
  const filled = lines.filter(({ lead, stop }) => stop > lead);
  if (filled.length === 0) return null;

  const unwrap = filled.every(({ line, lead, stop }) => isWrapped(line.slice(lead, stop), marker));
  const text = lines.map(({ line, lead, stop }) => {
    if (stop <= lead) return line;
    const inner = line.slice(lead, stop);
    let body = marker + inner + marker;
    if (unwrap) body = inner.slice(m, -m);
    else if (isWrapped(inner, marker)) body = inner;
    return line.slice(0, lead) + body + line.slice(stop);
  }).join("\n");
  return { from: start, to: end, text, selectStart: start, selectEnd: start + text.length };
}

export function toggleMarker(value, start, end, marker) {
  const m = marker.length;
  if (start === end) {
    // An empty pair from the last press comes back off.
    if (value.slice(start - m, start) === marker && value.slice(start, start + m) === marker) {
      return { from: start - m, to: start + m, text: "", selectStart: start - m, selectEnd: start - m };
    }
    return {
      from: start,
      to: start,
      text: marker + marker,
      selectStart: start + m,
      selectEnd: start + m,
    };
  }
  if (value.slice(start, end).includes("\n")) return toggleLines(value, start, end, marker);
  return toggleLine(value, start, end, marker);
}

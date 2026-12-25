// Several whole numbers typed as one entry - `5 8 -2`, `5+8-2` - and how
// they read back before they're applied.

const MINUS = "−"; // U+2212, the real minus sign - reads as an operator

// Every integer in the text, however it was separated: spaces, commas,
// new lines, or nothing at all ("5-2" is 5 and −2). Decimals are not a
// thing here; everything these are added to is an integer.
export function parseAmounts(text) {
  return (String(text || "").match(/[+-]?\d+/g) || [])
    .map((n) => parseInt(n, 10))
    .filter((n) => Number.isFinite(n));
}

export function totalOf(amounts) {
  return amounts.reduce((a, b) => a + b, 0);
}

// `5 + 8 − 2`
export function termsText(amounts) {
  return amounts.map((n, i) => {
    if (i === 0) return n < 0 ? `${MINUS}${Math.abs(n)}` : String(n);
    return `${n < 0 ? MINUS : "+"} ${Math.abs(n)}`;
  }).join(" ");
}

// `43 + 11 = 54` - where it is now, what the amounts come to, where it lands.
export function sumText(from, total) {
  return `${from} ${total < 0 ? MINUS : "+"} ${Math.abs(total)} = ${from + total}`;
}

// The text after one more press on a number pad: a digit, "+", "-", "back" or
// "clear". Pressing + or - after another one changes it rather than stacking.
export function pressAmountKey(text, pressed) {
  if (pressed === "clear") return "";
  if (pressed === "back") return text.slice(0, -1);
  if (pressed === "+" || pressed === "-") {
    const before = text.replace(/[+-]$/, "");
    return before === "" && pressed === "+" ? "" : before + pressed;
  }
  const digits = text.match(/\d*$/)[0];
  if (digits.length >= 5) return text;
  return (digits === "0" ? text.slice(0, -1) : text) + pressed;
}

// What's been typed so far, spaced out, a waiting + or - included.
export function draftText(text) {
  const waiting = text.match(/[+-]$/)?.[0];
  const terms = termsText(parseAmounts(text));
  if (!waiting) return terms;
  return `${terms} ${waiting === "-" ? MINUS : "+"}`.trim();
}

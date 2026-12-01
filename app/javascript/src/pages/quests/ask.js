// What a quest asks for when it's tapped, written the way a chore's
// completion notes are:
//   {Label}                       → text
//   {Label:Numeric}               → number
//   {Label:Date}                  → date
//   {Label:Select [a, b, "c, d"]} → one of the options; quotes keep commas
// The same label twice is one question, filled in at both places. The text
// around the placeholders stays as written in the answer.

function parseOptions(text) {
  const out = [];
  let cur = "";
  let quoted = false;
  for (const ch of text) {
    if (ch === '"') { quoted = !quoted; continue; }
    if (ch === "," && !quoted) {
      if (cur.trim()) out.push(cur.trim());
      cur = "";
      continue;
    }
    cur += ch;
  }
  if (cur.trim()) out.push(cur.trim());
  return out;
}

function parseField(inner) {
  const colon = inner.indexOf(":");
  if (colon === -1) return { label: inner.trim(), type: "text", options: null };

  const label = inner.slice(0, colon).trim();
  const rest = inner.slice(colon + 1).trim();
  const bracket = rest.indexOf("[");
  if (bracket === -1) return { label, type: normalType(rest), options: null };

  const options = parseOptions(rest.slice(bracket + 1).replace(/\]\s*$/, ""));
  return { label, type: options.length ? "select" : "text", options: options.length ? options : null };
}

function normalType(raw) {
  const type = raw.toLowerCase();
  if (type === "numeric" || type === "number") return "number";
  if (type === "date") return "date";
  return "text";
}

function parse(template) {
  const tokens = [];
  const fields = [];
  const text = String(template || "");
  const re = /\{([^{}]+)\}/g;
  let last = 0;
  let m;
  while ((m = re.exec(text)) !== null) {
    if (m.index > last) tokens.push({ text: text.slice(last, m.index) });
    const field = parseField(m[1]);
    if (field.label && !fields.some(f => f.label === field.label)) fields.push(field);
    tokens.push({ label: field.label });
    last = re.lastIndex;
  }
  if (last < text.length) tokens.push({ text: text.slice(last) });
  return { tokens, fields };
}

// A blank answer is null, and a number is a number, so a hook's data carries
// `{ "Price": 104 }` rather than `"104"`.
function coerce(raw, type) {
  if (raw == null || raw === "") return null;
  if (type === "number") {
    const n = Number(raw);
    return Number.isFinite(n) ? n : null;
  }
  return String(raw);
}

function fill(parsed, values) {
  return parsed.tokens.map(t => {
    if (t.text != null) return t.text;
    const v = values[t.label];
    return v == null ? "" : String(v);
  }).join("");
}

function asks(item) {
  return parse(item?.ask).fields.length > 0;
}

const QuestAsk = { parse, coerce, fill, asks };

if (typeof module !== "undefined" && module.exports) module.exports = QuestAsk;
if (typeof window !== "undefined") window.QuestAsk = QuestAsk;

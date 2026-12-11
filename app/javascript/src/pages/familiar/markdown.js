// The markdown-lite the Familiar thread renders.
//
// Deliberately not a markdown library: bubbles are short, the input is trusted
// only as far as escaping makes it, and a full parser would bring semantics
// nobody here emits. What's here is what companions and Claude actually write.
//
// Headings and tables were on the "doesn't belong in a chat line" list, and the
// daily audit made that wrong: it's a structured report delivered into a
// thread, and it writes `## Counts` and pipe tables because that IS the right
// shape for one. Unrendered, they arrived as literal `##` and rows of pipes.
// Nested lists stay out — nothing writes them.
//
// Extracted from index.js so the regexes can be tested. They have real edge
// cases — `_glue_` is emphasis and `game_tray-vase` is a filename — and that
// distinction is not something to eyeball.

export function escapeHtml(s) {
  return String(s)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;");
}

export function escapeAttr(s) {
  return escapeHtml(String(s ?? "")).replace(/"/g, "&quot;");
}

// The three ways an icon gets written into text: `[hicon:12]`, `[hicon Fae]`,
// `[ticon:ti-broom]`. `\s*` after the colon because the id form turns up
// hand-typed with a space in it. Mirrors IconPool::ICON_REF_RX on the server,
// which does the same job for surfaces that can only show words.
const ICON_REF_RX =
  /\[hicon:\s*(\d+)\]|\[ticon:\s*(ti-[a-z0-9_-]+)\]|\[hicon[ \t]+([^\]\n]+)\]/gi;

// Mirrors Markdown::ARCANA_EMBED on the server.
const ARCANA_EMBED_RX = /\[arcana:\s*\d+(?:\?[^\]\s]*)?\]/g;

// Empty on purpose — `hydrateInlineIcons` fills it once the pool is loaded.
function iconSpan(ref) {
  return `<span class="hicon" data-icon-ref="${escapeAttr(ref)}"></span>`;
}

// Icon references in text that ISN'T markdown — a talent-argument preview, a
// receipt line. Escapes everything and substitutes only the icons, so the one
// piece of markup it can emit is the icon span. Written this way round (stash,
// escape, expand) rather than escaping first, so a name containing `&` still
// matches the pool.
export function renderIconRefs(raw) {
  const refs = [];
  let t = String(raw ?? "").replace(ICON_REF_RX, (_m, id, tabler, name) => {
    const ref = id ? `hicon:${id}` : (tabler || name).trim();
    return `@ICONREF@${refs.push(ref) - 1}@ICONREF@`;
  });
  if (refs.length === 0) return escapeHtml(t);

  t = escapeHtml(t);
  return t.replace(/@ICONREF@(\d+)@ICONREF@/g, (_m, i) => iconSpan(refs[Number(i)]));
}

// `_blank` because Familiar is an installed PWA (display: standalone). Without it a
// tap replaces the conversation with a page that has no back button and no way
// home.
function anchor({ url, text, map }) {
  const cls = map ? "familiar-md-link familiar-md-map" : "familiar-md-link";
  return `<a class="${cls}" href="${escapeAttr(url)}" target="_blank" rel="noopener noreferrer">${escapeHtml(text)}</a>`;
}

// Only these become anchors. `renderMarkdown` writes to innerHTML and the body
// it renders is model output, so a `javascript:` or `data:` href would be a
// script the model got to choose. Anything else falls through as plain text.
const SAFE_URL = /^https?:\/\/[^\s<>"']+$/i;

// A street address in prose, turned into a tap that opens maps.
//
// An address that arrives inside a sentence - "21m drive to 11820 S State St
// Suite 320 Draper, UT" - has to be tappable the same way one on the agenda is.
// The agenda's details modal has done this for a long time,
// but that reads a LOCATION FIELD whose whole value
// is the address; here it has to be found inside a sentence, and the sentence
// was composed by a spell rather than by anything in this repo.
//
// Apple Maps is a universal redirector - Apple devices launch the native app,
// everything else lands on maps.apple.com - which is the same call agenda.js
// documents and made for the same reason.
//
// THE STATE CODE IS WHAT MAKES THIS SAFE. Bounded at the front by a house
// number and at the back by a real two-letter state, a false positive needs
// prose that has both in that order, and the tokens between them have to read
// like an address (see below). Without the state list, "in 20 minutes ... UT"
// is a match.
const US_STATES =
  "AL|AK|AZ|AR|CA|CO|CT|DE|FL|GA|HI|ID|IL|IN|IA|KS|KY|LA|ME|MD|MA|MI|MN|MS|" +
  "MO|MT|NE|NV|NH|NJ|NM|NY|NC|ND|OH|OK|OR|PA|RI|SC|SD|TN|TX|UT|VT|VA|WA|WV|" +
  "WI|WY|DC";

// Every token between the number and the state has to START uppercase or with
// a digit. Addresses are title-cased ("11820 S State St Suite 320 Draper") and
// ordinary prose is not, which is what stops a span running through a sentence
// boundary: "meet at 5 pm. The clinic is in Draper, UT" dies on `pm`.
//
// The cost is an address written mid-sentence in lower case, which is a miss
// rather than a wrong link - the right way round for something that opens an
// app.
const ADDRESS_RX = new RegExp(
  String.raw`\b\d{1,6}\s+` +
    String.raw`(?:[A-Z0-9#][A-Za-z0-9#.'&/-]*[ ,]+){1,10}` +
    String.raw`(?:${US_STATES})\b` +
    String.raw`(?:\s+\d{5}(?:-\d{4})?)?` +
    String.raw`(?:,\s*United States)?`,
  "g",
);

// A backstop on the span rather than on the pattern: whatever slips past the
// rules above, an 80-character "address" is a sentence that got eaten.
const ADDRESS_MAX = 80;

function mapsUrl(text) {
  return `https://maps.apple.com/?q=${encodeURIComponent(text.replace(/\s+/g, " "))}`;
}

// Punctuation that ends the sentence rather than the address. "see https://x.com."
// should link the site, not a URL with a full stop welded on.
const TRAILING_PUNCT = /[.,;:!?]+$/;

// A GFM pipe table: one header row, a separator row of dashes (with optional
// alignment colons), then any number of body rows. The separator is what
// distinguishes a table from a sentence containing pipes, so it's mandatory —
// without it, `a | b` in ordinary prose would start eating lines.
const TABLE_ROW = String.raw`[ \t]*\|[^\n]*\|[ \t]*`;
const TABLE_SEP = String.raw`[ \t]*\|(?:[ \t]*:?-+:?[ \t]*\|)+[ \t]*`;
const TABLE_RX = new RegExp(
  String.raw`(?:^|\n)(${TABLE_ROW}\n${TABLE_SEP}(?:\n${TABLE_ROW})*)(?:\n|$)`,
  "g",
);

// `| a | b |` -> ["a", "b"]. The outer pipes are framing, not cells.
function splitRow(row) {
  return row
    .trim()
    .replace(/^\|/, "")
    .replace(/\|$/, "")
    .split("|")
    .map((cell) => cell.trim());
}

// `+++ Title` opens a drawer, `+++v Title` opens one that starts expanded, and a
// bare `+++` closes the innermost open one. The same syntax the server-side
// Markdown service reads.
const DRAWER_OPEN = /^\+\+\+(v)?(?:[ \t]+(\S.*?))?[ \t]*$/;
const DRAWER_CLOSE = /^\+\+\+[ \t]*$/;

const drawerOpener = (line) => (DRAWER_CLOSE.test(line) ? null : line.match(DRAWER_OPEN));

// An odd count of ``` opens or closes a code block; ```x``` on one line does neither.
const fenceToggle = (line) => (line.match(/```/g) || []).length % 2 === 1;

function drawerCloseIndex(lines, openedAt) {
  let depth = 1;
  let fenced = false;
  for (let i = openedAt + 1; i < lines.length; i++) {
    const line = lines[i];
    if (fenceToggle(line)) fenced = !fenced;
    if (fenced) continue;
    if (drawerOpener(line)) depth++;
    if (DRAWER_CLOSE.test(line)) depth--;
    if (depth === 0) return i;
  }
  return -1;
}

// Runs on the raw text, first, so each drawer's body goes through a
// renderMarkdown of its own: everything inside renders as it would outside,
// nested drawers included, and the finished drawer is stashed so none of the
// rules out here reach into it. Fenced code is skipped so a `+++` in a code
// sample stays text, and a drawer that is never closed - one still streaming
// in - stays as written until its `+++` arrives.
function extractDrawers(text, stash) {
  const lines = text.split(/\r?\n/);
  const kept = [];
  let fenced = false;
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    if (fenceToggle(line)) fenced = !fenced;
    const opener = fenced ? null : drawerOpener(line);
    const closeAt = opener ? drawerCloseIndex(lines, i) : -1;
    if (closeAt < 0) {
      kept.push(line);
      continue;
    }
    const body = lines.slice(i + 1, closeAt).join("\n");
    kept.push(`@DRAWER@${stash.push({ kind: "drawer", opener, body }) - 1}@DRAWER@`);
    i = closeAt;
  }
  return kept.join("\n");
}

// With no title the browser labels the drawer "Details" on its own.
function drawer({ opener, body }) {
  const [, expanded, title] = opener;
  const summary = title ? `<summary>${renderInline(title)}</summary>` : "";
  return (
    `<details class="familiar-md-drawer"${expanded ? " open" : ""}>${summary}` +
    `<div class="familiar-md-drawer-body">${renderMarkdown(body)}</div></details>`
  );
}

// `![alt|300](url)` caps an image at 300px wide, `|300x200` at 300 by 200, and
// `|50%` at half the width - the same syntax the server-side Markdown service
// reads. A cap rather than a size, so a small image is never stretched and a
// big one still shrinks to fit the bubble.
const IMAGE_SIZE_RX = /^(.*?)\s*\|\s*(\d+(?:px|%)?)?(?:\s*x\s*(\d+(?:px)?))?\s*$/;
// An absolute https/http address or a path on this site; never another scheme.
const IMAGE_SRC = /^(?:https?:\/\/[^\s<>"']+|\/(?!\/)[^\s<>"']*)$/i;

const cssLength = (value) => (/\d$/.test(value) ? `${value}px` : value);

function image({ alt, src }) {
  const size = alt.match(IMAGE_SIZE_RX);
  const sized = size && (size[2] || size[3]);
  const style = sized
    ? [
        size[2] ? `max-width: min(${cssLength(size[2])}, 100%)` : null,
        size[3] ? `max-height: ${cssLength(size[3])}` : null,
      ]
        .filter(Boolean)
        .join("; ")
    : "";
  const styleAttr = style ? ` style="${style}"` : "";
  const altText = escapeAttr(sized ? size[1] : alt);
  return `<img class="familiar-md-img" src="${escapeAttr(src)}" alt="${altText}"${styleAttr}>`;
}

export function renderMarkdown(raw) {
  const stash = [];
  let t = extractDrawers(String(raw ?? ""), stash);
  t = t.replace(/```([^\n`]*)\n?([\s\S]*?)```/g, (_m, lang, code) => {
    const i = stash.push({ kind: "fence", lang: (lang || "").trim(), code }) - 1;
    return `@FENCE@${i}@FENCE@`;
  });
  t = t.replace(/`([^`\n]+)`/g, (_m, code) => {
    const i = stash.push({ kind: "inline", code }) - 1;
    return `@INLINE@${i}@INLINE@`;
  });
  // Strip Familiar side-effect / proposal markers from prose. They're processed
  // server-side and must never be visible — including a LEADING [[mood:]]
  // that would otherwise flash at the very start of a streaming reply. Code
  // spans are stashed above, so genuine code containing "[[" is protected,
  // and these four verbs are Familiar-only vocabulary so stripping is safe for
  // every mode.
  t = t.replace(/\[\[\s*(?:propose|mood|remember|forget|stash)\s*:[^\]]*\]\]/gi, "");
  // Links, stashed alongside the code spans and BEFORE the escape below.
  // The underscore-emphasis rule further down would otherwise italicise the
  // middle of any URL carrying one — the same trap its own comment describes
  // for `laundry_gate`. An unsafe scheme returns null and the match is left as
  // the literal text it was.
  const stashLink = (url, text, map) => {
    if (!SAFE_URL.test(url)) return null;
    return `@LINK@${stash.push({ kind: "link", url, text, map }) - 1}@LINK@`;
  };
  // `[hicon Fae]` / `[hicon:12]` / `[ticon:ti-broom]` — the household's own
  // uploads and Tabler icons, dropped inline in the prose. Same syntax the
  // server-side Markdown service has always understood; Familiar renders its own
  // markdown, so it had to learn it separately.
  //
  // Stashed alongside links and BEFORE the link rule, or `[hicon Fae]` followed
  // by a parenthetical would be read as a markdown link.
  // Images before icons and links: the link rule would otherwise read
  // `![x](url)` as a `!` followed by a link.
  t = t.replace(/!\[([^\]\n]*)\]\(([^)\s]+)\)/g, (m, alt, src) =>
    IMAGE_SRC.test(src) ? `@IMG@${stash.push({ kind: "image", alt, src }) - 1}@IMG@` : m,
  );
  t = t.replace(ICON_REF_RX, (_m, id, tabler, name) => {
    const ref = id ? `hicon:${id}` : (tabler || name).trim();
    return `@HICON@${stash.push({ kind: "hicon", ref }) - 1}@HICON@`;
  });
  // `[arcana:12]` fills a section of a page with what spell 12 returns. A message
  // body is model output, so here it never runs anything: it shows as code.
  t = t.replace(ARCANA_EMBED_RX, (m) => `@INLINE@${stash.push({ kind: "inline", code: m }) - 1}@INLINE@`);
  t = t.replace(/\[([^\]\n]+)\]\(([^)\s]+)\)/g, (m, text, url) => stashLink(url, text) ?? m);
  // Bare URLs. Runs second, so a URL already stashed as a markdown link is a
  // token by now and can't match twice.
  t = t.replace(/(^|[\s(])(https?:\/\/[^\s<>"')\]]+)/g, (m, pre, url) => {
    const trimmed = url.replace(TRAILING_PUNCT, "");
    const token = stashLink(trimmed, trimmed);
    return token ? `${pre}${token}${url.slice(trimmed.length)}` : m;
  });
  // Addresses, last of the three, so a URL and a markdown link are both tokens
  // by now and neither can be matched into the middle of one.
  t = t.replace(ADDRESS_RX, (m) =>
    m.length > ADDRESS_MAX ? m : (stashLink(mapsUrl(m), m, true) ?? m),
  );
  t = t.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
  t = t.replace(/\*\*([^*\n]+)\*\*/g, "<strong>$1</strong>");
  t = t.replace(/(^|[^*])\*([^*\n]+)\*(?!\*)/g, "$1<em>$2</em>");
  // Underscore emphasis. Anchored to a word boundary at both ends so it can't
  // eat a snake_case identifier — `game_tray-vase` and `laundry_gate` come up
  // constantly here, and the naive pattern italicises the middle of them.
  // Bold runs first so `__both__` doesn't half-match.
  t = t.replace(/(^|[\s(])_([^_\n]+)_(?=[\s).,!?;:]|$)/g, "$1<em>$2</em>");
  // Tables, before the bullet grouping and well before newlines become <br>:
  // every block construct here has to consume its own line breaks or it ends up
  // wrapped in stray <br>s.
  //
  // A table is a header row, a separator row, then body rows — the separator is
  // what makes it a table rather than a line that happens to contain pipes, so
  // it's required. Cell contents have already been through escaping and the
  // inline rules above, so **bold** and `code` inside a cell just work.
  t = t.replace(TABLE_RX, (_m, block) => {
    const rows = block.trim().split("\n");
    const aligns = splitRow(rows[1]).map((spec) => {
      const left = spec.startsWith(":");
      const right = spec.endsWith(":");
      if (left && right) return " class=\"is-center\"";
      return right ? " class=\"is-right\"" : "";
    });
    const cells = (row, tag) =>
      splitRow(row)
        .map((cell, i) => `<${tag}${aligns[i] || ""}>${cell}</${tag}>`)
        .join("");

    const head = `<thead><tr>${cells(rows[0], "th")}</tr></thead>`;
    const body = rows
      .slice(2)
      .map((row) => `<tr>${cells(row, "td")}</tr>`)
      .join("");

    // The wrapper is what scrolls. A wide table must never make the whole
    // thread scroll sideways.
    return `<div class="familiar-md-table-wrap"><table class="familiar-md-table">${head}<tbody>${body}</tbody></table></div>`;
  });
  // `: text :` on a line of its own is centered - the same syntax the
  // server-side Markdown service reads.
  t = t.replace(/(?:^|\n): (.+?) :(?=\n|$)/g, '<div class="familiar-md-center">$1</div>');
  t = t.replace(/<\/div>\n+/g, "</div>");

  // Headings. `#` through `######`, collapsed onto three visual levels — a
  // chat bubble has no use for six, and the report only writes two.
  //
  // The tags start at h3 because a message is nested inside a page that owns
  // its own h1/h2; the CLASS carries the visual level. Trailing newlines are
  // eaten with the match: a heading is a block and doesn't want a <br> after it.
  t = t.replace(/(?:^|\n)[ \t]*(#{1,6})[ \t]+([^\n]+?)[ \t]*#*[ \t]*(?:\n+|$)/g, (_m, hashes, text) => {
    const level = Math.min(hashes.length, 3);
    const tag = ["h3", "h4", "h5"][level - 1];
    return `<${tag} class="familiar-md-h familiar-md-h${level}">${text}</${tag}>`;
  });

  // Bullet lists, grouped BEFORE newlines become <br>: a <ul> brings its own
  // line breaks, and leaving the surrounding ones in stacks a blank gap on
  // either side of every list.
  // A heading eats the newline after it, so a list can also start right at one.
  t = t.replace(/(?:^|\n|(?<=<\/h[345]>))((?:[ \t]*[-•][ \t]+[^\n]*(?:\n|$))+)/g, (_m, block) => {
    const items = block
      .trimEnd()
      .split("\n")
      .map((line) => `<li>${line.replace(/^[ \t]*[-•][ \t]+/, "")}</li>`)
      .join("");
    return `<ul class="familiar-md-list">${items}</ul>`;
  });
  t = t.replace(/<\/ul>\n+/g, "</ul>");
  // A drawer is a block, so the line breaks either side of it go with it.
  t = t.replace(/\n*(@DRAWER@\d+@DRAWER@)\n*/g, "$1");
  t = t.replace(/\n/g, "<br>");
  t = t.replace(/@DRAWER@(\d+)@DRAWER@/g, (_m, i) => drawer(stash[Number(i)]));
  t = t.replace(/@FENCE@(\d+)@FENCE@/g, (_m, i) => {
    const b = stash[Number(i)];
    return `<pre class="familiar-md-code"><code>${escapeHtml(b.code)}</code></pre>`;
  });
  t = t.replace(/@INLINE@(\d+)@INLINE@/g, (_m, i) => {
    const b = stash[Number(i)];
    return `<code class="familiar-md-inline">${escapeHtml(b.code)}</code>`;
  });
  t = t.replace(/@HICON@(\d+)@HICON@/g, (_m, i) => iconSpan(stash[Number(i)].ref));
  t = t.replace(/@LINK@(\d+)@LINK@/g, (_m, i) => anchor(stash[Number(i)]));
  t = t.replace(/@IMG@(\d+)@IMG@/g, (_m, i) => image(stash[Number(i)]));
  return t;
}

// One LINE of markdown, for the places that are not a message body: the receipt
// under a ticked row, a talent-argument preview. Bold, emphasis, links and icon
// refs — what those lines actually carry — and none of the block constructs. A
// receipt opening with a dash must not become a bullet list inside a checkbox
// label, and a stray newline must not become a <br> in the middle of a row.
//
// Receipts started carrying links when a logged job note began pointing at the
// row it wrote. Rendered as textContent, "Logged **Rejected** on [Corporate
// Tools](https://...)" arrived exactly as written — which is worse than no
// link, because the address is now in front of the person, twice the length of
// the words, and still not clickable.
export function renderInline(raw) {
  const stash = [];
  let t = String(raw ?? "");
  // Icons before links, or `[hicon Fae]` followed by a parenthetical reads as a
  // markdown link — the same ordering renderMarkdown documents.
  t = t.replace(ICON_REF_RX, (_m, id, tabler, name) => {
    const ref = id ? `hicon:${id}` : (tabler || name).trim();
    return `@HICON@${stash.push({ kind: "hicon", ref }) - 1}@HICON@`;
  });
  const stashLink = (url, text, map) => {
    if (!SAFE_URL.test(url)) return null;
    return `@LINK@${stash.push({ kind: "link", url, text, map }) - 1}@LINK@`;
  };
  t = t.replace(/\[([^\]\n]+)\]\(([^)\s]+)\)/g, (m, text, url) => stashLink(url, text) ?? m);
  t = t.replace(/(^|[\s(])(https?:\/\/[^\s<>"')\]]+)/g, (m, pre, url) => {
    const trimmed = url.replace(TRAILING_PUNCT, "");
    const token = stashLink(trimmed, trimmed);
    return token ? `${pre}${token}${url.slice(trimmed.length)}` : m;
  });
  t = t.replace(ADDRESS_RX, (m) =>
    m.length > ADDRESS_MAX ? m : (stashLink(mapsUrl(m), m, true) ?? m),
  );
  t = escapeHtml(t);
  t = t.replace(/\*\*([^*\n]+)\*\*/g, "<strong>$1</strong>");
  t = t.replace(/(^|[^*])\*([^*\n]+)\*(?!\*)/g, "$1<em>$2</em>");
  t = t.replace(/@HICON@(\d+)@HICON@/g, (_m, i) => iconSpan(stash[Number(i)].ref));
  t = t.replace(/@LINK@(\d+)@LINK@/g, (_m, i) => anchor(stash[Number(i)]));
  return t;
}

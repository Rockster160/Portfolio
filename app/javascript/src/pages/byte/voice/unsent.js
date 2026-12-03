// Lines of notes taken out loud that the server hasn't confirmed yet. Each is
// kept here, in the order said, from the moment it's heard until its save is
// answered, so no signal, a server mid-deploy or a reload costs nothing: the
// next save, the page coming back online, or the next page load sends them.
//
// Kept in the browser's storage when there is any, and in memory either way,
// so a private window still keeps them for as long as the page is open. The
// server knows each by its `line` id, so one sent twice is kept once.

const KEY = "byte-voice-notes-unsent";

// Waits between tries of one line before leaving it for later.
const RETRY_MS = [1000, 3000];

function load() {
  try {
    const saved = JSON.parse(localStorage.getItem(KEY) || "[]");
    return Array.isArray(saved) ? saved : [];
  } catch (e) {
    return [];
  }
}

let lines = load();

function write(next) {
  lines = next;
  try {
    if (lines.length) localStorage.setItem(KEY, JSON.stringify(lines));
    else localStorage.removeItem(KEY);
  } catch (e) {}
}

export function unsentLines() {
  return lines.slice();
}

// `entry` is what the save sends: { line, session, conversation_id, text,
// runs, style, at }.
export function keepLine(entry) {
  write([...lines, entry]);
}

// "Scratch that" before the last line ever reached the server: it's dropped
// here instead. The entry taken back, or null when the session has none.
export function takeBackLine(session) {
  const index = lines.map((entry) => entry.session).lastIndexOf(session);
  if (index < 0) return null;

  const entry = lines[index];
  write(lines.filter((_, at) => at !== index));
  return entry;
}

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

// Sends what's kept, oldest first. Stops at the first line that won't go, so
// they always arrive in the order said. True when nothing is left.
export async function sendUnsent(add, { retryMs = RETRY_MS } = {}) {
  for (const entry of lines.slice()) {
    let sent = false;
    for (let attempt = 0; attempt <= retryMs.length && !sent; attempt++) {
      if (attempt) await sleep(retryMs[attempt - 1]);
      try {
        await add(entry);
        sent = true;
      } catch (e) {
        // Nowhere to keep it at all (no Buddy thread left): trying again
        // can't change that, and it would hold up every line after it.
        sent = e?.status === 404;
      }
    }
    if (!sent) return false;

    write(lines.filter((kept) => kept.line !== entry.line));
  }
  return true;
}

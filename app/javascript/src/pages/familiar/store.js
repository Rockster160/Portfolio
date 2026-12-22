// localStorage-backed per-conversation message history cache. Persists
// every message broadcast by the server so an offline / cold-open reload
// can render the thread instantly from cache.
//
// Keyed by conversation id — switching conversations swaps the entire
// working set without touching the others' caches.

const KEY_PREFIX = "familiar:messages:v2:";
const MAX_HISTORY = 50;

function keyFor(convId) { return `${KEY_PREFIX}${convId}`; }

export function loadMessages(convId) {
  if (convId == null) return [];
  try {
    const raw = JSON.parse(localStorage.getItem(keyFor(convId)) || "null");
    if (Array.isArray(raw)) return raw;
  } catch (e) {}
  return [];
}

export function persistMessages(convId, list) {
  if (convId == null) return;
  const trimmed = Array.isArray(list) ? list.slice(-MAX_HISTORY) : [];
  try {
    localStorage.setItem(keyFor(convId), JSON.stringify(trimmed));
  } catch (e) {
    // quota exceeded — swallow; next persist may succeed after trim
  }
}

// Upsert (by id) into an in-lore list and re-persist. Returns the
// mutated list for chaining.
export function upsertPersisted(convId, list, message) {
  const idx = list.findIndex((m) => String(m.id) === String(message.id));
  if (idx >= 0) list[idx] = message;
  else list.push(message);
  persistMessages(convId, list);
  return list;
}

// Whether a message is from further back than anything in the list: an old card
// repainted because it was answered, not something new. Keeping it would leave a
// hole between it and the rest, with nothing to say messages are missing there.
export function olderThanLoaded(list, message) {
  if (!list.length || list.some((m) => String(m.id) === String(message.id))) return false;

  const at = Date.parse(message.created_at);
  return list.every((m) => at < Date.parse(m.created_at));
}

export function clearPersisted(convId) {
  if (convId == null) return;
  try { localStorage.removeItem(keyFor(convId)); } catch (e) {}
}

// Remove a single message from the in-lore list + re-persist.
// Used when the server deletes a bubble (e.g. Familiar replied with only
// a side-effect marker and no visible prose). Returns the mutated list.
export function removePersisted(convId, list, messageId) {
  const idx = list.findIndex((m) => String(m.id) === String(messageId));
  if (idx < 0) return list;
  list.splice(idx, 1);
  persistMessages(convId, list);
  return list;
}

// Wipe every per-conversation cache (used by /clear meta command).
export function clearAllPersisted() {
  try {
    Object.keys(localStorage)
      .filter((k) => k.startsWith(KEY_PREFIX))
      .forEach((k) => localStorage.removeItem(k));
  } catch (e) {}
}

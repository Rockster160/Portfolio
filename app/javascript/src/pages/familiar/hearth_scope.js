// A hearth watches groups (its chore_tags) and shows only the things in those
// groups — chores, rituals and credit buttons do this server-side already.
// The feeds from Arcana (status rings, sounds, standing omens) are scoped the
// same way: each carries its own groups, and a hearth shows it only when they
// overlap what the hearth watches. The overlap is "any", case-insensitive, like
// the chore hearth's.
//
// The deliberate default: a feed with NO groups matches NO hearth. Nothing
// leaks onto every hearth — a thing is shown only where it was aimed.

// The groups this hearth watches, lower-cased for matching. [] off a hearth.
export function hearthTags(app) {
  try {
    return JSON.parse(app?.dataset?.hearthTags || "[]").map((t) => String(t).toLowerCase());
  } catch (e) {
    return [];
  }
}

// Normalise a feed's groups, which may arrive as an array or a comma string.
function normGroups(value) {
  if (Array.isArray(value)) return value.map((g) => String(g).toLowerCase());
  if (typeof value === "string") {
    return value.split(",").map((g) => g.trim().toLowerCase()).filter(Boolean);
  }
  return [];
}

// Does a feed aimed at `feedGroups` belong on a hearth watching `tags`?
export function groupsOverlap(feedGroups, tags) {
  const groups = normGroups(feedGroups);
  if (groups.length === 0 || !Array.isArray(tags) || tags.length === 0) return false;
  const watched = new Set(tags);
  return groups.some((g) => watched.has(g));
}

// The user who OWNS this hearth, which is who its feeds have to belong to — not
// whoever is looking at it. A shared hearth stays its owner's, so it keeps the
// owner's feeds when a housemate opens it; a hearth the housemate owns,
// watching the same group name, never picks the owner's feeds up. [] off a hearth.
export function hearthOwnerId(app) {
  const raw = app?.dataset?.hearthOwnerId;
  const n = raw == null || raw === "" ? NaN : parseInt(raw, 10);
  return Number.isNaN(n) ? null : n;
}

// Does a feed stamped with `feedOwnerId` belong on a hearth owned by `hearthOwner`?
// An unstamped feed (no owner) and a hearth with no known owner both fall back to
// the group match alone, so nothing that isn't about ownership changes.
export function feedOwnerMatches(feedOwnerId, hearthOwner) {
  if (feedOwnerId == null || hearthOwner == null) return true;
  return Number(feedOwnerId) === Number(hearthOwner);
}

// The newest item of a connected list still open at `priority` (Familiar::HearthList
// sets it), or null. Newest is highest `rank`, the list's own order.
export function newestListItem(items, priority) {
  return (items || [])
    .filter((item) => item && item.kind === "list" && !item.checked && item.priority === priority)
    .sort((a, b) => Number(b.rank) - Number(a.rank))[0] || null;
}

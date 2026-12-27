// How many people are coming to an event, waiting to answer, and not coming,
// as a small colored icon and number for each, that every view puts on its events. Reads the
// `attendees` in an item's presentation_attrs. Whoever asked isn't counted:
// it's about the people who were asked.

const ICONS = { accepted: "fa-check", waiting: "fa-clock-o", declined: "fa-times" };
const LABELS = { accepted: "going", waiting: "waiting", declined: "can't go" };

function parse(value) {
  if (Array.isArray(value)) return value;
  try { return JSON.parse(value || "[]") || []; }
  catch (_) { return []; }
}

// null when nobody was asked.
function counts(attrs) {
  const asked = parse(attrs?.attendees).filter((person) => person && !person.organizer);
  if (!asked.length) return null;
  const tally = { accepted: 0, waiting: 0, declined: 0 };
  asked.forEach((person) => {
    const status = person.response_status;
    tally[status === "accepted" || status === "declined" ? status : "waiting"] += 1;
  });
  return tally;
}

function describe(tally) {
  return Object.keys(LABELS).filter((key) => tally[key] > 0).map((key) => `${tally[key]} ${LABELS[key]}`).join(", ");
}

function build(attrs) {
  const tally = counts(attrs);
  if (!tally) return null;
  const node = document.createElement("span");
  node.className = "agenda-attendance";
  node.title = describe(tally);
  node.setAttribute("aria-label", node.title);
  Object.keys(LABELS).filter((key) => tally[key] > 0).forEach((key) => {
    const part = document.createElement("b");
    part.className = `is-${key}`;
    const icon = document.createElement("i");
    icon.className = `fa ${ICONS[key]}`;
    part.append(icon, String(tally[key]));
    node.append(part);
  });
  return node;
}

// Keeps `parent`'s count in step with the item, adding, changing or removing it.
function patch(parent, attrs) {
  if (!parent) return;
  const drawn = Array.from(parent.children).find((child) => child.classList.contains("agenda-attendance"));
  const next = build(attrs);
  if (!next) { drawn?.remove(); return; }
  if (!drawn) parent.appendChild(next);
  else if (drawn.outerHTML !== next.outerHTML) drawn.replaceWith(next);
}

const AgendaAttendance = { counts, describe, build, patch };

if (typeof module !== "undefined" && module.exports) module.exports = AgendaAttendance;
if (typeof window !== "undefined") window.AgendaAttendance = AgendaAttendance;

// Puts the text colors AgendaInk (Ruby) worked out for an event's calendar on
// its node, as custom properties for the stylesheet to pick from. The server
// sends them as one space-separated string, in this order.

const NAMES = [
  "fill", "fill-going", "fill-waiting", "fill-declined",
  "light", "light-going", "light-waiting", "light-declined",
  "dark", "dark-going", "dark-waiting", "dark-declined",
];

// `check` is what reads on the event's own color, which its checkbox fills with.
function paint(node, inks, check) {
  if (!node) return;
  const colors = String(inks || "").split(" ");
  NAMES.forEach((name, index) => set(node, `--ink-${name}`, colors[index]));
  set(node, "--ink-check", check);
}

function set(node, property, value) {
  if (!value) node.style.removeProperty(property);
  else if (node.style.getPropertyValue(property) !== value) node.style.setProperty(property, value);
}

const AgendaInk = { NAMES, paint };

if (typeof module !== "undefined" && module.exports) module.exports = AgendaInk;
if (typeof window !== "undefined") window.AgendaInk = AgendaInk;

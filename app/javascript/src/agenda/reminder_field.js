// The "Remind me" picker (agenda_items/_reminder_field): a line for each
// reminder, with a list of set times and a box for any other, read the same way
// as every duration box on the site. The first line can also be their default,
// or none, which stand alone.
//
// Each reminder is a number of minutes before the start, or "leave-10" for
// before they have to leave and "end-10" for before it ends (AgendaReminder).
//
//   const field = bindReminderField(el, { onChange: (minutes) => {}, travels: () => true });
//   field.set({ minutes: [30, "leave-10"], own: true })  // own: false shows it as their default
//   field.value()                                        // a list, empty for none, or "default"
//   field.refresh()                                      // `travels` may answer differently now
import { parseDurationMinutes, formatDurationHint } from "../support/parse_duration";

// The longest the server takes (AgendaReminder::MAX_MINUTES).
const MOST_MINUTES = 4 * 7 * 24 * 60;
const DAYS = /(\d+(?:\.\d+)?)\s*(?:days|day|d)(?![a-z])/i;

export function reminderMinutes(text) {
  const days = DAYS.exec(text);
  const rest = parseDurationMinutes(String(text).replace(DAYS, " "));
  if (!days && rest == null) return null;
  return Math.min(Math.round(Number(days?.[1] || 0) * 1440) + (rest || 0), MOST_MINUTES);
}

const ANCHORS = {
  start: { onTime: "when it starts", before: "before" },
  leave: { onTime: "when it's time to leave", before: "before leaving" },
  end:   { onTime: "when it ends", before: "before it ends" },
};

function split(lead) {
  const [, anchor, minutes] = /^(?:(leave|end)-)?(\d+)$/.exec(String(lead)) || [];
  return { anchor: anchor || "start", minutes: Number(minutes || 0) };
}

function join(anchor, minutes) {
  return anchor === "start" ? minutes : `${anchor}-${minutes}`;
}

function lengthOf(minutes) {
  if (minutes && minutes % 1440 === 0) return `${minutes / 1440} day${minutes === 1440 ? "" : "s"}`;
  if (minutes && minutes % 60 === 0) return `${minutes / 60} hour${minutes === 60 ? "" : "s"}`;
  if (minutes > 60) return `${Math.floor(minutes / 60)}h ${minutes % 60}m`;
  return `${minutes} minute${minutes === 1 ? "" : "s"}`;
}

function labelFor(lead) {
  const { anchor, minutes } = split(lead);
  return minutes === 0 ? ANCHORS[anchor].onTime : `${lengthOf(minutes)} ${ANCHORS[anchor].before}`;
}

// The order the server keeps them in, so the same set always reads the same.
function inOrder(leads) {
  const place = (lead) => Object.keys(ANCHORS).indexOf(split(lead).anchor);
  return Array.from(new Set(leads)).sort((a, b) => place(a) - place(b) || split(a).minutes - split(b).minutes);
}

export function reminderLabel(minutes) {
  return minutes.map(labelFor).join(", ") || "none";
}

// What "Add another" starts on: the first of these not already there.
const NEXT = [30, 60, 1440, 10, 0, 120, 2880, 15, 5];

export function bindReminderField(root, { onChange, defaultMinutes, travels = () => true } = {}) {
  const field = root?.querySelector("[data-reminder-field]");
  if (!field) return null;
  const lines = field.querySelector("[data-reminder-lines]");
  const add = field.querySelector("[data-reminder-add]");
  const template = field.querySelector("template[data-reminder-line]");
  const most = Number(field.dataset.most);
  let shown = null;

  const all = () => Array.from(lines.children);
  const selectOf = (line) => line.querySelector("[data-reminder-select]");
  const typedOf = (line) => line.querySelector("[data-reminder-typed]");
  const anchorOf = (line) => line.querySelector("[data-reminder-anchor]");

  function minutesOf(line) {
    const picked = selectOf(line).value;
    if (picked !== "custom") return /^\d+$/.test(picked) ? Number(picked) : picked;
    const minutes = reminderMinutes(typedOf(line).value);
    return minutes == null ? null : join(anchorOf(line).value, minutes);
  }

  function value() {
    const first = selectOf(all()[0]).value;
    if (first === "default") return "default";
    if (first === "none") return [];
    const minutes = all().map(minutesOf).filter((ahead) => ahead != null);
    // Only an "Other" with nothing typed yet: still what it was.
    if (!minutes.length) return shown.own ? shown.minutes : "default";
    return inOrder(minutes);
  }

  // The first line alone can be the default or none, and only a line with others can be removed.
  // Leaving is only offered for somewhere they travel to, though one already picked stays.
  function tidy() {
    const drawn = all();
    if (!drawn.length) return;
    const leaving = travels();
    lines.querySelectorAll('option[value^="leave"]').forEach((option) => {
      option.hidden = option.disabled = !leaving && !option.selected;
    });
    const alone = ["default", "none"].includes(selectOf(drawn[0]).value);
    drawn.forEach((line) => {
      selectOf(line).querySelectorAll("[data-first-only]").forEach((option) => {
        option.hidden = option.disabled = drawn.length > 1;
      });
      line.querySelector("[data-reminder-remove]").hidden = drawn.length < 2;
    });
    add.hidden = drawn.length >= most || (alone && selectOf(drawn[0]).value === "none");
  }

  function hint(line) {
    const minutes = reminderMinutes(typedOf(line).value);
    line.querySelector("[data-reminder-hint]").textContent = minutes == null ? "" : formatDurationHint(minutes);
  }

  function changed() {
    tidy();
    onChange?.(value());
  }

  // `pick` is minutes, "default" or "none".
  function draw(pick) {
    const line = template.content.firstElementChild.cloneNode(true);
    const select = selectOf(line);
    const typed = typedOf(line);
    const other = line.querySelector("[data-reminder-other]");
    const byDefault = select.querySelector('option[value="default"]');
    if (byDefault && defaultMinutes) byDefault.textContent = `Default (${reminderLabel(defaultMinutes())})`;
    const listed = Array.from(select.options).some((option) => option.value === String(pick));
    select.value = listed ? String(pick) : "custom";
    other.classList.toggle("hidden", listed);
    if (!listed) {
      typed.value = lengthOf(split(pick).minutes);
      anchorOf(line).value = split(pick).anchor;
    }
    hint(line);

    select.addEventListener("change", () => {
      const custom = select.value === "custom";
      other.classList.toggle("hidden", !custom);
      if (custom) {
        typed.value = "";
        hint(line);
        tidy();
        typed.focus();
        return;
      }
      changed();
    });
    typed.addEventListener("input", () => hint(line));
    [typed, anchorOf(line)].forEach((input) => {
      input.addEventListener("change", () => { if (minutesOf(line) != null) changed(); });
    });
    typed.addEventListener("keydown", (event) => {
      if (event.key !== "Enter" || !onChange) return;
      event.preventDefault();
      typed.blur();
    });
    line.querySelector("[data-reminder-remove]").addEventListener("click", () => {
      line.remove();
      changed();
    });
    return line;
  }

  add.addEventListener("click", () => {
    let minutes = value();
    // Adding to the default makes the event's own out of it.
    if (minutes === "default") {
      minutes = defaultMinutes?.() || [];
      lines.replaceChildren(...minutes.map(draw));
    }
    lines.append(draw(NEXT.find((ahead) => !minutes.includes(ahead))));
    changed();
  });

  return {
    value,
    refresh: tidy,
    set({ minutes, own }) {
      const next = { minutes, own: !!own };
      // Drawing the same thing again would close the box someone is typing in.
      if (lines.children.length && field.contains(document.activeElement) && JSON.stringify(next) === JSON.stringify(shown)) return;
      shown = next;
      const picks = own || !template.content.querySelector('option[value="default"]') ? minutes : ["default"];
      lines.replaceChildren(...(picks.length ? picks : ["none"]).map(draw));
      tidy();
    },
  };
}

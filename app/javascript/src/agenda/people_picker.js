// Picking people by name. Whoever is picked shows as a chip with an × ahead of
// the box; typing narrows the list, which is already on the device, so nothing
// waits on the network. Enter, or a tap, picks the top match.
//
//   const picker = createPeoplePicker({
//     people:      () => [{ id, name, username, detail }],
//     placeholder: "Invite someone",
//     single:      false,          // true keeps one pick at a time
//     typed:       "username or email", // allow someone who isn't listed, by this
//     onPick:      (person) => {},  // return false to not keep it as a chip
//     onChange:    (picked) => {},
//   });
//   picker.value()  // [{ id, name }] and, for someone typed in, [{ address }]

const MOST_SHOWN = 8;

function matches(person, words) {
  const text = `${person.name || ""} ${person.username || ""} ${person.detail || ""}`.toLowerCase();
  return words.every((word) => text.includes(word));
}

// Names that start with what was typed come before ones that only hold it.
export function searchPeople(people, typed, taken=[]) {
  const query = String(typed || "").trim().toLowerCase();
  const words = query.split(/\s+/).filter(Boolean);
  const gone = new Set(taken.map(String));
  const found = people.filter((person) => !gone.has(String(person.id)) && matches(person, words));
  const starts = (person) => (String(person.name || "").toLowerCase().startsWith(query) ? 0 : 1);
  return found.map((person, index) => ({ person, index }))
    .sort((a, b) => starts(a.person) - starts(b.person) || a.index - b.index)
    .map(({ person }) => person);
}

function element(tag, className, text) {
  const node = document.createElement(tag);
  node.className = className;
  if (text != null) node.textContent = text;
  return node;
}

export function createPeoplePicker(options) {
  const { people, placeholder = "Search", single = false, typed = "", onPick, onChange } = options;
  let picked = [];

  const root = element("div", "people-picker");
  const box = element("div", "people-picker-box");
  const input = element("input", "people-picker-input");
  input.type = "text";
  input.placeholder = placeholder;
  input.autocomplete = "off";
  input.setAttribute("autocapitalize", "off");
  input.setAttribute("autocorrect", "off");
  input.spellcheck = false;
  input.setAttribute("aria-label", placeholder);
  const list = element("ul", "people-picker-list hidden");
  list.setAttribute("role", "listbox");
  box.append(input);
  root.append(box, list);

  let shown = [];
  let at = 0;
  let pressing = false;
  document.addEventListener("mousedown", () => { pressing = true; }, true);
  document.addEventListener("mouseup", () => { pressing = false; }, true);

  function drawChips() {
    box.querySelectorAll(".people-picker-chip").forEach((chip) => chip.remove());
    picked.forEach((person) => {
      const label = person.name || person.address;
      const chip = element("span", "people-picker-chip", label);
      const remove = element("button", "people-picker-remove", "×");
      remove.type = "button";
      remove.setAttribute("aria-label", `Remove ${label}`);
      remove.addEventListener("click", (event) => {
        event.stopPropagation();
        picked = picked.filter((other) => other !== person);
        drawChips();
        onChange?.(picked);
      });
      chip.append(remove);
      box.insertBefore(chip, input);
    });
    input.classList.toggle("hidden", single && picked.length > 0);
  }

  function pick(person) {
    input.value = "";
    if (onPick?.(person) !== false) {
      picked = single ? [person] : picked.concat([person]);
      drawChips();
      onChange?.(picked);
    }
    if (!single) input.focus();
    close();
  }

  function close() {
    list.classList.add("hidden");
  }

  // The names take up room in the form, so putting them away moves everything under them. A press
  // on a button down there takes the focus first, and with the names gone by the time it's let go,
  // it would land on whatever moved into its place. They stay until the press is over.
  function closeAfterPress() {
    if (!pressing) return close();
    document.addEventListener("mouseup", () => {
      setTimeout(() => { if (document.activeElement !== input) close(); }, 0);
    }, { capture: true, once: true });
  }

  function draw() {
    const text = input.value.trim();
    const open = document.activeElement === input;
    shown = searchPeople(people() || [], text, picked.map((person) => person.id).filter(Boolean)).slice(0, MOST_SHOWN);
    const exact = shown.some((person) => [person.name, person.username, person.detail].some((name) => (
      String(name || "").toLowerCase() === text.toLowerCase()
    )));
    const rows = shown.map((person) => ({ person, label: person.name, detail: person.detail }));
    if (typed && text && !exact) rows.push({ person: { address: text }, label: `"${text}"`, detail: typed });
    at = Math.min(at, Math.max(rows.length - 1, 0));
    list.replaceChildren(...rows.map((row, index) => {
      const item = element("li", "people-picker-option");
      item.setAttribute("role", "option");
      item.classList.toggle("is-at", index === at);
      item.append(element("span", "people-picker-name", row.label));
      if (row.detail) item.append(element("span", "people-picker-detail", row.detail));
      item.addEventListener("click", (event) => {
        event.stopPropagation();
        pick(row.person);
      });
      return item;
    }));
    list.pickables = rows.map((row) => row.person);
    list.classList.toggle("hidden", !open || rows.length === 0);
  }

  // Keeps the box focused through a press on the list: losing focus hides the list, and the
  // click then lands on nothing. It has to be mousedown, since iOS moves focus on it even when
  // pointerdown was prevented.
  list.addEventListener("mousedown", (event) => event.preventDefault());
  input.addEventListener("input", () => { at = 0; draw(); });
  input.addEventListener("focus", draw);
  // Picking someone puts the names away with the box still focused, so a tap brings them back.
  input.addEventListener("click", draw);
  input.addEventListener("blur", closeAfterPress);
  input.addEventListener("keydown", (event) => {
    const rows = list.pickables || [];
    if (event.key === "Enter") {
      // Enter with nothing typed belongs to the form around it.
      if (!input.value.trim() || !rows.length) return;
      event.preventDefault();
      event.stopPropagation();
      pick(rows[at]);
    } else if (event.key === "ArrowDown" || event.key === "ArrowUp") {
      if (!rows.length) return;
      event.preventDefault();
      at = (at + (event.key === "ArrowDown" ? 1 : rows.length - 1)) % rows.length;
      draw();
    } else if (event.key === "Escape") {
      // The first Escape puts the names away; the next one closes what the field is in.
      if (!list.classList.contains("hidden")) event.stopPropagation();
      close();
    } else if (event.key === "Backspace" && !input.value && picked.length) {
      picked = picked.slice(0, -1);
      drawChips();
      onChange?.(picked);
      draw();
    }
  });

  return {
    el: root,
    input,
    // What's been typed and not picked counts, where typing someone in is allowed.
    value() {
      const left = input.value.trim();
      if (!left || !typed || (single && picked.length)) return picked.slice();
      const known = (people() || []).find((person) => [person.name, person.username].some((name) => (
        String(name || "").toLowerCase() === left.toLowerCase()
      )));
      return picked.concat([known || { address: left }]);
    },
    set(next) {
      picked = next.slice();
      input.value = "";
      drawChips();
      close();
    },
    refresh() { if (document.activeElement === input) draw(); },
  };
}

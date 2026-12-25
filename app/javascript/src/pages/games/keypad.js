import { draftText, parseAmounts, pressAmountKey, sumText, totalOf } from "../../support/amounts";

// A phone-sized number pad, so typing a value never summons the system
// keyboard (which shoves the sheet around and hides half the screen).
// Returns the HTML; `wireKeypad` keeps the display in sync and calls
// onSubmit(number) from the go key.
export function keypadHtml({ goLabel = "Record", placeholder = "Type a number" } = {}) {
  return `
    <div class="games-keypad-display is-empty games-num" data-display data-placeholder="${placeholder}">${placeholder}</div>
    <div class="games-keypad">
      ${[1, 2, 3, 4, 5, 6, 7, 8, 9].map((n) => `<button type="button" data-key="${n}">${n}</button>`).join("")}
      <button type="button" data-key="clear">C</button>
      <button type="button" data-key="0">0</button>
      <button type="button" data-key="back" aria-label="Delete">⌫</button>
    </div>
    <button type="button" class="games-btn games-btn-primary games-btn-block games-btn-lg" data-key="go" style="margin-top:10px" disabled>${goLabel}</button>
  `;
}

export function wireKeypad(root, onSubmit) {
  let text = "";
  const display = root.querySelector("[data-display]");
  const go = root.querySelector('[data-key="go"]');

  function show() {
    const empty = text === "";
    display.classList.toggle("is-empty", empty);
    display.textContent = empty ? display.dataset.placeholder : text;
    go.disabled = empty;
  }

  root.querySelectorAll("[data-key]").forEach((btn) => {
    btn.addEventListener("click", () => {
      const key = btn.dataset.key;
      if (key === "go") {
        const n = parseInt(text, 10);
        if (!Number.isNaN(n)) onSubmit(n);
        return;
      }
      if (key === "back") text = text.slice(0, -1);
      else if (key === "clear") text = "";
      else if (text.length < 5) text = (text === "0" ? "" : text) + key;
      show();
    });
  });
  show();
}

// The pad for adding points: several numbers in one go, joined by + and −.
// The whole string stays up, with what it does to the total under it, and
// nothing is added until the go key.
export function sumPadHtml() {
  const key = (press, label = press, attrs = "") => `<button type="button" data-key="${press}" ${attrs}>${label}</button>`;
  return `
    <div class="games-keypad-display is-sum is-empty games-num" data-display></div>
    <div class="games-keypad-sum games-num" data-sum></div>
    <div class="games-keypad is-sum">
      ${key(1)}${key(2)}${key(3)}${key("back", "⌫", 'aria-label="Delete"')}
      ${key(4)}${key(5)}${key(6)}${key("-", "−", 'aria-label="Minus"')}
      ${key(7)}${key(8)}${key(9)}${key("+", "+", 'aria-label="Plus" class="is-tall"')}
      ${key("clear", "C")}${key(0, 0, 'class="is-wide"')}
    </div>
    <button type="button" class="games-btn games-btn-primary games-btn-block games-btn-lg" data-key="go" style="margin-top:10px" disabled>Add</button>
  `;
}

// `currentTotal()` is the total the points go onto. Returns `show`, for when
// that changes under the pad (another player picked).
export function wireSumPad(root, { currentTotal, onSubmit }) {
  let text = "";
  const display = root.querySelector("[data-display]");
  const sum = root.querySelector("[data-sum]");
  const go = root.querySelector('[data-key="go"]');

  function show() {
    const amounts = parseAmounts(text);
    const total = totalOf(amounts);
    display.classList.toggle("is-empty", text === "");
    display.textContent = draftText(text) || "Amount";
    sum.textContent = amounts.length ? sumText(currentTotal(), total) : String(currentTotal());
    go.disabled = total === 0;
  }

  root.querySelectorAll("[data-key]").forEach((btn) => {
    btn.addEventListener("click", () => {
      if (btn === go) { onSubmit(totalOf(parseAmounts(text))); return; }
      text = pressAmountKey(text, btn.dataset.key);
      show();
    });
  });
  show();
  return { show };
}

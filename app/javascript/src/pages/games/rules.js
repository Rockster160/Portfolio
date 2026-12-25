// A game's rules - dice, how they're rolled, turn passing, scoring, who wins -
// as one panel. New game sets them before a play, and the play screen's menu
// changes them while it runs, so both draw this same panel.
import { esc } from "./util";

export const DICE_CHOICES = [
  { value: "", label: "None" },
  { value: "1d6", label: "1d6" },
  { value: "2d6", label: "2d6" },
  { value: "1d20", label: "1d20" },
];
const SCORINGS = [
  { value: "individual", label: "Each player" },
  { value: "teams", label: "Teams" },
  { value: "table", label: "One table score" },
];
const WINS = [
  { value: "high", label: "Highest" },
  { value: "low", label: "Lowest" },
  { value: "none", label: "No winner" },
];

export function isStandardDice(dice) {
  return DICE_CHOICES.some((d) => d.value === (dice || ""));
}

export function summarize(s, diceMode) {
  const parts = [];
  if (s.dice) {
    parts.push(`${s.dice}${diceMode === "virtual" ? " rolled in the app" : ""}`);
    if (s.auto_advance === false) parts.push("manual Next");
  } else {
    parts.push("No dice");
  }
  if (s.scoring === "teams") parts.push("teams");
  if (s.scoring === "table") parts.push("one table score");
  if (s.win === "low") parts.push("lowest wins");
  if (s.win === "high" && s.scoring !== "table") parts.push("highest wins");
  if (s.win === "none" && s.scoring !== "table") parts.push("no score");
  if (s.phases?.length) parts.push(`${s.phases.length} phase${s.phases.length === 1 ? "" : "s"}`);
  return parts.join(" · ");
}

function segmented(name, options, value) {
  return `
    <div class="games-segmented" data-seg="${name}">
      ${options.map((o) => `<button type="button" data-v="${esc(o.value)}" aria-pressed="${o.value === value}">${esc(o.label)}</button>`).join("")}
    </div>
  `;
}

// mountRules(container, { settings, diceMode, onChange })
// `settings` is mutated in place; onChange({ settings, diceMode, typedDice })
// fires after every tap, and on each keystroke of a typed die, which may not
// parse yet. `typedDice` is true while Other is picked, when an empty die
// means one is still being typed rather than no dice.
export function mountRules(container, opts) {
  const s = opts.settings;
  let diceMode = opts.diceMode || "manual";
  let diceOther = !!s.dice && !isStandardDice(s.dice);

  function changed() {
    opts.onChange({ settings: s, diceMode, typedDice: diceOther });
  }

  function draw() {
    const standard = !diceOther && isStandardDice(s.dice);
    const diceValue = standard ? (s.dice || "") : "other";
    container.innerHTML = `
      <div class="games-settings-panel">
        <div>
          <div class="games-setting-label">Dice rolled each turn</div>
          ${segmented("dice", [...DICE_CHOICES, { value: "other", label: "Other" }], diceValue)}
          <input type="text" class="games-dice-other" data-dice-other value="${standard ? "" : esc(s.dice)}"
            placeholder="e.g. 3d6 or 1d8" autocomplete="off" autocapitalize="off" spellcheck="false" ${standard ? "hidden" : ""}>
        </div>
        ${s.dice ? `
          <div>
            <div class="games-setting-label">Rolling</div>
            ${segmented("mode", [{ value: "manual", label: "Real dice" }, { value: "virtual", label: "Roll in the app" }], diceMode)}
          </div>
          <div class="games-setting-inline">
            <span class="games-setting-text">Next player after each roll<br><span class="games-setting-sub">Turn it off to score before passing the turn</span></span>
            <button type="button" class="games-switch" role="switch" aria-checked="${s.auto_advance !== false}" data-auto aria-label="Next player after each roll"></button>
          </div>
        ` : ""}
        <div>
          <div class="games-setting-label">Scoring</div>
          ${segmented("scoring", SCORINGS, s.scoring || "individual")}
        </div>
        ${s.scoring !== "table" ? `
          <div>
            <div class="games-setting-label">Who wins</div>
            ${segmented("win", WINS, s.win || "high")}
          </div>
        ` : ""}
      </div>
    `;

    container.querySelectorAll("[data-seg]").forEach((seg) => {
      seg.querySelectorAll("[data-v]").forEach((btn) => {
        btn.addEventListener("click", () => {
          const v = btn.dataset.v;
          const key = seg.dataset.seg;
          if (key === "dice") {
            diceOther = v === "other";
            if (diceOther) {
              if (isStandardDice(s.dice)) s.dice = "";
              draw();
              changed();
              container.querySelector("[data-dice-other]").focus();
              return;
            }
            s.dice = v;
          } else if (key === "mode") {
            diceMode = v;
          } else {
            s[key] = v;
          }
          draw();
          changed();
        });
      });
    });
    const other = container.querySelector("[data-dice-other]");
    other.addEventListener("input", (e) => {
      s.dice = e.target.value.trim().toLowerCase().replace(/^d/, "1d");
      changed();
    });
    other.addEventListener("change", draw);
    container.querySelector("[data-auto]")?.addEventListener("click", () => {
      s.auto_advance = !(s.auto_advance !== false);
      draw();
      changed();
    });
  }

  draw();
  return { redraw: draw };
}

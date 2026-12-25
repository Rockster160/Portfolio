// /games/new - pick a game and its rules, then Set up. Picking a saved game
// loads its rules and folds them into a one-line summary; a new name opens
// them so they get set once. Set up saves the rules to the game, creates the
// play over fetch (the play's uuid is minted here), then does a REAL
// navigation to the play, which opens on its setup screen. Players are
// entered there, after the table is set out, since that often decides who
// goes first; the last game's players ride along so that step starts filled.
import { api } from "./api";
import { parseDice } from "./dice";
import { esc, uuid, keepAboveKeyboard, matchesQuery } from "./util";
import { notesHtml, playerCountHtml, playerCountShown } from "./notes_editor";
import { mountRules, summarize } from "./rules";

// Phases and quick point buttons ride along from the game untouched - they're
// edited on the game's settings page, never here.
function settingsFrom(t) {
  return {
    dice: t.dice || "",
    scoring: t.scoring || "individual",
    win: t.win || "high",
    auto_advance: t.auto_advance !== false,
    phases: t.phases || [],
    first_player: t.first_player || "keep",
    score_presets: t.score_presets || [],
  };
}

function boot() {
  const root = document.querySelector("[data-new-game-root]");
  if (!root) return;

  const templates = JSON.parse(root.querySelector("[data-games-templates-json]").textContent || "[]");
  const state = {
    templateId: null,
    settings: { dice: "2d6", scoring: "individual", win: "high", auto_advance: true },
    diceMode: "manual",
    settingsOpen: false,
    players: [],
    setupCount: null,
  };

  const nameInput = root.querySelector("[data-games-template-input]");
  const chipsEl = root.querySelector("[data-games-template-chips]");
  const newHint = root.querySelector("[data-games-new-hint]");
  const settingsEl = root.querySelector("[data-games-settings]");
  const setupEl = root.querySelector("[data-games-setup-notes]");
  const startBtn = root.querySelector("[data-games-start]");
  keepAboveKeyboard(root.querySelector(".games-actionbar"));

  // ---------- game picker ----------

  function exactTemplate(name) {
    const n = name.trim().toLowerCase();
    return n ? templates.find((t) => t.name.toLowerCase() === n) : null;
  }

  // A picked game shows only its own chip (tap it to pick another); with
  // nothing typed, the eight most recently played plus "More"; typing
  // filters across every saved game by name, alias or tag.
  let showAllChips = false;
  function drawChips() {
    const q = nameInput.value.trim().toLowerCase();
    const selected = templates.find((t) => t.id === state.templateId);
    let matches;
    let more = 0;
    if (selected) matches = [selected];
    else if (q) matches = templates.filter((t) => matchesQuery([t.name, ...(t.aliases || []), ...(t.tags || [])], q));
    else {
      matches = showAllChips ? templates : templates.slice(0, 8);
      more = templates.length - matches.length;
    }
    chipsEl.innerHTML = matches.map((t) => `
      <button type="button" class="games-chip" data-template="${t.id}" aria-pressed="${t.id === state.templateId}">
        ${esc(t.name)}${t.id === state.templateId ? " ✕" : ""}
      </button>
    `).join("")
      + (more ? `<button type="button" class="games-chip" data-more>+${more} more</button>` : "")
      + (selected?.setup ? `<a class="games-chip" href="/games/templates/${selected.id}/setup">Setup ›</a>` : "")
      + (selected ? `<a class="games-chip" href="/games/templates/${selected.id}">Settings &amp; stats ›</a>` : "");
    chipsEl.hidden = matches.length === 0 && !more;
    chipsEl.querySelectorAll("[data-template]").forEach((btn) => {
      btn.addEventListener("click", () => {
        const t = templates.find((x) => String(x.id) === btn.dataset.template);
        if (t.id === state.templateId) clearTemplate();
        else selectTemplate(t);
      });
    });
    chipsEl.querySelector("[data-more]")?.addEventListener("click", () => { showAllChips = true; drawChips(); });

    const typed = nameInput.value.trim();
    newHint.hidden = !(typed && !state.templateId);
    newHint.textContent = `New game: "${typed}" - its rules below are saved for next time.`;
  }

  // A game played before starts with the same people, in the same order and
  // colors.
  function fillPlayersFrom(t) {
    state.players = (t?.last_players || []).map((p) => ({ ...p }));
  }

  function selectTemplate(t) {
    state.templateId = t.id;
    state.setupCount = null;
    nameInput.value = t.name;
    state.settings = settingsFrom(t);
    fillPlayersFrom(t);
    state.settingsOpen = false;
    nameInput.blur();
    refresh();
  }

  function clearTemplate() {
    state.templateId = null;
    nameInput.value = "";
    fillPlayersFrom(null);
    refresh();
    nameInput.focus();
  }

  nameInput.addEventListener("input", () => {
    const exact = exactTemplate(nameInput.value);
    if (exact) {
      state.templateId = exact.id;
      state.settings = settingsFrom(exact);
      fillPlayersFrom(exact);
      state.settingsOpen = false;
    } else {
      if (state.templateId) state.settingsOpen = true;
      state.templateId = null;
      if (nameInput.value.trim()) state.settingsOpen = true;
    }
    refresh();
  });
  nameInput.addEventListener("keydown", (e) => {
    if (e.key === "Enter") { e.preventDefault(); nameInput.blur(); }
  });

  // ---------- settings ----------

  function drawSettings() {
    if (!state.settingsOpen) {
      settingsEl.innerHTML = `
        <div class="games-field-label">Rules</div>
        <button type="button" class="games-settings-summary" data-open-settings>
          <span class="games-settings-summary-text">${esc(summarize(state.settings, state.diceMode))}</span>
          <span class="games-settings-summary-edit">Change</span>
        </button>
      `;
      settingsEl.querySelector("[data-open-settings]").addEventListener("click", () => { state.settingsOpen = true; drawSettings(); });
      return;
    }

    settingsEl.innerHTML = '<div class="games-field-label">Rules</div><div data-rules></div>';
    mountRules(settingsEl.querySelector("[data-rules]"), {
      settings: state.settings,
      diceMode: state.diceMode,
      onChange: ({ diceMode }) => {
        state.diceMode = diceMode;
        validate();
      },
    });
  }

  // ---------- setup notes ----------

  // A picked game's setup notes sit under its rules, as they read at the
  // table, so the box can be set out before Set up. Notes that change with
  // the player count start at how many played last time.
  function drawSetupNotes() {
    const notes = templates.find((t) => t.id === state.templateId)?.notes;
    setupEl.hidden = !notes;
    if (!notes) return;

    const count = playerCountShown(notes, { picked: state.setupCount, seated: state.players.length || 2 });
    setupEl.innerHTML = `
      <div class="games-field-label">Setup</div>
      ${playerCountHtml(notes, "setup_notes", count)}
      <div class="games-setup-doc">${notesHtml(notes, "setup_notes", count)}</div>
    `;
    setupEl.querySelectorAll("[data-player-count]").forEach((btn) => {
      btn.addEventListener("click", () => {
        state.setupCount = Number(btn.dataset.playerCount);
        drawSetupNotes();
      });
    });
  }

  // ---------- start ----------

  function validate() {
    const name = nameInput.value.trim();
    const diceOk = !state.settings.dice || !!parseDice(state.settings.dice);
    startBtn.disabled = !name || !diceOk;
    if (!name) startBtn.textContent = "Pick a game";
    else if (!diceOk) startBtn.textContent = "Dice must look like 2d6";
    else startBtn.textContent = `Set up ${name}`;
  }

  function refresh() {
    drawChips();
    drawSettings();
    drawSetupNotes();
    validate();
  }

  startBtn.addEventListener("click", async () => {
    const errorEl = root.querySelector("[data-games-setup-error]");
    errorEl.hidden = true;
    startBtn.disabled = true;
    startBtn.textContent = "Starting…";

    const name = nameInput.value.trim();
    const settings = { ...state.settings, dice: state.settings.dice || null };
    const clientUuid = uuid();
    try {
      const template = await api.upsertTemplate({ id: state.templateId, name, ...settings, dice: settings.dice || "" });
      const res = await fetch(`/games/plays/${clientUuid}/sync`, {
        method: "POST", credentials: "same-origin",
        headers: { "Content-Type": "application/json", "Accept": "application/json", "X-CSRF-Token": api.csrfToken() },
        body: JSON.stringify({
          play: {
            game_template_id: template.id, name, settings, dice_mode: settings.dice ? state.diceMode : "manual",
            players: state.players,
            setup_started_at: new Date().toISOString(),
          },
        }),
      });
      if (!res.ok) throw new Error(`sync -> ${res.status}`);
      const body = await res.json();
      window.location.href = `/games/plays/${body.play.id}`;
    } catch (e) {
      errorEl.textContent = "Couldn't start - check the connection and tap Set up again.";
      errorEl.hidden = false;
      validate();
    }
  });

  const preselected = templates.find((t) => String(t.id) === root.dataset.preselectedId);
  if (preselected) selectTemplate(preselected);
  else refresh();
}

if (document.readyState === "loading") {
  document.addEventListener("DOMContentLoaded", boot);
} else {
  boot();
}

// The live Play page - /games/plays/:id while a play is active. Pinned to
// the viewport (never scrolls), and every recording action is one tap with
// no confirmation; the undo button is always in the same spot. Recording
// never waits on the network: the store + offline queue take the tap and
// sync behind it. Sheets (score, custom value, edit a roll, menu, players)
// live outside the re-rendered root, so a background redraw never closes one.
import { GameStore } from "./store";
import { makeActions } from "./actions";
import { api } from "./api";
import { flushQueue, loadStoreSnapshot, saveStoreSnapshot, stuckCount } from "./offline_queue";
import { valuesFor, rollDice, parseDice, MAX_GRID_VALUES } from "./dice";
import { textColorFor } from "./colors";
import { openSheet, closeSheet } from "./sheet";
import { keypadHtml, wireKeypad } from "./keypad";
import { mountPlayerEditor } from "./player_editor";
import { pickAndInsertPhoto, wirePhotoPasteAndDrop } from "./setup_photos";
import { parsePhases, phasesText, positionOf, playerIndexAt, advance, pickLead } from "./phases";
import { esc, clock, ago, buzz, localInputValue } from "./util";

const ONE_OFF_DICE = ["d4", "d6", "d8", "d10", "d12", "d20", "2d6", "d100"];
const PIPS = { 1: [4], 2: [0, 8], 3: [0, 4, 8], 4: [0, 2, 6, 8], 5: [0, 2, 4, 6, 8], 6: [0, 2, 3, 5, 6, 8] };

// Fewest empty slots wins; ties prefer 4 columns (thumb-sized on a phone).
function padColumns(count) {
  if (count <= 2) return Math.max(count, 1);
  if (count <= 4) return 2;
  const options = [4, 3, 5].filter((c) => Math.ceil(count / c) <= 6);
  return options.reduce((best, c) => {
    const empty = (c - (count % c)) % c;
    const bestEmpty = (best - (count % best)) % best;
    return empty < bestEmpty ? c : best;
  }, options[0] || 5);
}

function dieHtml(face, sides) {
  if (sides === 6 && PIPS[face]) {
    const on = PIPS[face];
    return `<span class="games-die games-die-pips" aria-label="${face}">${
      Array.from({ length: 9 }, (_, i) => `<i class="${on.includes(i) ? "on" : ""}"></i>`).join("")
    }</span>`;
  }
  return `<span class="games-die games-num">${face}</span>`;
}

function boot() {
  const root = document.querySelector("[data-play-root]");
  if (!root) return;
  const bootstrap = JSON.parse(document.querySelector("#play-bootstrap")?.textContent || "null");
  if (!bootstrap) return;

  const store = new GameStore();
  const cached = loadStoreSnapshot();
  // The device's copy of the play wins, since it can hold moves not yet synced.
  // The notes belong to the game and can change on its own page, so those
  // always come from the server.
  const noteKeys = ["setup_notes", "setup_html", "setup_html_by_players", "order_notes", "order_html", "order_html_by_players"];
  const notes = Object.fromEntries(noteKeys.map((key) => [key, bootstrap[key]]));
  store.activePlay = (cached?.active_play?.client_uuid === bootstrap.client_uuid)
    ? { ...cached.active_play, ...notes }
    : bootstrap;
  store.activePlay.rolls = store.activePlay.rolls || [];
  store.activePlay.scores = store.activePlay.scores || [];
  store.activePlay.action_log = store.activePlay.action_log || [];

  const actions = makeActions({ store });
  const finishUrl = root.dataset.finishUrl;
  const abandonUrl = root.dataset.abandonUrl;
  const indexUrl = root.dataset.indexUrl;
  const ui = { hitValue: null, hitColor: null, freshUuid: null, virtual: null, rolling: false };
  let playerColors = {};

  if ("serviceWorker" in navigator) navigator.serviceWorker.register("/games_worker.js", { scope: "/games" }).catch(() => {});
  api.playerColors().then((colors) => { playerColors = colors || {}; }).catch(() => {});
  holdWakeLock();

  // ---------- derived state ----------

  const play = () => store.activePlay;
  const players = () => play().players || [];
  const settings = () => play().settings || {};
  const dice = () => settings().dice || null;
  const hasDice = () => !!parseDice(dice());
  const autoAdvance = () => hasDice() && settings().auto_advance !== false;
  const scoring = () => settings().scoring || "individual";
  const tracksScore = () => scoring() === "table" || (settings().win || "high") !== "none";
  const current = () => players()[play().current_player_index] || players()[0];
  const nextPlayer = () => players()[(play().current_player_index + 1) % (players().length || 1)];
  const liveScores = () => (play().scores || []).filter((s) => !s.voided_at);
  const inSetup = () => !play().started_at && !!play().setup_started_at;
  const clockStart = () => (inSetup() ? play().setup_started_at : play().started_at);
  const phases = () => settings().phases || [];
  const hasPhases = () => phases().length > 0;
  const phasePos = () => positionOf(play(), phases());
  const inEachPlayerPhase = () => hasPhases() && !!phases()[phasePos().phase]?.laps;

  function totals() {
    const out = {};
    liveScores().forEach((s) => { out[s.player_name] = (out[s.player_name] || 0) + s.delta; });
    return out;
  }

  // Who the score sheet should point at first. With auto-advance on, the
  // card already shows the NEXT roller, but the turn in progress (roll,
  // then build/score) belongs to whoever just rolled.
  function defaultScoreTarget() {
    if (scoring() === "table") return "Table";
    const lastRoll = store.liveRolls().at(-1);
    const person = (autoAdvance() && lastRoll) ? players().find((p) => p.name === lastRoll.player_name) : current();
    if (scoring() === "teams") return person?.team || person?.name;
    return person?.name;
  }

  function scoreTargets() {
    if (scoring() === "table") return [{ key: "Table", label: "Table", color: null }];
    if (scoring() === "teams") {
      const seen = new Map();
      players().forEach((p) => {
        const key = p.team || p.name;
        if (!seen.has(key)) seen.set(key, { key, label: key, color: p.color });
      });
      return [...seen.values()];
    }
    return players().map((p) => ({ key: p.name, label: p.name, color: p.color }));
  }

  // ---------- render ----------

  function render() {
    if (inSetup()) { renderSetup(); return; }
    const p = current();
    const color = p?.color || "#3987e5";
    const fg = textColorFor(color);
    const rolls = store.liveRolls();
    const sums = totals();
    // The scoreboard already shows each total large; the strip only picks the turn there.
    const showStripScores = hasDice() && tracksScore() && scoring() === "individual";
    const unsynced = stuckCount();
    // With phases, Next steps the phase and the phase decides whose turn it is.
    const needsNext = !autoAdvance() && !hasPhases();
    const showThen = !needsNext && players().length > 1 && !hasPhases();
    const kicker = hasDice() ? "Rolling" : (hasPhases() ? (inEachPlayerPhase() ? lapName(phasePos()) : "First player") : "Turn");

    root.innerHTML = `
      <header class="games-play-head">
        <a class="games-icon-btn" href="${indexUrl}" aria-label="All games">‹</a>
        <div class="games-play-title">
          <span class="games-play-name">${esc(play().name)}</span>
          <span class="games-play-meta games-num">
            <span data-clock>${clock(play().started_at)}</span>
            ${hasDice() ? `<span>${rolls.length} roll${rolls.length === 1 ? "" : "s"}</span>` : ""}
          </span>
        </div>
        <button type="button" class="games-sync" data-sync ${unsynced ? "" : "hidden"}>${unsynced} to sync</button>
        <button type="button" class="games-icon-btn" data-menu aria-label="Game menu">⋯</button>
      </header>

      <div class="games-turn">
        <div class="games-turn-card" style="background:${esc(color)};color:${fg}">
          <span class="games-turn-text">
            <span class="games-turn-kicker">${kicker}</span>
            <span class="games-turn-name">${esc(p?.name || "-")}</span>
          </span>
          ${showThen ? `<span class="games-turn-next">then ${esc(nextPlayer()?.name)}</span>` : ""}
        </div>
        ${needsNext && players().length > 1 ? '<button type="button" class="games-turn-next-btn" data-next>Next ›</button>' : ""}
        <button type="button" class="games-undo" data-undo aria-label="Undo">↶<small>Undo</small></button>
      </div>

      ${phaseHtml()}

      ${players().length > 1 ? `
        <div class="games-strip ${players().length > 5 ? "is-crowded" : ""}" role="group" aria-label="Who is rolling">
          ${players().map((pl, i) => `
            <button type="button" class="games-strip-player ${i === play().current_player_index ? "is-current" : ""}"
              data-turn="${i}" style="--player:${esc(pl.color)}">
              <span class="games-strip-name"><span class="games-dot" style="background:${esc(pl.color)}"></span>${esc(pl.name)}</span>
              ${showStripScores ? `<span class="games-strip-score games-num">${sums[pl.name] || 0}</span>` : ""}
            </button>
          `).join("")}
        </div>
      ` : ""}

      ${hasDice() ? recentHtml(rolls) : ""}
      ${hasDice() ? (play().dice_mode === "virtual" ? rollerHtml() : padHtml()) : boardHtml(sums)}
      ${footHtml()}
    `;
    wire();
  }

  // Before the first turn, two tabs: Players (who's playing, in which order,
  // beside the game's notes on how order is decided) and then Setup (the notes
  // on setting out the table). Either is a tap away at any point, since setting
  // out the table can change who sits where. The game clock starts from "Start
  // first turn", so neither counts as playing.
  const NOTES = {
    order_notes: { html: "order_html", byPlayers: "order_html_by_players", placeholder: "How turn order goes and who starts" },
    setup_notes: { html: "setup_html", byPlayers: "setup_html_by_players", placeholder: "Setup notes" },
  };

  // Notes that change with how many are playing come drawn for every count.
  // The one shown is whatever was tapped, else how many are seated.
  function playerCountShown() {
    if (ui.playerCount) return ui.playerCount;
    const counts = Object.keys(play().setup_html_by_players || play().order_html_by_players || {}).map(Number);
    if (!counts.length) return players().length;
    return Math.min(Math.max(players().length, Math.min(...counts)), Math.max(...counts));
  }

  function notesHtml(field) {
    const byPlayers = play()[NOTES[field].byPlayers];
    return byPlayers?.[playerCountShown()] ?? play()[NOTES[field].html];
  }

  function playerCountHtml(field) {
    const byPlayers = play()[NOTES[field].byPlayers];
    if (!byPlayers) return "";
    const shown = playerCountShown();
    return `
      <div class="games-player-count">
        <div class="games-field-label">Players</div>
        <div class="games-segmented" role="group" aria-label="Players">
          ${Object.keys(byPlayers).map((count) => `
            <button type="button" data-player-count="${count}" aria-pressed="${Number(count) === shown}">${count}</button>
          `).join("")}
        </div>
      </div>
    `;
  }

  function renderSetup() {
    const unsynced = stuckCount();
    const tab = ui.setupTab || "players";
    const template = !!play().game_template_id;
    // A game with no setup notes opens straight into writing them, once.
    if (tab === "setup" && !ui.setupOpened) {
      ui.setupOpened = true;
      if (template && !play().setup_notes) startEditing("setup_notes");
    }
    const editing = ui.editing;
    const next = tab === "players"
      ? '<button type="button" class="games-btn games-btn-primary games-setup-go" data-setup-tab="setup">Setup ›</button>'
      : `<button type="button" class="games-btn games-btn-primary games-setup-go" data-setup-start ${players().length ? "" : "disabled"}>Start first turn ›</button>`;
    root.innerHTML = `
      <header class="games-play-head">
        <a class="games-icon-btn" href="${indexUrl}" aria-label="All games">‹</a>
        <div class="games-play-title">
          <span class="games-play-name">${esc(play().name)}</span>
          <span class="games-play-meta games-num"><span>Setting up</span><span data-clock>${clock(clockStart())}</span></span>
        </div>
        <button type="button" class="games-sync" data-sync ${unsynced ? "" : "hidden"}>${unsynced} to sync</button>
        <button type="button" class="games-icon-btn" data-menu aria-label="Game menu">⋯</button>
      </header>
      <div class="games-segmented games-setup-tabs" role="group" aria-label="Setting up">
        ${[["players", "Players"], ["setup", "Setup"]].map(([key, label]) => `
          <button type="button" data-setup-tab="${key}" aria-pressed="${tab === key}">${label}</button>
        `).join("")}
      </div>
      ${editing ? `
        <div class="games-setup-doc games-setup-edit">
          <textarea data-notes-editor class="emoji-autocomplete" spellcheck="true"
            placeholder="${NOTES[editing].placeholder}">${esc(ui.draft)}</textarea>
        </div>
        <div class="games-play-foot">
          <button type="button" class="games-btn" data-notes-photo>Add photo</button>
          <button type="button" class="games-btn" data-notes-done data-submit-shortcut>Done</button>
          ${next}
        </div>
      ` : tab === "players" ? `
        <div class="games-setup-doc">
          ${playerCountHtml("order_notes")}
          ${play().order_html ? `<div class="games-setup-notes">${notesHtml("order_notes")}</div>` : ""}
          <div class="games-field-label">Players in turn order</div>
          <div data-setup-editor></div>
        </div>
        <div class="games-play-foot">
          ${template ? `<button type="button" class="games-btn" data-notes-edit="order_notes">${play().order_notes ? "Edit notes" : "Add notes"}</button>` : ""}
          ${next}
        </div>
      ` : `
        <div class="games-setup-doc">
          ${playerCountHtml("setup_notes")}
          ${notesHtml("setup_notes") || '<p class="games-setup-empty">No setup notes yet.</p>'}
        </div>
        <div class="games-play-foot">
          ${template ? '<button type="button" class="games-btn" data-notes-edit="setup_notes">Edit</button>' : ""}
          ${next}
        </div>
      `}
    `;
    root.querySelector("[data-menu]").addEventListener("click", openMenuSheet);
    root.querySelector("[data-sync]")?.addEventListener("click", async () => { await actions.flushNow(); render(); });
    root.querySelectorAll("[data-setup-tab]").forEach((btn) => {
      btn.addEventListener("click", () => goToSetupTab(btn.dataset.setupTab));
    });
    root.querySelector("[data-notes-edit]")?.addEventListener("click", (e) => {
      startEditing(e.currentTarget.dataset.notesEdit);
      render();
    });
    root.querySelector("[data-notes-done]")?.addEventListener("click", () => goToSetupTab(tab));
    root.querySelector("[data-setup-start]")?.addEventListener("click", startFirstTurn);
    root.querySelectorAll("[data-player-count]").forEach((btn) => {
      btn.addEventListener("click", () => {
        ui.playerCount = Number(btn.dataset.playerCount);
        render();
      });
    });
    if (editing) { wireNotesEditor(); return; }
    if (tab !== "players") return;

    const editor = mountPlayerEditor(root.querySelector("[data-setup-editor]"), {
      players: players().map((p) => ({ ...p })),
      teams: () => scoring() === "teams",
      getPlayerColors: () => playerColors,
      onChange: (list) => { if (list.length) actions.setPlayers(list); },
    });
    if (players().length === 0) editor.focus();
  }

  async function startFirstTurn() {
    if (!(await leaveNotes())) return;
    if (!players().length) { goToSetupTab("players"); return; }
    const startedAt = new Date();
    const minutes = Math.round((startedAt - new Date(play().setup_started_at)) / 60000);
    actions.setStartedAt(startedAt.toISOString());
    buzz();
    render();
    toast(`Setup took ${minutes} min - game on`);
  }

  async function goToSetupTab(tab) {
    if (!(await leaveNotes())) return;
    ui.setupTab = tab;
    render();
  }

  // The notes belong to the game, so what's written while setting up is there
  // next time too. Each pause in typing saves; leaving waits for the last save
  // and stays put if it couldn't land, so nothing typed is lost.
  let savedNotes = null;
  let notesSaving = Promise.resolve(true);
  let notesTimer = null;

  function startEditing(field) {
    ui.editing = field;
    ui.draft = play()[field] || "";
    savedNotes = ui.draft;
  }

  function wireNotesEditor() {
    const textarea = root.querySelector("[data-notes-editor]");
    const photo = root.querySelector("[data-notes-photo]");
    photo.addEventListener("click", () => pickAndInsertPhoto(play().game_template_id, textarea, photo));
    wirePhotoPasteAndDrop(play().game_template_id, textarea, photo);
    textarea.addEventListener("input", () => {
      ui.draft = textarea.value;
      clearTimeout(notesTimer);
      notesTimer = setTimeout(saveNotes, 800);
    });
    if (!ui.draft) textarea.focus();
  }

  function saveNotes() {
    clearTimeout(notesTimer);
    const field = ui.editing;
    const notes = ui.draft;
    if (!field || notes == null || notes === savedNotes) return notesSaving;
    notesSaving = notesSaving.then(async () => {
      try {
        const saved = await api.saveNotes(play().game_template_id, field, notes);
        savedNotes = notes;
        const { html, byPlayers } = NOTES[field];
        store.patchActivePlay({ [field]: saved[field], [html]: saved[html], [byPlayers]: saved[byPlayers] });
        saveStoreSnapshot(store);
        return true;
      } catch (e) {
        toast("Couldn't save - check the connection");
        return false;
      }
    });
    return notesSaving;
  }

  // Resolves false, staying in the editor, when the last save didn't land.
  async function leaveNotes() {
    if (!ui.editing) return true;
    if (!(await saveNotes())) return false;
    ui.editing = null;
    ui.draft = null;
    return true;
  }

  function openSetupNotesSheet() {
    openSheet({
      title: "Setup notes",
      body: [notesHtml("order_notes"), notesHtml("setup_notes")].filter(Boolean).map((html) => `
        <div class="games-sheet-section games-setup-doc">${html}</div>
      `).join(""),
    });
  }

  // Every phase across the top (tap one to jump to it), the current phase's
  // steps below, and Next naming where it goes - a step, a player, a phase,
  // or the next round.
  function phaseHtml() {
    if (!hasPhases()) return "";
    const pos = phasePos();
    const phase = phases()[pos.phase];
    const color = phase.color || "#3987e5";
    return `
      <section class="games-phase" style="--phase:${esc(color)};--phase-fg:${textColorFor(color)}">
        <div class="games-phase-pills" role="group" aria-label="Phases">
          <span class="games-phase-round games-num">R${pos.round}</span>
          ${phases().map((ph, i) => `
            <button type="button" class="games-phase-pill ${i === pos.phase ? "is-current" : ""}" data-phase="${i}"
              style="--pill:${esc(ph.color || "#3987e5")}">
              ${esc(ph.name)}${i === pos.phase && ph.laps > 1 ? ` <span class="games-num">${pos.lap + 1}/${ph.laps}</span>` : ""}
            </button>
          `).join("")}
        </div>
        <div class="games-phase-now">
          <div class="games-phase-steps">
            ${phase.laps ? `<span class="games-phase-who" style="--who:${esc(players()[playerIndexAt(phases(), pos, players().length)]?.color || color)}">${esc(turnLabel(pos))}</span>` : ""}
            ${(phase.steps || []).map((step, i) => `
              <button type="button" class="games-phase-step ${i === pos.step ? "is-current" : ""} ${i < pos.step ? "is-done" : ""}"
                data-step="${i}">${esc(step)}</button>
            `).join("") || `<span class="games-phase-solo">${esc(phase.name)}</span>`}
          </div>
          <button type="button" class="games-phase-next" data-phase-next>
            Next ›<small>${esc(nextPhaseLabel(pos))}</small>
          </button>
        </div>
      </section>
    `;
  }

  function scoreOfPlayer(index) {
    const pl = players()[index];
    const key = scoring() === "teams" ? (pl?.team || pl?.name) : pl?.name;
    return totals()[key] || 0;
  }

  function stepPhase(pos) {
    const n = players().length;
    return advance(phases(), pos, n, (lead) => pickLead(settings().first_player, lead, n, scoreOfPlayer));
  }

  // "Swarm 2" on the second time round the table; just "Swarm" when the
  // phase only goes round once.
  function lapName(pos) {
    const phase = phases()[pos.phase];
    return phase.laps > 1 ? `${phase.name} ${pos.lap + 1}` : phase.name;
  }

  function turnLabel(pos) {
    const who = players()[playerIndexAt(phases(), pos, players().length)];
    return [who?.name, lapName(pos)].filter(Boolean).join(" · ");
  }

  function nextPhaseLabel(pos) {
    const next = stepPhase(pos);
    if (next.round !== pos.round) return `Round ${next.round}`;
    const n = players().length;
    const newTurn = next.phase !== pos.phase || next.lap !== pos.lap || playerIndexAt(phases(), next, n) !== playerIndexAt(phases(), pos, n);
    if (newTurn && phases()[next.phase].laps) return turnLabel(next);
    if (next.phase !== pos.phase) return phases()[next.phase].name;
    return phases()[next.phase].steps?.[next.step] || "";
  }

  function goToPhase(pos) {
    const n = players().length;
    const roundTurned = pos.round !== phasePos().round;
    actions.movePhase(pos, playerIndexAt(phases(), pos, n));
    buzz();
    render();
    if (roundTurned && n > 1) toast(`Round ${pos.round} · ${players()[pos.lead]?.name} first`);
  }

  function recentHtml(rolls) {
    const last = rolls.slice(-3).reverse();
    // Always three rows - empty slots hold the space - so the pad below
    // never shifts as the first rolls come in.
    const placeholders = Array.from({ length: 3 - last.length }, (_, i) => `
      <div class="games-recent-empty" aria-hidden="true">${last.length === 0 && i === 0 ? "No rolls yet" : ""}</div>
    `).join("");
    return `
      <div class="games-recent">
        ${last.map((r) => {
          const pl = players().find((x) => x.name === r.player_name);
          const odd = r.dice && r.dice !== dice() ? r.dice : (r.source === "virtual" ? "🎲" : "");
          return `
            <button type="button" class="games-recent-row ${r.client_uuid === ui.freshUuid ? "is-fresh" : ""}" data-edit="${esc(r.client_uuid)}">
              <span class="games-dot" style="background:${esc(pl?.color || "#888")}"></span>
              <span class="games-recent-name">${esc(r.player_name)}</span>
              ${odd ? `<span class="games-recent-src">${esc(odd)}</span>` : ""}
              <span class="games-recent-value games-num">${r.value}</span>
              <span class="games-recent-ago games-num" data-ago="${esc(r.rolled_at)}">${ago(r.rolled_at)}</span>
            </button>
          `;
        }).join("")}
        ${placeholders}
      </div>
    `;
  }

  function padHtml() {
    const values = valuesFor(dice());
    if (values.length > MAX_GRID_VALUES) {
      return `<div class="games-pad" style="--cols:1"><button type="button" class="games-key games-key-more" data-other>Enter ${esc(dice())} roll</button></div>`;
    }
    return `
      <div class="games-pad" style="--cols:${padColumns(values.length)}">
        ${values.map((v) => `
          <button type="button" class="games-key games-num ${ui.hitValue === v ? "is-hit" : ""}" data-value="${v}"
            ${ui.hitValue === v ? `style="--player:${esc(ui.hitColor)}"` : ""}>${v}</button>
        `).join("")}
      </div>
    `;
  }

  function rollerHtml() {
    const v = ui.virtual;
    const sides = parseDice(dice())?.faces;
    const body = v
      ? `
        <span class="games-roll-hint">${esc(v.player)} rolled</span>
        <span class="games-roll-faces">${v.faces.map((f) => dieHtml(f, v.sides)).join("")}</span>
        ${v.faces.length > 1 ? `<span class="games-roll-total games-num">${v.total}</span>` : ""}
        <span class="games-roll-hint">Tap to roll for ${esc(current()?.name)}</span>
      `
      : `
        <span class="games-roll-faces">${dieHtml(sides === 6 ? 5 : "?", sides)}</span>
        <span class="games-roll-hint">Tap to roll ${esc(dice())} for ${esc(current()?.name)}</span>
      `;
    return `
      <div class="games-roller">
        <button type="button" class="games-roll-btn ${ui.rolling ? "is-rolling" : ""}" data-roll>${body}</button>
      </div>
    `;
  }

  function boardHtml(sums) {
    return `
      <div class="games-board">
        ${players().map((pl, i) => `
          <button type="button" class="games-board-player ${i === play().current_player_index ? "is-current" : ""}"
            data-board="${i}" style="--player:${esc(pl.color)}">
            <span class="games-board-name">${esc(pl.name)}</span>
            ${tracksScore() && scoring() === "individual" ? `<span class="games-board-score games-num">${sums[pl.name] || 0}</span>` : ""}
          </button>
        `).join("")}
      </div>
    `;
  }

  function footHtml() {
    const buttons = [];
    if (hasDice()) buttons.push('<button type="button" class="games-btn" data-other>Other value</button>');
    if (tracksScore()) {
      const label = scoring() === "table" ? `Table · ${totals().Table || 0}` : "+ Score";
      buttons.push(`<button type="button" class="games-btn" data-score>${esc(label)}</button>`);
    }
    if (!hasDice() && !tracksScore()) return "";
    return `<div class="games-play-foot">${buttons.join("")}</div>`;
  }

  // ---------- wiring ----------

  function wire() {
    root.querySelectorAll("[data-value]").forEach((btn) => {
      btn.addEventListener("click", () => recordValue(parseInt(btn.dataset.value, 10), "button"));
    });
    root.querySelector("[data-undo]").addEventListener("click", undo);
    root.querySelector("[data-next]")?.addEventListener("click", () => { actions.advanceTurn(); buzz(); render(); });
    root.querySelectorAll("[data-turn]").forEach((btn) => {
      btn.addEventListener("click", () => { actions.setTurn(parseInt(btn.dataset.turn, 10)); render(); });
    });
    root.querySelectorAll("[data-board]").forEach((btn) => {
      btn.addEventListener("click", () => {
        const pl = players()[parseInt(btn.dataset.board, 10)];
        if (tracksScore()) openScoreSheet(scoring() === "teams" ? (pl.team || pl.name) : pl.name);
        else { actions.setTurn(parseInt(btn.dataset.board, 10)); render(); }
      });
    });
    root.querySelectorAll("[data-edit]").forEach((btn) => {
      btn.addEventListener("click", () => openEditSheet(btn.dataset.edit));
    });
    root.querySelector("[data-roll]")?.addEventListener("click", rollVirtual);
    root.querySelector("[data-other]")?.addEventListener("click", openOtherSheet);
    root.querySelector("[data-score]")?.addEventListener("click", () => openScoreSheet());
    root.querySelector("[data-menu]").addEventListener("click", openMenuSheet);
    root.querySelector("[data-sync]")?.addEventListener("click", async () => { await actions.flushNow(); render(); });
    root.querySelector("[data-phase-next]")?.addEventListener("click", () => goToPhase(stepPhase(phasePos())));
    root.querySelectorAll("[data-phase]").forEach((btn) => {
      btn.addEventListener("click", () => {
        const index = parseInt(btn.dataset.phase, 10);
        if (index === phasePos().phase) return;
        goToPhase({ ...phasePos(), phase: index, step: 0, lap: 0, turn: 0 });
      });
    });
    root.querySelectorAll("[data-step]").forEach((btn) => {
      btn.addEventListener("click", () => goToPhase({ ...phasePos(), step: parseInt(btn.dataset.step, 10) }));
    });
  }

  function recordValue(value, source, extra = {}) {
    const roller = current();
    const roll = actions.recordRoll({ value, dice: extra.dice || dice(), faces: extra.faces, source });
    ui.hitValue = source === "button" ? value : null;
    ui.hitColor = roller?.color;
    ui.freshUuid = roll.client_uuid;
    render();
    // The flash belongs to this tap only - a later redraw must not replay it.
    setTimeout(() => { ui.hitValue = null; ui.freshUuid = null; }, 450);
    return roll;
  }

  function rollVirtual() {
    const roller = current();
    const { faces, total } = rollDice(dice());
    ui.virtual = { faces, total, player: roller?.name, sides: parseDice(dice())?.faces };
    ui.rolling = true;
    recordValue(total, "virtual", { faces });
    ui.rolling = false;
  }

  function undo() {
    const entry = actions.undoLast();
    if (!entry) { toast("Nothing to undo"); return; }
    if (entry.type === "roll") {
      const roll = play().rolls.find((r) => r.client_uuid === entry.client_uuid);
      if (roll) toast(`Removed ${roll.player_name}'s ${roll.value}`);
      if (ui.virtual && roll && ui.virtual.total === roll.value) ui.virtual = null;
    } else if (entry.type === "score") {
      const score = play().scores.find((s) => s.client_uuid === entry.client_uuid);
      if (score) toast(`Removed ${score.delta > 0 ? "+" : ""}${score.delta} for ${score.player_name}`);
    } else if (entry.type === "phase") {
      const pos = phasePos();
      const phase = phases()[pos.phase];
      toast(`Back to ${[phase?.name, phase?.steps?.[pos.step]].filter(Boolean).join(" · ")}`);
    } else {
      toast(`Back to ${current()?.name}`);
    }
    ui.hitValue = null;
    ui.freshUuid = null;
    buzz(8);
    render();
  }

  // ---------- sheets ----------

  function openOtherSheet() {
    const who = current()?.name;
    openSheet({
      title: `Roll for ${who}`,
      body: `
        <div class="games-sheet-section">${keypadHtml({ goLabel: `Record for ${esc(who)}` })}</div>
        <div class="games-sheet-section">
          <div class="games-sheet-label">Or roll a different die once</div>
          <div class="games-dice-chips">
            ${ONE_OFF_DICE.map((d) => `<button type="button" data-oneoff="${d}">${d}</button>`).join("")}
          </div>
        </div>
      `,
      onMount(panel) {
        wireKeypad(panel, (n) => { closeSheet(); recordValue(n, "custom"); });
        panel.querySelectorAll("[data-oneoff]").forEach((btn) => {
          btn.addEventListener("click", () => {
            const spec = btn.dataset.oneoff;
            const { faces, total } = rollDice(spec);
            closeSheet();
            recordValue(total, "custom", { dice: spec, faces });
            toast(`${who} rolled ${total} on ${spec}${faces.length > 1 ? ` (${faces.join(" + ")})` : ""}`);
          });
        });
      },
    });
  }

  function openScoreSheet(preselect) {
    let target = preselect || defaultScoreTarget();
    // Older games stored bare amounts; a named one is { amount, label }.
    const presets = (settings().score_presets?.length ? settings().score_presets : [1, 2, 3, 5])
      .map((preset) => (typeof preset === "object" ? preset : { amount: preset }));
    const targets = scoreTargets();

    function body(mode) {
      const sums = totals();
      const picker = targets.length > 1 ? `
        <div class="games-sheet-section">
          <div class="games-score-targets">
            ${targets.map((t) => `
              <button type="button" class="games-score-target" data-target="${esc(t.key)}"
                aria-pressed="${t.key === target}" style="--player:${esc(t.color || "")}">
                ${t.color ? `<span class="games-dot" style="background:${esc(t.color)}"></span>` : ""}
                ${esc(t.label)} <span class="games-score-total games-num">${sums[t.key] || 0}</span>
              </button>
            `).join("")}
          </div>
        </div>
      ` : `<div class="games-sheet-section games-sheet-label">Total: <span class="games-num">${sums[target] || 0}</span></div>`;

      if (mode === "keypad") {
        return `${picker}<div class="games-sheet-section">${keypadHtml({ goLabel: "Add", allowNegative: true, placeholder: "Amount" })}</div>`;
      }
      return `
        ${picker}
        <div class="games-sheet-section games-amounts">
          ${presets.slice(0, 6).map((p) => `
            <button type="button" class="games-amount games-num ${p.label ? "has-label" : ""}" data-amount="${p.amount}">
              ${p.label ? `<span class="games-amount-label">${esc(p.label)}</span><small>+${p.amount}</small>` : `+${p.amount}`}
            </button>
          `).join("")}
          <button type="button" class="games-amount games-num is-neg" data-amount="-1">−1</button>
          <button type="button" class="games-amount games-num is-neg" data-amount="-5">−5</button>
          <button type="button" class="games-amount" data-keypad style="grid-column: span 2; font-size:17px">Other amount</button>
        </div>
        <button type="button" class="games-btn games-btn-block" data-score-done>Done</button>
      `;
    }

    // The sheet stays open so a round of scoring is several taps across
    // several people; totals redraw in place and the changed one flashes.
    // A typed amount drops back to the preset buttons once it's added.
    function add(delta) {
      actions.addScore({ playerName: target, delta });
      buzz();
      render();
      sheet.refresh(body("presets"));
      sheet.panel.querySelector(`[data-target="${CSS.escape(target)}"] .games-score-total`)?.classList.add("is-bumped");
    }

    const sheet = openSheet({
      title: scoring() === "table" ? "Table score" : "Add points",
      body: body("presets"),
      onMount(panel) {
        panel.querySelectorAll("[data-target]").forEach((btn) => {
          btn.addEventListener("click", () => {
            target = btn.dataset.target;
            panel.querySelectorAll("[data-target]").forEach((b) => b.setAttribute("aria-pressed", b.dataset.target === target));
          });
        });
        panel.querySelectorAll("[data-amount]").forEach((btn) => {
          btn.addEventListener("click", () => add(parseInt(btn.dataset.amount, 10)));
        });
        panel.querySelector("[data-keypad]")?.addEventListener("click", () => sheet.refresh(body("keypad")));
        panel.querySelector("[data-score-done]")?.addEventListener("click", closeSheet);
        if (panel.querySelector("[data-display]")) wireKeypad(panel, (n) => { if (n !== 0) add(n); });
      },
    });
  }

  function openEditSheet(clientUuid) {
    const roll = play().rolls.find((r) => r.client_uuid === clientUuid);
    if (!roll) return;
    let value = roll.value;
    let playerIndex = Math.max(players().findIndex((p) => p.name === roll.player_name), 0);
    const values = valuesFor(roll.dice || dice());
    const at = new Date(roll.rolled_at).toLocaleTimeString([], { hour: "numeric", minute: "2-digit" });

    openSheet({
      title: `Edit roll · ${at}`,
      body: `
        <div class="games-sheet-section">
          <div class="games-sheet-label">Who rolled</div>
          <div class="games-score-targets">
            ${players().map((pl, i) => `
              <button type="button" class="games-score-target" data-who="${i}" aria-pressed="${i === playerIndex}" style="--player:${esc(pl.color)}">
                <span class="games-dot" style="background:${esc(pl.color)}"></span>${esc(pl.name)}
              </button>
            `).join("")}
          </div>
        </div>
        <div class="games-sheet-section">
          <div class="games-sheet-label">Value</div>
          ${values.length && values.length <= MAX_GRID_VALUES
            ? `<div class="games-edit-values">${values.map((v) => `<button type="button" class="games-num" data-v="${v}" aria-pressed="${v === value}">${v}</button>`).join("")}</div>`
            : keypadHtml({ goLabel: "Use this value", placeholder: String(value) })}
        </div>
        <div class="games-sheet-actions">
          <button type="button" class="games-btn games-btn-primary games-btn-block" data-save>Save</button>
          <button type="button" class="games-btn games-btn-danger games-btn-block" data-delete>Delete this roll</button>
        </div>
      `,
      onMount(panel) {
        panel.querySelectorAll("[data-who]").forEach((btn) => {
          btn.addEventListener("click", () => {
            playerIndex = parseInt(btn.dataset.who, 10);
            panel.querySelectorAll("[data-who]").forEach((b) => b.setAttribute("aria-pressed", b === btn));
          });
        });
        panel.querySelectorAll("[data-v]").forEach((btn) => {
          btn.addEventListener("click", () => {
            value = parseInt(btn.dataset.v, 10);
            panel.querySelectorAll("[data-v]").forEach((b) => b.setAttribute("aria-pressed", b === btn));
          });
        });
        if (panel.querySelector("[data-display]")) wireKeypad(panel, (n) => { value = n; toast(`Value set to ${n} - tap Save`); });
        panel.querySelector("[data-save]").addEventListener("click", () => {
          const pl = players()[playerIndex];
          if (value !== roll.value || pl.name !== roll.player_name) {
            actions.editRoll(clientUuid, { value, playerName: pl.name, playerIndex });
            toast("Roll updated");
          }
          closeSheet();
          render();
        });
        panel.querySelector("[data-delete]").addEventListener("click", () => {
          actions.deleteRoll(clientUuid);
          closeSheet();
          toast(`Deleted ${roll.player_name}'s ${roll.value}`);
          render();
        });
      },
    });
  }

  function openMenuSheet() {
    const auto = settings().auto_advance !== false;
    const virtual = play().dice_mode === "virtual";
    openSheet({
      title: play().name,
      body: `
        ${hasDice() ? `
          <div class="games-sheet-section games-rows">
            <button type="button" class="games-row" data-toggle-auto>
              <span class="games-row-label">Next player after each roll</span>
              <span class="games-switch" role="switch" aria-checked="${auto}"></span>
            </button>
            <div class="games-row games-row-stack">
              <span class="games-row-label">Dice (${esc(dice())})</span>
              <div class="games-segmented">
                <button type="button" data-mode="manual" aria-pressed="${!virtual}">Real dice</button>
                <button type="button" data-mode="virtual" aria-pressed="${virtual}">Roll in the app</button>
              </div>
            </div>
          </div>
        ` : ""}
        <div class="games-sheet-section games-rows">
          <button type="button" class="games-row" data-started>
            <span class="games-row-label">Started</span>
            <span class="games-row-hint">${esc(startedLabel())} ›</span>
          </button>
          <button type="button" class="games-row" data-players>
            <span class="games-row-label">Players</span>
            <span class="games-row-hint">${players().length} · reorder, add, colours ›</span>
          </button>
          ${(play().setup_html || play().order_html) && !inSetup() ? `
            <button type="button" class="games-row" data-setup-notes>
              <span class="games-row-label">Setup notes</span>
              <span class="games-row-hint">${play().started_at && play().setup_started_at ? `${Math.round((new Date(play().started_at) - new Date(play().setup_started_at)) / 60000)} min ` : ""}›</span>
            </button>
          ` : ""}
          <button type="button" class="games-row" data-phases>
            <span class="games-row-label">Phases</span>
            <span class="games-row-hint">${hasPhases() ? `${phases().length} · round ${phasePos().round}` : "Add"} ›</span>
          </button>
        </div>
        <div class="games-sheet-actions">
          <button type="button" class="games-btn games-btn-primary games-btn-block games-btn-lg" data-end>End game &amp; enter scores</button>
          <button type="button" class="games-btn games-btn-danger games-btn-block" data-abandon>Abandon game</button>
        </div>
      `,
      onMount(panel) {
        panel.querySelector("[data-toggle-auto]")?.addEventListener("click", () => {
          actions.updateSettings({ auto_advance: !(settings().auto_advance !== false) });
          render();
          openMenuSheet();
        });
        panel.querySelectorAll("[data-mode]").forEach((btn) => {
          btn.addEventListener("click", () => {
            actions.setDiceMode(btn.dataset.mode);
            ui.virtual = null;
            closeSheet();
            render();
          });
        });
        panel.querySelector("[data-started]").addEventListener("click", openStartedSheet);
        panel.querySelector("[data-players]").addEventListener("click", openPlayersSheet);
        panel.querySelector("[data-phases]").addEventListener("click", openPhasesSheet);
        panel.querySelector("[data-setup-notes]")?.addEventListener("click", openSetupNotesSheet);
        panel.querySelector("[data-end]").addEventListener("click", async (e) => {
          e.currentTarget.disabled = true;
          await actions.flushNow();
          window.location.href = finishUrl;
        });
        panel.querySelector("[data-abandon]").addEventListener("click", async () => {
          const warning = inSetup()
            ? "Abandon this game? It hasn't started, so nothing is logged."
            : "Abandon this game? It stays in your log, without final scores.";
          if (!window.confirm(warning)) return;
          await actions.flushNow();
          postAndGo(abandonUrl);
        });
      },
    });
  }

  function startedLabel() {
    const at = play().started_at ? new Date(play().started_at) : null;
    if (!at) return "-";
    const time = at.toLocaleTimeString([], { hour: "numeric", minute: "2-digit" });
    if (at.toDateString() === new Date().toDateString()) return time;
    return `${at.toLocaleDateString([], { weekday: "short" })} ${time}`;
  }

  // "We actually started twenty minutes ago" - the clock, and the duration
  // the game is logged with, both count from here.
  function openStartedSheet() {
    const at = play().started_at ? new Date(play().started_at) : new Date();
    openSheet({
      title: "Started at",
      body: `
        <div class="games-sheet-section">
          <input type="datetime-local" data-started-input value="${localInputValue(at)}" max="${localInputValue(new Date())}">
        </div>
        <div class="games-sheet-actions">
          <button type="button" class="games-btn games-btn-primary games-btn-block" data-save>Save</button>
        </div>
      `,
      onClose: render,
      onMount(panel) {
        panel.querySelector("[data-save]").addEventListener("click", () => {
          const picked = new Date(panel.querySelector("[data-started-input]").value);
          if (Number.isNaN(picked.getTime())) { toast("Pick a time"); return; }
          if (picked > new Date()) { toast("That's still to come"); return; }
          actions.setStartedAt(picked.toISOString());
          closeSheet();
          toast(`Started at ${startedLabel()}`);
        });
      },
    });
  }

  // This play's phases only - the game's own setup is changed on its
  // settings page. Where the table stands is kept wherever it still fits.
  function openPhasesSheet() {
    const rules = [["keep", "Same"], ["rotate", "Next along"], ["lowest_score", "Lowest"], ["highest_score", "Highest"]];
    let rule = settings().first_player || "keep";
    openSheet({
      title: "Phases",
      body: `
        <div class="games-sheet-section">
          <textarea data-phases-input rows="6" autocapitalize="words" spellcheck="false"
            placeholder="Emerge: Nodes Pulse, Springs Yield&#10;Swarm (each player x2): 2, 1, 0">${esc(phasesText(phases()))}</textarea>
          <p class="games-hint">One phase per line, steps after the colon. <code>(each player x2)</code> gives everyone a turn, twice around.</p>
        </div>
        <div class="games-sheet-section">
          <div class="games-sheet-label">First player each round</div>
          <div class="games-segmented">
            ${rules.map(([v, label]) => `<button type="button" data-rule="${v}" aria-pressed="${v === rule}">${label}</button>`).join("")}
          </div>
        </div>
        <div class="games-sheet-actions">
          <button type="button" class="games-btn games-btn-primary games-btn-block" data-save>Save</button>
        </div>
      `,
      onClose: render,
      onMount(panel) {
        panel.querySelectorAll("[data-rule]").forEach((btn) => {
          btn.addEventListener("click", () => {
            rule = btn.dataset.rule;
            panel.querySelectorAll("[data-rule]").forEach((b) => b.setAttribute("aria-pressed", b === btn));
          });
        });
        panel.querySelector("[data-save]").addEventListener("click", () => {
          actions.updateSettings({ phases: parsePhases(panel.querySelector("[data-phases-input]").value), first_player: rule });
          closeSheet();
        });
      },
    });
  }

  function openPlayersSheet() {
    const editing = players().map((p) => ({ ...p }));
    openSheet({
      title: "Players",
      body: '<div data-editor></div><div class="games-sheet-actions" style="margin-top:16px"><button type="button" class="games-btn games-btn-primary games-btn-block" data-done>Done</button></div>',
      onClose: render,
      onMount(panel) {
        mountPlayerEditor(panel.querySelector("[data-editor]"), {
          players: editing,
          teams: () => scoring() === "teams",
          getPlayerColors: () => playerColors,
          onChange: (list) => { if (list.length) actions.setPlayers(list); },
          onColorSheetClosed: openPlayersSheet,
        });
        panel.querySelector("[data-done]").addEventListener("click", closeSheet);
      },
    });
  }

  // ---------- chrome ----------

  let toastTimer = null;
  function toast(text) {
    let el = document.querySelector(".games-toast");
    if (!el) {
      el = document.createElement("div");
      el.className = "games-toast";
      el.setAttribute("role", "status");
      document.querySelector(".games-app").append(el);
    }
    el.textContent = text;
    el.classList.add("is-on");
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => el.classList.remove("is-on"), 1800);
  }

  function postAndGo(url) {
    const form = document.createElement("form");
    form.method = "post";
    form.action = url;
    const token = document.createElement("input");
    token.type = "hidden";
    token.name = "authenticity_token";
    token.value = api.csrfToken();
    form.append(token);
    document.body.append(form);
    form.submit();
  }

  render();

  setInterval(() => {
    const clockEl = root.querySelector("[data-clock]");
    if (clockEl) clockEl.textContent = clock(clockStart());
    root.querySelectorAll("[data-ago]").forEach((el) => { el.textContent = ago(el.dataset.ago); });
    const sync = root.querySelector("[data-sync]");
    if (sync) {
      const n = stuckCount();
      sync.hidden = n === 0;
      sync.textContent = `${n} to sync`;
    }
  }, 1000);

  const tryFlush = () => flushQueue({ csrfToken: api.csrfToken() }).catch(() => {});
  window.addEventListener("online", tryFlush);
  document.addEventListener("visibilitychange", () => { if (!document.hidden) tryFlush(); });
  setInterval(tryFlush, 30000);
}

let wakeLock = null;
async function holdWakeLock() {
  if (!("wakeLock" in navigator)) return;
  const acquire = async () => {
    try { wakeLock = await navigator.wakeLock.request("screen"); } catch (e) { /* denied - the game still works */ }
  };
  await acquire();
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "visible" && (!wakeLock || wakeLock.released)) acquire();
  });
}

if (document.readyState === "loading") {
  document.addEventListener("DOMContentLoaded", boot);
} else {
  boot();
}

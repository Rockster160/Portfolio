// A game's setup and player-order notes, shared by the setup screen of a live
// play and the game's own page: drawn the way they read at the table, or
// written as markdown. Callers hold the notes as one object carrying each
// field beside its rendered HTML, the same keys the server sends.
import { api } from "./api";
import { openSheet } from "./sheet";
import { pickAndInsertPhoto, wirePhotoPasteAndDrop } from "./setup_photos";

export const NOTES = {
  order_notes: { html: "order_html", byPlayers: "order_html_by_players", placeholder: "How turn order goes and who starts" },
  setup_notes: { html: "setup_html", byPlayers: "setup_html_by_players", placeholder: "Setup notes" },
};

// Notes that change with how many are playing come drawn for every count.
// The one shown is whatever was picked, else how many are seated, kept
// within the counts drawn.
export function playerCountShown(notes, { picked, seated }) {
  if (picked) return picked;
  const counts = Object.keys(notes.setup_html_by_players || notes.order_html_by_players || {}).map(Number);
  if (!counts.length) return seated;
  return Math.min(Math.max(seated, Math.min(...counts)), Math.max(...counts));
}

export function notesHtml(notes, field, count) {
  const byPlayers = notes[NOTES[field].byPlayers];
  return byPlayers?.[count] ?? notes[NOTES[field].html];
}

export function playerCountHtml(notes, field, shown) {
  const byPlayers = notes[NOTES[field].byPlayers];
  if (!byPlayers) return "";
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

export function helpButtonHtml() {
  return '<button type="button" class="games-icon-btn games-notes-help" data-notes-help aria-label="How to write notes">?</button>';
}

// The page draws the help itself, so it lists what the server's renderer
// really takes.
export function openNotesHelp() {
  const help = document.querySelector("template[data-games-notes-help]");
  if (help) openSheet({ title: "Writing notes", body: help.innerHTML });
}

// The notes belong to the game, so what's written is there next time too.
// Each pause in typing saves; leaving waits for the last save and resolves
// false, staying in the editor, when it couldn't land, so nothing typed is
// lost. `onSaved` gets the changed keys to fold into the caller's notes.
export function makeNotesEditor({ templateId, onSaved, onFailed }) {
  let field = null;
  let draft = null;
  let saved = null;
  let saving = Promise.resolve(true);
  let timer = null;

  function save() {
    clearTimeout(timer);
    const name = field;
    const text = draft;
    if (!name || text == null || text === saved) return saving;
    saving = saving.then(async () => {
      try {
        const result = await api.saveNotes(templateId(), name, text);
        saved = text;
        const { html, byPlayers } = NOTES[name];
        onSaved({ [name]: result[name], [html]: result[html], [byPlayers]: result[byPlayers] });
        return true;
      } catch (e) {
        onFailed?.();
        return false;
      }
    });
    return saving;
  }

  return {
    get field() { return field; },
    get draft() { return draft; },
    pending: () => !!field && draft !== saved,
    start(name, text) {
      field = name;
      draft = text || "";
      saved = draft;
    },
    // Cmd+Enter finishes, here rather than through the page's own shortcut,
    // which inside a form would submit the whole form.
    wire(textarea, photo, onDone) {
      photo.addEventListener("click", () => pickAndInsertPhoto(templateId(), textarea, photo));
      wirePhotoPasteAndDrop(templateId(), textarea, photo);
      textarea.addEventListener("input", () => {
        draft = textarea.value;
        clearTimeout(timer);
        timer = setTimeout(save, 800);
      });
      textarea.addEventListener("keydown", (e) => {
        if (e.key !== "Enter" || !(e.metaKey || e.ctrlKey) || e.isComposing) return;
        e.preventDefault();
        onDone();
      });
      if (!draft) textarea.focus();
    },
    save,
    async leave() {
      if (!field) return true;
      if (!(await save())) return false;
      field = null;
      draft = null;
      return true;
    },
  };
}

document.addEventListener("click", (e) => {
  if (e.target.closest("[data-notes-help]")) openNotesHelp();
});

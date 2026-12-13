// The setup and player-order notes on a game's own page: drawn as they read
// at the table, with Edit swapping in the same editor the setup screen uses
// and Done swapping back. One player count is shared by both, since a table
// is set for one number of players at a time.
import { NOTES, notesHtml, playerCountShown, playerCountHtml, helpButtonHtml, makeNotesEditor } from "./notes_editor";
import { esc } from "./util";

function boot() {
  const blocks = [...document.querySelectorAll("[data-games-notes]")];
  const source = document.querySelector("[data-games-notes-json]");
  if (!blocks.length || !source) return;

  const notes = JSON.parse(source.textContent || "{}");
  const shared = { picked: null };
  const shown = () => playerCountShown(notes, { picked: shared.picked, seated: 2 });
  const mounted = blocks.map((block) => mount(block));
  const redrawAll = () => mounted.forEach((one) => { if (!one.editor.field) one.draw(); });

  function mount(block) {
    const field = block.dataset.gamesNotes;
    // A save that couldn't land says so beside Done rather than in a popup,
    // since it's tried again at the next pause in typing.
    const status = (failed) => {
      const note = block.querySelector("[data-notes-status]");
      if (note) note.hidden = !failed;
    };
    const editor = makeNotesEditor({
      templateId: () => notes.template_id,
      onSaved: (changed) => {
        Object.assign(notes, changed);
        status(false);
      },
      onFailed: () => status(true),
    });

    async function finish() {
      if (await editor.leave()) redrawAll();
    }

    function draw() {
      if (editor.field) {
        block.innerHTML = `
          <div class="games-setup-doc games-setup-edit">
            <textarea data-notes-editor class="emoji-autocomplete" spellcheck="true"
              placeholder="${NOTES[field].placeholder}">${esc(editor.draft)}</textarea>
          </div>
          <div class="games-setup-tools">
            <button type="button" class="games-btn" data-notes-photo>Add photo</button>
            <button type="button" class="games-btn games-btn-primary" data-notes-done>Done</button>
            <span class="games-error" data-notes-status hidden>Not saved - check the connection</span>
            ${helpButtonHtml()}
          </div>
        `;
        block.querySelector("[data-notes-done]").addEventListener("click", finish);
        editor.wire(block.querySelector("[data-notes-editor]"), block.querySelector("[data-notes-photo]"), finish);
        return;
      }
      const count = shown();
      block.innerHTML = `
        ${playerCountHtml(notes, field, count)}
        <div class="games-setup-doc">
          ${notesHtml(notes, field, count) || `<p class="games-setup-empty">${esc(block.dataset.empty)}</p>`}
        </div>
        <div class="games-setup-tools">
          <button type="button" class="games-btn" data-notes-edit>${notes[field] ? "Edit" : "Write"}</button>
          ${helpButtonHtml()}
        </div>
      `;
      block.querySelector("[data-notes-edit]").addEventListener("click", () => {
        editor.start(field, notes[field]);
        draw();
      });
      block.querySelectorAll("[data-player-count]").forEach((btn) => {
        btn.addEventListener("click", () => {
          shared.picked = Number(btn.dataset.playerCount);
          redrawAll();
        });
      });
    }

    draw();
    return { editor, draw };
  }

  // Saving the rest of the settings leaves the page, so it waits for any
  // notes still being saved first.
  const form = blocks[0].closest("form");
  form?.addEventListener("submit", async (e) => {
    const open = mounted.filter((one) => one.editor.pending());
    if (!open.length) return;
    e.preventDefault();
    const saved = await Promise.all(open.map((one) => one.editor.leave()));
    if (saved.every(Boolean)) form.requestSubmit(e.submitter);
  });
}

if (document.readyState === "loading") {
  document.addEventListener("DOMContentLoaded", boot);
} else {
  boot();
}

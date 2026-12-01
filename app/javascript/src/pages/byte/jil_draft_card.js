// A drafted change to a Jil task (JilDrafts::Card): what it does, the columns
// it changes, the code as a diff in a box that scrolls rather than wraps, and
// Approve / Reject under it. Once decided it folds down to its header and
// says how it went, with Undo on an applied one.
//
// Everything on it comes from `message.jil_draft`, which the server reads from
// the draft each time the message is sent, so a press here changes nothing on
// the card itself: the server repaints it once the draft has moved.
import { escapeAttr, escapeHtml } from "./markdown";

const SETTLED = {
  applied:  "Applied",
  rejected: "Rejected",
  undone:   "Undone",
  failed:   "Couldn't be drafted",
  drafting: "Being revised",
  asking:   "Being revised",
};

async function post(draftId, verb) {
  const csrfMeta = document.querySelector('meta[name="csrf-token"]');
  const res = await fetch(
    `/byte/jil_drafts/${encodeURIComponent(draftId)}/${verb}`,
    {
      method:      "POST",
      credentials: "same-origin",
      headers:     {
        "Content-Type": "application/json",
        "Accept":       "application/json",
        "X-CSRF-Token": csrfMeta ? csrfMeta.getAttribute("content") : "",
      },
      body: "{}",
    },
  );
  const json = await res.json().catch(() => ({}));
  if (!res.ok || json.ok === false) throw new Error(json.error || `HTTP ${res.status}`);
  return json;
}

function columnsHtml(columns) {
  if (!columns || !columns.length) return "";
  const rows = columns.map((col) => `
    <div class="jd-col jd-col-${escapeAttr(col.key || "")}">
      <span class="jd-col-label">${escapeHtml(col.label)}</span>
      ${col.before ? `<span class="jd-col-before">${escapeHtml(col.before)}</span>` : ""}
      <span class="jd-col-after">${escapeHtml(col.after) || "<em>none</em>"}</span>
    </div>
  `).join("");
  return `<div class="jd-cols">${rows}</div>`;
}

function button(verb, label, extra = "") {
  return `<button type="button" class="byte-action-btn ${extra}" data-draft-verb="${verb}">
    <span class="byte-action-btn-label">${label}</span>
  </button>`;
}

export function renderJilDraftCard(bodyEl, message) {
  const draft = message.jil_draft;
  if (!draft) {
    bodyEl.textContent = message.body || "";
    return;
  }

  const link = draft.url
    ? `<a href="${escapeAttr(draft.url)}" target="_blank" rel="noopener">Open the task</a>`
    : "";
  const state = draft.decidable ? "" : (SETTLED[draft.status] || "");
  const head = `
    <div class="jd-head">
      <div class="jd-title">${escapeHtml(draft.heading)}</div>
      <div class="jd-meta">
        ${state && !draft.superseded ? `<span class="jd-status jd-status-${escapeAttr(draft.status)}">${escapeHtml(state)}</span>` : ""}
        ${link}
      </div>
    </div>
  `;

  if (draft.superseded) {
    bodyEl.innerHTML = `${head}<div class="jd-quiet">A revised version is further down.</div>`;
    return;
  }

  const summary = draft.summary ? `<div class="jd-summary">${escapeHtml(draft.summary)}</div>` : "";
  const diff = draft.diff_html ? `<div class="jd-diff">${draft.diff_html}</div>` : "";
  const details = `${columnsHtml(draft.columns)}${diff}`;

  const buttons = [
    draft.decidable ? button("approve", "Approve", "byte-action-btn-colored jd-approve") : "",
    draft.decidable ? button("reject", "Reject") : "",
    draft.undoable ? button("undo", "Undo") : "",
  ].join("");

  bodyEl.innerHTML = `
    ${head}
    ${summary}
    ${draft.decidable ? details : (details ? `<details class="jd-folded"><summary>The change</summary>${details}</details>` : "")}
    ${buttons ? `<div class="byte-action-buttons jd-actions">${buttons}</div>` : ""}
    ${draft.decidable ? `<div class="jd-quiet">Reply to this to ask for changes.</div>` : ""}
    <div class="jd-error" hidden></div>
  `;

  const errorEl = bodyEl.querySelector(".jd-error");
  const els = Array.from(bodyEl.querySelectorAll("[data-draft-verb]"));
  els.forEach((el) => {
    el.addEventListener("click", async () => {
      els.forEach((other) => {
        other.disabled = true;
        other.classList.add("disabled");
      });
      try {
        await post(draft.id, el.dataset.draftVerb);
      } catch (e) {
        console.warn("[byte] jil draft press failed", e);
        errorEl.textContent = e.message || "That didn't go through. Try again.";
        errorEl.hidden = false;
        els.forEach((other) => {
          other.disabled = false;
          other.classList.remove("disabled");
        });
      }
    });
  });
}

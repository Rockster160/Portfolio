// A drafted change to a spell (Scribe::Card): what it does, the columns
// it changes, the code as a diff in a box that scrolls rather than wraps, and
// Approve / Reject under it. Once decided it folds down to its header and
// says how it went, with Dispel on an applied one.
//
// Everything on it comes from `message.spell_draft`, which the server reads from
// the draft each time the message is sent, so a press here changes nothing on
// the card itself: the server repaints it once the draft has moved.
import { escapeAttr, escapeHtml } from "./markdown";

const SETTLED = {
  applied:   "Applied",
  rejected:  "Rejected",
  dispelled: "Dispelled",
  failed:    "Couldn't be drafted",
  drafting:  "Being revised",
  asking:    "Being revised",
};

async function post(draftId, verb) {
  const csrfMeta = document.querySelector('meta[name="csrf-token"]');
  const res = await fetch(
    `/familiar/spell_drafts/${encodeURIComponent(draftId)}/${verb}`,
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
    <div class="spell-draft-col spell-draft-col-${escapeAttr(col.key || "")}">
      <span class="spell-draft-col-label">${escapeHtml(col.label)}</span>
      ${col.before ? `<span class="spell-draft-col-before">${escapeHtml(col.before)}</span>` : ""}
      <span class="spell-draft-col-after">${escapeHtml(col.after) || "<em>none</em>"}</span>
    </div>
  `).join("");
  return `<div class="spell-draft-cols">${rows}</div>`;
}

function button(verb, label, extra = "") {
  return `<button type="button" class="conversation-action-btn ${extra}" data-draft-verb="${verb}">
    <span class="conversation-action-btn-label">${label}</span>
  </button>`;
}

export function renderSpellDraftCard(bodyEl, message) {
  const draft = message.spell_draft;
  if (!draft) {
    bodyEl.textContent = message.body || "";
    return;
  }

  const link = draft.url
    ? `<a href="${escapeAttr(draft.url)}" target="_blank" rel="noopener">Open the spell</a>`
    : "";
  const state = draft.decidable ? "" : (SETTLED[draft.status] || "");
  const head = `
    <div class="spell-draft-head">
      <div class="spell-draft-title">${escapeHtml(draft.heading)}</div>
      <div class="spell-draft-meta">
        ${state && !draft.superseded ? `<span class="spell-draft-status spell-draft-status-${escapeAttr(draft.status)}">${escapeHtml(state)}</span>` : ""}
        ${link}
      </div>
    </div>
  `;

  if (draft.superseded) {
    bodyEl.innerHTML = `${head}<div class="spell-draft-quiet">A revised version is further down.</div>`;
    return;
  }

  const summary = draft.summary ? `<div class="spell-draft-summary">${escapeHtml(draft.summary)}</div>` : "";
  const diff = draft.diff_html ? `<div class="spell-draft-diff">${draft.diff_html}</div>` : "";
  const details = `${columnsHtml(draft.columns)}${diff}`;

  const buttons = [
    draft.decidable ? button("approve", "Approve", "conversation-action-btn-colored spell-draft-approve") : "",
    draft.decidable ? button("reject", "Reject") : "",
    draft.dispellable ? button("dispel", "Dispel") : "",
  ].join("");

  bodyEl.innerHTML = `
    ${head}
    ${summary}
    ${draft.decidable ? details : (details ? `<details class="spell-draft-folded"><summary>The change</summary>${details}</details>` : "")}
    ${buttons ? `<div class="conversation-action-buttons spell-draft-actions">${buttons}</div>` : ""}
    ${draft.decidable ? `<div class="spell-draft-quiet">Reply to this to ask for changes.</div>` : ""}
    <div class="spell-draft-error" hidden></div>
  `;

  const errorEl = bodyEl.querySelector(".spell-draft-error");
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
        console.warn("[familiar] spell draft press failed", e);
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

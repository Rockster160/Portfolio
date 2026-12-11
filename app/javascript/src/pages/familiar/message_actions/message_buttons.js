// Buttons a spell put under a Familiar message (Familiar::MessageButtons) - each
// one invokes a spell - and the same row under a feature request's card
// (Familiar::FeatureRequests) and Familiar's question about a call on the Mac
// (Familiar::CallAsk). Waiting, they are a row of the app's ordinary action
// buttons; once the message is settled, by this press or anybody else's or by
// the thing happening on its own, the row gives way to what became of it.
//
// The action is an ordinary ConversationAction, so the press is the ordinary decision
// POST, and the server 409s a second one once it stops being pending.
async function post(requestId, value) {
  const csrfMeta = document.querySelector('meta[name="csrf-token"]');
  const res = await fetch(
    `/familiar/actions/${encodeURIComponent(requestId)}/respond`,
    {
      method:      "POST",
      credentials: "same-origin",
      headers:     {
        "Content-Type": "application/json",
        "Accept":       "application/json",
        "X-CSRF-Token": csrfMeta ? csrfMeta.getAttribute("content") : "",
      },
      body: JSON.stringify({ value }),
    },
  );
  if (!res.ok) throw new Error(`HTTP ${res.status}`);
  return res.json().catch(() => ({}));
}

// A button with a `url` is a link: it opens the page rather than answering,
// so it stays under the message once the rest have given way to the outcome.
export function renderMessageButtons(container, message) {
  const meta = message.metadata || {};
  const requestId = meta.action_request_id;
  const buttons = Array.isArray(meta.buttons) ? meta.buttons : [];
  const links = buttons.filter((button) => button.url);
  const presses = buttons.filter((button) => !button.url);
  const spent = (meta.action_state || "pending") !== "pending";

  if (spent || !requestId || !presses.length) {
    const outcome = spent ? meta.buttons_outcome : null;
    container.innerHTML = [
      outcome ? `<div class="familiar-msg-buttons-outcome">${escapeHtml(outcome)}</div>` : "",
      links.length ? `<div class="conversation-action-buttons">${links.map(linkHtml).join("")}</div>` : "",
    ].join("");
    return;
  }

  container.innerHTML = `
    <div class="conversation-action-buttons">
      ${buttons.map((button) => button.url ? linkHtml(button) : `
        <button type="button" class="${classesFor(button)}" data-button-id="${escapeHtml(button.id)}"
          ${button.color ? `style="--familiar-btn-color: ${escapeHtml(button.color)}"` : ""}>
          <span class="conversation-action-btn-label">${escapeHtml(button.label || "")}</span>
        </button>
      `).join("")}
    </div>
  `;

  const els = Array.from(container.querySelectorAll("button.conversation-action-btn"));
  els.forEach((el) => {
    el.addEventListener("click", async () => {
      // Every button locks before the request goes out: the round trip is
      // long enough to press a second one, and there is only one answer.
      els.forEach((other) => {
        other.disabled = true;
        other.classList.add("disabled");
      });
      try {
        await post(requestId, el.dataset.buttonId);
        // The server repaints this message as settled; nothing to do here.
      } catch (e) {
        console.warn("[familiar] message button failed", e);
        els.forEach((other) => {
          other.disabled = false;
          other.classList.remove("disabled");
        });
      }
    });
  });
}

function linkHtml(button) {
  return `
    <a class="${classesFor(button)} conversation-action-btn-link" href="${escapeHtml(button.url)}"
      target="_blank" rel="noopener">
      <span class="conversation-action-btn-label">${escapeHtml(button.label || "")}</span>
    </a>
  `;
}

function classesFor(button) {
  const classes = ["conversation-action-btn"];
  if (button.variant) classes.push(`conversation-action-btn-${button.variant}`);
  if (button.color) classes.push("conversation-action-btn-colored");
  return classes.join(" ");
}

function escapeHtml(str) {
  return String(str).replace(
    /[&<>"']/g,
    (c) =>
      ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c],
  );
}

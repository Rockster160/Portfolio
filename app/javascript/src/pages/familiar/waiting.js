// The questions still waiting on an answer (Familiar::Waiting): a count in the
// header, there only while something is, and the screen it opens. Each question
// is the real card, drawn by the thread's own renderer, between the message
// before it and the one after, so it can be answered there and then.
//
// The server decides what is waiting. This asks again whenever a message that
// carries a card moves, rather than working it out from the broadcast.
//
// A card answered while the screen is open stays where it is, dimmed and
// showing how it went. Taking it out would slide the next one under a thumb
// already on its way down.
import { renderMarkdown } from "./markdown.js";
import { messageTimeLabel } from "./message_time.js";

const CARD_KINDS = new Set(["production_script", "spell_draft"]);
// One answer can repaint several cards at once.
const SETTLE_MS = 400;

export function carriesQuestion(message) {
  const meta = message?.metadata || {};
  return Boolean(meta.action_request_id || meta.build_question) || CARD_KINDS.has(meta.kind);
}

export function waitingLabel(count) {
  return `${count} ${count === 1 ? "question" : "questions"} waiting`;
}

// What the screen has to do to match the server's list: cards to add at the
// end, which of the ones on it are no longer waiting, and which are.
export function reconcile(shownIds, items) {
  const shown = shownIds.map(String);
  const waiting = new Set(items.map((item) => String(item.message.id)));
  return {
    added:   items.filter((item) => !shown.includes(String(item.message.id))),
    settled: shown.filter((id) => !waiting.has(id)),
    waiting: shown.filter((id) => waiting.has(id)),
  };
}

export function initWaiting({ button, screen, buildMessage, paintMessage, onJump, initialCount = 0 }) {
  if (!button || !screen) return { onMessage: () => false, refresh: () => {} };

  const countEl = button.querySelector("[data-familiar-waiting-count]");
  const closeBtn = screen.querySelector("[data-familiar-waiting-close]");
  const list = screen.querySelector("[data-familiar-waiting-list]");
  const note = screen.querySelector("[data-familiar-waiting-note]");
  const shown = new Map();
  let timer = 0;
  let asked = 0;

  const isOpen = () => !screen.hidden;

  function paintCount(count) {
    countEl.textContent = count > 99 ? "99+" : String(count);
    button.hidden = count <= 0;
    button.title = waitingLabel(count);
    button.setAttribute("aria-label", waitingLabel(count));
  }

  function say(text) {
    note.textContent = text;
    note.hidden = !text;
  }

  async function refresh() {
    clearTimeout(timer);
    asked += 1;
    const turn = asked;
    const withCards = isOpen();
    try {
      const res = await fetch(withCards ? "/familiar/waiting" : "/familiar/waiting?count_only=1", {
        credentials: "same-origin",
        headers:     { Accept: "application/json" },
      });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      const payload = await res.json();
      // A later request has the newer answer, whichever lands first.
      if (turn !== asked) return;

      paintCount(payload.count);
      if (!withCards || !isOpen()) return;
      sync(payload.items);
      say(payload.count === 0 ? "Nothing waiting on you." : "");
    } catch (e) {
      if (turn === asked && isOpen()) say(shown.size ? "" : "Couldn't load these. Go back and try again.");
      console.warn("[familiar] waiting refresh failed", e);
    }
  }

  function refreshSoon() {
    clearTimeout(timer);
    timer = setTimeout(refresh, SETTLE_MS);
  }

  function sync(items) {
    const { added, settled, waiting } = reconcile(Array.from(shown.keys()), items);
    settled.forEach((id) => mark(shown.get(id), true));
    // A row unticked again is waiting again.
    waiting.forEach((id) => mark(shown.get(id), false));
    added.forEach((item) => {
      const entry = build(item);
      shown.set(String(item.message.id), entry);
      list.appendChild(entry.el);
    });
  }

  function mark(entry, settled) {
    entry.el.classList.toggle("is-settled", settled);
    if (entry.skip) entry.skip.hidden = settled;
  }

  function build(item) {
    const el = document.createElement("section");
    el.className = "familiar-waiting-item";

    const head = document.createElement("div");
    head.className = "familiar-waiting-head";
    const thread = document.createElement("span");
    thread.className = "familiar-waiting-thread";
    thread.textContent = item.thread;
    head.appendChild(thread);

    let skip = null;
    if (item.skip_id) {
      skip = headButton("Skip", () => skipCard(item.skip_id, skip));
      head.appendChild(skip);
    }
    head.appendChild(headButton("Jump to", () => {
      close();
      onJump(item.conversation_id, item.message.id);
    }));

    const card = buildMessage();
    paintMessage(card, item.message);
    el.append(...[head, neighbour(item.before), card, neighbour(item.after)].filter(Boolean));
    return { el, card, skip };
  }

  function headButton(text, onClick) {
    const el = document.createElement("button");
    el.type = "button";
    el.className = "familiar-waiting-btn";
    el.textContent = text;
    el.addEventListener("click", onClick);
    return el;
  }

  // The message either side, cut to a few lines until it's tapped.
  function neighbour(message) {
    if (!message) return null;

    const el = document.createElement("div");
    el.className = `familiar-waiting-context is-${message.direction}`;
    el.title = messageTimeLabel(message.created_at);
    if (message.direction === "outbound") el.textContent = message.text;
    else el.innerHTML = renderMarkdown(message.text);
    el.addEventListener("click", (e) => {
      if (!e.target.closest("a")) el.classList.toggle("is-open");
    });
    return el;
  }

  // The broadcast repaints the card as skipped, and the refresh behind it
  // dims it here.
  async function skipCard(requestId, btn) {
    btn.disabled = true;
    try {
      const csrf = document.querySelector('meta[name="csrf-token"]')?.getAttribute("content") || "";
      const res = await fetch(`/familiar/actions/${encodeURIComponent(requestId)}/dismiss`, {
        method:      "POST",
        credentials: "same-origin",
        headers:     { Accept: "application/json", "X-CSRF-Token": csrf },
      });
      // 409: it was settled somewhere else first, which the refresh shows.
      if (!res.ok && res.status !== 409) throw new Error(`HTTP ${res.status}`);
      refreshSoon();
    } catch (e) {
      btn.disabled = false;
      btn.textContent = "Try again";
      console.warn("[familiar] skip failed", e);
    }
  }

  function empty() {
    list.textContent = "";
    shown.clear();
  }

  function open() {
    empty();
    screen.hidden = false;
    say("Loading…");
    screen.focus({ preventScroll: true });
    refresh();
  }

  function close() {
    screen.hidden = true;
    empty();
  }

  button.addEventListener("click", open);
  closeBtn.addEventListener("click", close);
  document.addEventListener("keydown", (e) => {
    if (e.key !== "Escape" || e.defaultPrevented || !isOpen()) return;
    if (document.querySelector("dialog[open]")) return;
    close();
  });

  paintCount(initialCount);

  return {
    refresh,
    // Whether the message is one of the cards on the screen.
    onMessage(message) {
      if (!carriesQuestion(message)) return false;

      const entry = shown.get(String(message.id));
      if (entry) paintMessage(entry.card, message);
      refreshSoon();
      return Boolean(entry);
    },
  };
}

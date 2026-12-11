// Long-press (touch) / right-click (desktop) context menu on a message
// bubble. Its actions — Reply, Copy ID, Copy full message, Select text, Report a
// problem — plus a header showing the message's id (verbatim + hand-selectable if the
// clipboard write is blocked in a non-secure context or on denied permission)
// and its send time.
//
// It also opens with a row of tapbacks — on every message, since anything in
// the thread can take one. Same gesture as everywhere else that has them, and
// it needs no affordance on the bubble to find.
//
// One reusable menu node is mounted lazily and repositioned per open; the
// target's id + raw body are read off the bubble's dataset (paintMessageNode
// stamps `data-message-id` and `data-full-body`).
//
// Report is the only action here that reaches the server. It sends the id and
// a description; the body is re-read server-side rather than taken from
// `data-full-body`, since that attribute is client-controlled and the whole
// point of the report is an accurate record of what was said.

import { familiarHandler } from "../../../support/familiar_native";
import { reactionRecents, toggleReaction, pickReaction } from "./reactions";
import { renderIconValue } from "../../../icon_picker";

function nativeBridge() {
  return familiarHandler();
}

// Write to the clipboard with a graceful fallback for browsers / contexts
// where the async Clipboard API is unavailable or rejected (e.g. http, or
// permission denied). Returns true on success. Inside the app the app writes
// it: the web view's Clipboard API can report success without the text ever
// reaching the pastehearth.
async function writeClipboard(text) {
  const bridge = nativeBridge();
  if (bridge) {
    try {
      await bridge.postMessage({ name: "copy", args: { text } });
      return true;
    } catch (_e) {
      // fall through to the browser's own paths
    }
  }
  try {
    if (navigator.clipboard && navigator.clipboard.writeText) {
      await navigator.clipboard.writeText(text);
      return true;
    }
  } catch (_e) {
    // fall through to the execCommand path
  }
  try {
    const ta = document.createElement("textarea");
    ta.value = text;
    ta.setAttribute("readonly", "");
    ta.style.position = "fixed";
    ta.style.top = "0";
    ta.style.left = "0";
    ta.style.opacity = "0";
    document.body.appendChild(ta);
    ta.select();
    ta.setSelectionRange(0, ta.value.length);
    const ok = document.execCommand("copy");
    ta.remove();
    return ok;
  } catch (_e) {
    return false;
  }
}

// The bubble stamps its send time as an ISO string in `data-created-at`
// (see paintMessageNode). Render it in the viewer's own locale + timezone on
// a 12-hour clock — same convention as the bubble's time label, but with the
// date included since a right-click can land on a message from any day.
const sentFmt = new Intl.DateTimeFormat(undefined, {
  dateStyle: "medium",
  timeStyle: "medium", // "medium" includes seconds (1:37:23 PM); "short" omits them
});
function formatSent(iso) {
  if (!iso) return "";
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return "";
  return sentFmt.format(d);
}

// Same shape as the one in form.js — it lifts `json.errors` off a failure so
// the caller can say what actually went wrong instead of "HTTP 422".
async function apiCall(url, method, body) {
  const csrfMeta = document.querySelector('meta[name="csrf-token"]');
  const csrf = csrfMeta ? csrfMeta.getAttribute("content") : "";
  const res = await fetch(url, {
    method,
    credentials: "same-origin",
    headers: {
      "Content-Type": "application/json",
      Accept: "application/json",
      "X-CSRF-Token": csrf,
    },
    body: body == null ? undefined : JSON.stringify(body),
  });
  const json = await res.json().catch(() => ({}));
  if (!res.ok) {
    const err = new Error(`HTTP ${res.status}`);
    err.errors = json.errors;
    throw err;
  }
  return json;
}

// What a bubble offers as a reply target. `data-reply-author` and
// `data-reply-peer` are stamped by paintMessageNode, so the menu never has to
// re-derive from metadata what the bubble already worked out — and a reply that
// leaves the house says whose house it's going to right there on the button.
function replyTargetFor(node) {
  const id = node.dataset.messageId;
  if (!id) return null; // still in the outbound queue; nothing to point at yet

  return {
    id,
    author: node.dataset.replyAuthor || "",
    peer: node.dataset.replyPeer || "",
    excerpt: (node.dataset.fullBody || "").trim().slice(0, 140),
  };
}

export function initMessageContextMenu(thread, root, { onNotice, onReply } = {}) {
  if (!thread || !root) return;

  let menu = null;
  let pressTimer = null;
  let startX = 0;
  let startY = 0;
  // Set the instant a long-press fires so the click the OS synthesises right
  // after doesn't fall through to the bubble.
  let longFired = false;
  // When the selection guard below stops caring. A TIMESTAMP rather than a
  // flag, because the thing being suppressed is a moment — the selection iOS
  // starts under the finger — and a flag has to be turned off by something.
  // Nothing reliably did: `longFired` was only cleared by tapping a bubble or
  // by a click reaching the thread, so a menu dismissed any other way (a menu
  // item, Escape, a tap on the composer) left it set, and the guard then
  // cancelled every selection on the page until you happened to tap a message
  // again. That is the "can't select anything, anywhere" bug.
  let guardUntil = 0;
  // The bubble under a touch that might become a long-press. It can't be
  // selected for as long as the finger is down, so iOS never starts its own
  // selection (and magnifier) under the menu.
  let pressedNode = null;
  // The bubble "Select text" opened up. A hold inside it is left to iOS, so the
  // selection can be dragged out, until a press lands anywhere else.
  let selectingNode = null;
  // The bubble the open menu belongs to.
  let menuNode = null;

  const LONG_PRESS_MS = 480;
  const MOVE_CANCEL_PX = 10;
  // How long after a long-press fires the selection guard stays up. Only has to
  // outlast the selection iOS synthesises under the finger, which is immediate.
  const GUARD_TAIL_MS = 400;

  function buildMenu() {
    const el = document.createElement("div");
    el.className = "familiar-msg-menu";
    el.hidden = true;
    el.innerHTML = `
      <div class="familiar-msg-menu-reactions" data-menu-reactions hidden></div>
      <div class="familiar-msg-menu-id">
        <span class="familiar-msg-menu-id-label">Message ID</span>
        <div class="familiar-msg-menu-id-row">
          <code class="familiar-msg-menu-id-value" data-menu-id>—</code>
          <button type="button" class="familiar-msg-menu-copy" data-menu-copy-id
                  aria-label="Copy message ID" title="Copy ID">
            <svg class="icon-copy" viewBox="0 0 24 24" width="15" height="15" aria-hidden="true">
              <path fill="currentColor" d="M16 1H4a2 2 0 0 0-2 2v12h2V3h12V1Zm3 4H8a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h11a2 2 0 0 0 2-2V7a2 2 0 0 0-2-2Zm0 16H8V7h11v14Z"/>
            </svg>
            <svg class="icon-check" viewBox="0 0 24 24" width="15" height="15" aria-hidden="true">
              <path fill="currentColor" d="M9 16.17 4.83 12l-1.42 1.41L9 19 21 7l-1.41-1.41z"/>
            </svg>
          </button>
        </div>
        <span class="familiar-msg-menu-sent" data-menu-sent hidden></span>
      </div>
      <button type="button" class="familiar-msg-menu-item" data-menu-reply hidden>Reply</button>
      <button type="button" class="familiar-msg-menu-item" data-menu-retry hidden>Send it again</button>
      <button type="button" class="familiar-msg-menu-item" data-menu-copy-full>Copy full message</button>
      <button type="button" class="familiar-msg-menu-item" data-menu-select>Select text</button>
      <button type="button" class="familiar-msg-menu-item is-report" data-menu-report>Report a problem</button>
    `;
    root.appendChild(el);

    // Taps inside the menu must not bubble out to the document handler that
    // closes it. A press on one of its buttons also leaves focus where it was,
    // so Reply finds the composer still being typed in rather than handing
    // focus back to it from a button that has just disappeared.
    el.addEventListener("pointerdown", (e) => {
      e.stopPropagation();
      if (e.target.closest("button")) e.preventDefault();
    });
    el.addEventListener("click", (e) => e.stopPropagation());

    el.querySelector("[data-menu-copy-id]").addEventListener("click", (e) => {
      runIconCopy(e.currentTarget, menu.dataset.msgId || "");
    });
    el.querySelector("[data-menu-copy-full]").addEventListener("click", (e) => {
      runCopy(e.currentTarget, menu.dataset.msgFull || "");
    });
    el.querySelector("[data-menu-select]").addEventListener("click", () => {
      const node = menuNode;
      closeMenu();
      if (node) selectText(node);
    });
    el.querySelector("[data-menu-report]").addEventListener("click", (e) => {
      runReport(e.currentTarget, menu.dataset.msgId || "");
    });
    el.querySelector("[data-menu-retry]").addEventListener("click", (e) => {
      runRetry(e.currentTarget, menu.dataset.msgRetry || "");
    });
    el.querySelector("[data-menu-reply]").addEventListener("click", () => {
      const raw = menu.dataset.msgReply || "";
      // Close first: picking a target is instant and the composer is where
      // they're headed next, so a menu still sitting over it is just in the way.
      closeMenu();
      if (raw && onReply) onReply(JSON.parse(raw));
    });
    return el;
  }

  // The six most recently used, rebuilt per open because reacting reorders
  // them, plus a "+" into the full pool — emoji, Tabler icons and the
  // household's own uploads, all reactable. Offered on every message: theirs,
  // yours, Familiar's, a talent receipt.
  function paintReactionRow(node) {
    const row = menu.querySelector("[data-menu-reactions]");
    row.hidden = false;
    row.replaceChildren();

    const own = node.dataset.myReaction || "";
    const values = reactionRecents();
    values.forEach((value) => {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = `familiar-msg-menu-reaction${value === own ? " is-mine" : ""}`;
      btn.dataset.menuReaction = value;
      btn.setAttribute("aria-label", `React ${value}`);
      renderIconValue(btn, value);
      btn.addEventListener("click", () => runReaction(menu.dataset.msgId || "", value));
      row.appendChild(btn);
    });

    const more = document.createElement("button");
    more.type = "button";
    more.className = "familiar-msg-menu-reaction is-more";
    more.setAttribute("aria-label", "More reactions");
    more.textContent = "+";
    more.addEventListener("click", () => runPicker(menu.dataset.msgId || ""));
    row.appendChild(more);
  }

  // Close first, then send. The server writes both copies of the relay and
  // broadcasts them back, so the pill lands under the bubble on its own — and a
  // menu that hung around waiting for that would feel like the tap didn't take.
  function runReaction(id, emoji) {
    if (!id || !emoji) return;

    closeMenu();
    toggleReaction(id, emoji).catch((err) => {
      if (onNotice) {
        onNotice(
          (err.errors && err.errors[0]) ||
            "Couldn't send that reaction — try again.",
        );
      }
    });
  }

  function runPicker(id) {
    if (!id) return;

    closeMenu();
    pickReaction(id, { onNotice });
  }

  // Ask for the optional description, then hand the id to the server. A native
  // prompt rather than a dialog: it's the one place in Familiar that already does
  // this (familiar/rituals.js), and it distinguishes cancel from "no description"
  // for free — `null` is Cancel, `""` is OK with an empty box, and only the
  // first should abort.
  // Sends it back through the ordinary dispatch. While the provider is still
  // down it fails again immediately, and saying so plainly is the point — the
  // alternative is a retry that looks like it worked and a reply that never
  // comes.
  async function runRetry(btn, id) {
    if (!id) return;
    btn.disabled = true;
    btn.textContent = "Sending…";
    try {
      await apiCall(`/familiar/messages/${id}/retry`, "POST");
      btn.classList.add("is-ok");
      btn.textContent = "Sent again";
      closeMenu();
    } catch (e) {
      btn.classList.add("is-err");
      btn.textContent = "Still not going through";
      onNotice?.("That one still isn't going through.");
    }
  }

  async function runReport(btn, id) {
    if (!id) return;

    const description = window.prompt("What went wrong? (optional)");
    if (description === null) return;

    const label = btn.textContent;
    btn.textContent = "Reporting…";
    btn.disabled = true;
    try {
      const res = await apiCall(`/familiar/messages/${encodeURIComponent(id)}/report`, "POST", {
        description: description.trim(),
      });
      btn.textContent = "Reported ✓";
      btn.classList.add("is-ok");
      if (onNotice) onNotice(`Reported message ${id} to **${res.list || "Todo"}**.`);
      setTimeout(closeMenu, 650);
    } catch (err) {
      btn.textContent = (err.errors && err.errors[0]) || "Report failed";
      btn.classList.add("is-err");
      setTimeout(() => {
        btn.textContent = label;
        btn.classList.remove("is-err");
      }, 2600);
    } finally {
      btn.disabled = false;
    }
  }

  // Icon-button copy (the id): swap the copy glyph for a check on success via
  // a state class — the button has no text label to flip like runCopy does.
  async function runIconCopy(btn, text) {
    const ok = await writeClipboard(text);
    btn.classList.toggle("is-ok", ok);
    btn.classList.toggle("is-err", !ok);
    if (ok) {
      setTimeout(closeMenu, 650);
    } else {
      // Leave the menu open so the id above stays hand-selectable; clear the
      // error tint after a beat.
      setTimeout(() => btn.classList.remove("is-err"), 2200);
    }
  }

  async function runCopy(btn, text) {
    const label = btn.textContent;
    const ok = await writeClipboard(text);
    btn.textContent = ok ? "Copied ✓" : "Copy failed — select above";
    btn.classList.toggle("is-ok", ok);
    btn.classList.toggle("is-err", !ok);
    if (ok) {
      // Brief confirmation, then dismiss so the menu doesn't linger.
      setTimeout(closeMenu, 650);
    } else {
      // Leave the menu open on failure so the id above stays hand-selectable;
      // restore the label after a moment.
      setTimeout(() => {
        btn.textContent = label;
        btn.classList.remove("is-err");
      }, 2200);
    }
  }

  function positionMenu(x, y) {
    // Render first (still hidden-less) to measure, then clamp within the
    // viewport with an 8px gutter.
    const gutter = 8;
    const rect = menu.getBoundingClientRect();
    let left = x;
    let top = y;
    if (left + rect.width + gutter > window.innerWidth) {
      left = window.innerWidth - rect.width - gutter;
    }
    if (top + rect.height + gutter > window.innerHeight) {
      top = window.innerHeight - rect.height - gutter;
    }
    menu.style.left = `${Math.max(gutter, left)}px`;
    menu.style.top = `${Math.max(gutter, top)}px`;
  }

  function openMenu(node, x, y) {
    if (!menu) menu = buildMenu();
    menuNode = node;
    const id = node.dataset.messageId || "";
    const full =
      node.dataset.fullBody ??
      node.querySelector("[data-body]")?.innerText ??
      "";
    menu.dataset.msgId = id;
    menu.dataset.msgFull = full;
    menu.querySelector("[data-menu-id]").textContent = id || "—";

    const sent = formatSent(node.dataset.createdAt);
    const sentEl = menu.querySelector("[data-menu-sent]");
    sentEl.textContent = sent ? `Sent ${sent}` : "";
    sentEl.hidden = !sent;

    // `data-my-reaction` is stamped by paintMessageNode.
    paintReactionRow(node);

    // Reset button labels/state from any prior open.
    menu.querySelectorAll(".familiar-msg-menu-item").forEach((b) => {
      b.classList.remove("is-ok", "is-err");
    });
    menu.querySelector("[data-menu-copy-id]").classList.remove("is-ok", "is-err");
    menu.querySelector("[data-menu-copy-full]").textContent = "Copy full message";
    const reportBtn = menu.querySelector("[data-menu-report]");
    reportBtn.textContent = "Report a problem";
    reportBtn.disabled = false;

    // "Reply to Moss" when the answer leaves the house, plain "Reply" when it
    // stays here — the difference is the whole point of the distinction, and
    // finding out afterwards is too late.
    const target = onReply ? replyTargetFor(node) : null;
    menu.dataset.msgReply = target ? JSON.stringify(target) : "";
    const replyBtn = menu.querySelector("[data-menu-reply]");
    replyBtn.hidden = !target;
    replyBtn.textContent = target?.peer ? `Reply to ${target.peer}` : "Reply";

    // Only on a bubble that failed. `data-retryable` is stamped by
    // paintMessageNode and carries the id, so the menu never has to work out
    // for itself whose message it is or what state it was in.
    const retryId = node.dataset.retryable || "";
    menu.dataset.msgRetry = retryId;
    const retryBtn = menu.querySelector("[data-menu-retry]");
    retryBtn.hidden = !retryId;
    retryBtn.textContent = "Send it again";
    retryBtn.disabled = false;

    menu.hidden = false;
    // Its width is in em so it follows Text size, which at the larger sizes is
    // wider than a phone; capped here because SassC can't mix units in min().
    menu.style.maxWidth = `min(20em, ${window.innerWidth - 16}px)`;
    positionMenu(x, y);
    bindDismiss();
  }

  function closeMenu() {
    if (menu && !menu.hidden) {
      menu.hidden = true;
      unbindDismiss();
    }
    // Whatever dismissed it, the gesture is over. Left set, the next click in
    // the thread gets swallowed for no reason.
    longFired = false;
  }

  function onDocPointerDown() {
    closeMenu();
  }
  function onKeyDown(e) {
    if (e.key === "Escape") closeMenu();
  }
  function bindDismiss() {
    document.addEventListener("pointerdown", onDocPointerDown);
    document.addEventListener("keydown", onKeyDown);
    // Any scroll of the thread or a resize invalidates the anchor position.
    thread.addEventListener("scroll", closeMenu, { passive: true });
    window.addEventListener("resize", closeMenu);
  }
  function unbindDismiss() {
    document.removeEventListener("pointerdown", onDocPointerDown);
    document.removeEventListener("keydown", onKeyDown);
    thread.removeEventListener("scroll", closeMenu);
    window.removeEventListener("resize", closeMenu);
  }

  // Don't hijack presses that land on an interactive control inside the
  // bubble (cancel ✕, proposal checkboxes, links, the thoughts toggle).
  function pressableMessage(target) {
    if (target.closest("button, a, input, label, summary, .familiar-msg-action-row"))
      return null;
    return target.closest(".familiar-msg");
  }

  function cancelPress() {
    if (pressTimer) {
      clearTimeout(pressTimer);
      pressTimer = null;
    }
  }

  function releasePress() {
    cancelPress();
    pressedNode?.classList.remove("is-pressing");
    pressedNode = null;
  }

  function selectText(node) {
    stopSelecting();
    selectingNode = node;
    node.classList.add("is-selecting");
    guardUntil = 0;
    const range = document.createRange();
    range.selectNodeContents(node.querySelector("[data-body]") || node);
    const selection = window.getSelection();
    selection.removeAllRanges();
    selection.addRange(range);
  }

  function stopSelecting() {
    selectingNode?.classList.remove("is-selecting");
    selectingNode = null;
  }

  document.addEventListener(
    "pointerdown",
    (e) => {
      if (selectingNode && !selectingNode.contains(e.target)) stopSelecting();
    },
    { passive: true },
  );

  // Touch / pen: hold to open. Mouse is handled by `contextmenu` (right-click)
  // so desktop text-selection drags are never interrupted by a press timer.
  thread.addEventListener("pointerdown", (e) => {
    if (e.pointerType === "mouse") return;
    // Reset before the pressable check, not after: a press that lands on a
    // button inside a bubble still ends the previous gesture.
    longFired = false;
    const node = pressableMessage(e.target);
    if (!node || node === selectingNode) return;
    startX = e.clientX;
    startY = e.clientY;
    releasePress();
    pressedNode = node;
    node.classList.add("is-pressing");
    pressTimer = setTimeout(() => {
      pressTimer = null;
      longFired = true;
      guardUntil = Date.now() + GUARD_TAIL_MS;
      openMenu(node, startX, startY);
    }, LONG_PRESS_MS);
  });

  thread.addEventListener("pointermove", (e) => {
    if (!pressTimer) return;
    if (
      Math.abs(e.clientX - startX) > MOVE_CANCEL_PX ||
      Math.abs(e.clientY - startY) > MOVE_CANCEL_PX
    ) {
      releasePress();
    }
  });
  ["pointerup", "pointercancel", "pointerleave"].forEach((ev) =>
    thread.addEventListener(ev, releasePress),
  );

  // Stop the OS-synthesised click that follows a long-press from activating
  // whatever was under the finger.
  thread.addEventListener(
    "click",
    (e) => {
      if (longFired) {
        e.preventDefault();
        e.stopPropagation();
        longFired = false;
      }
    },
    true,
  );

  // Suppress the touch text-selection that would otherwise start under the
  // finger during a press. Bound to the THREAD, not the document: a press on a
  // bubble has no business cancelling a selection in the composer, and this
  // listener sitting on the document is half of why it did.
  thread.addEventListener("selectstart", (e) => {
    if (pressTimer || Date.now() < guardUntil) e.preventDefault();
  });

  // Desktop right-click + Android long-press both surface here.
  thread.addEventListener("contextmenu", (e) => {
    const node = pressableMessage(e.target);
    if (!node) return;
    e.preventDefault();
    openMenu(node, e.clientX, e.clientY);
  });
}

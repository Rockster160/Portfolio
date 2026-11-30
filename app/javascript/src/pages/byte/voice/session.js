// A hands-free session in a Buddy thread: the mic stays open, a pause sends
// what was said, and talking again while Buddy is still working on it takes
// that message back and sends it again with the new words on the end.
//
// The server decides whether taking it back is still possible
// (Buddy::Withdrawal): once Buddy has acted or answered, the new words go as a
// message of their own. Every message carries the session's id under `voice`,
// which is how Buddy knows it was spoken and which listening mode it's under
// (Buddy::ListeningMode).
//
// What's being heard, what's held, and the hints show in a bubble over the
// composer rather than in the thread: none of it has been sent.
//
// `once` is the board's mic: one message, then it stops listening. The bubble
// keeps the words, dimmed, until Buddy's reply to them arrives, so a wall
// screen never looks as if nothing happened.

import { compilePhrases, interpret, joinSaid, hintPhrase, listenFor } from "./commands";
import { startSource } from "./sources";

// How many words of new speech take the last message back. One word is as
// likely to be a cough or the radio as a continuation; a wait said alone is
// handled on its own, after the pause.
const INTERRUPT_WORDS = 2;

// How long a flash ("Took that back") stays in the hint line.
const FLASH_MS = 2600;

// How long a one-shot's words wait for the reply before the bubble gives up.
const LINGER_MS = 30000;

function uuid() {
  if (typeof crypto !== "undefined" && crypto.randomUUID) return crypto.randomUUID();
  return `v-${Date.now()}-${Math.random().toString(36).slice(2)}`;
}

function wordCount(text) {
  return String(text || "").trim().split(/\s+/).filter(Boolean).length;
}

export function initVoice({
  composer,
  input,
  avatar,
  panel,
  prefs,
  conversation,
  send,
  withdraw,
  once = false,
}) {
  const textEl = panel.querySelector("[data-byte-voice-text]");
  const hintEl = panel.querySelector("[data-byte-voice-hint]");
  const modeEl = panel.querySelector("[data-byte-voice-mode]");
  const stopBtn = panel.querySelector("[data-byte-voice-stop]");

  let settings = prefs || {};
  let active = false;
  let paused = false;
  let sessionId = null;
  let source = null;
  let phrases = null;
  let partial = "";
  let cutting = false;
  let pending = [];
  let held = false;
  let addressed = false;
  let inflight = null;
  let pauseTimer = null;
  let flashTimer = null;
  let flashText = "";
  let wakeLock = null;
  let chain = Promise.resolve();
  let lingering = "";
  let lingerTimer = null;

  const pauseMs = () => Number(settings.pause_ms) || 1500;
  const petName = () => conversation()?.buddy_name || "Buddy";

  // ---- the bubble ---------------------------------------------------------

  // Shown while listening, and after it for a flash (an error has to outlive
  // the session it ended) or a one-shot's words waiting on their reply.
  function render() {
    panel.hidden = !active && !flashText && !lingering;
    composer.classList.toggle("voice-on", active);
    avatar.setAttribute("aria-pressed", String(active));
    panel.classList.toggle("hearing", active && !!partial);
    panel.classList.toggle("held", active && held);
    panel.classList.toggle("waiting", !active && !!lingering);
    textEl.replaceChildren();
    if (!active) {
      textEl.textContent = lingering;
      textEl.hidden = !lingering;
      hintEl.textContent = flashText;
      hintEl.hidden = !flashText;
      renderMode();
      return;
    }

    const waiting = joinSaid(pending);
    if (waiting) {
      const span = document.createElement("span");
      span.className = "byte-voice-pending";
      span.textContent = waiting;
      textEl.append(span, partial ? " " : "");
    }
    if (partial) textEl.append(document.createTextNode(partial));
    textEl.hidden = !waiting && !partial;

    const hint = flashText || (held ? `Say "${hintPhrase(settings)}" to finish the message.` : "");
    hintEl.textContent = hint;
    hintEl.hidden = !hint;

    renderMode();
  }

  function renderMode() {
    const mode = conversation()?.metadata?.listening_mode;
    const applies = active && mode?.label && (!mode.session || mode.session === sessionId);
    modeEl.hidden = !applies;
    modeEl.textContent = applies ? mode.label : "";
  }

  function flash(text) {
    flashText = text;
    clearTimeout(flashTimer);
    flashTimer = setTimeout(() => {
      flashText = "";
      render();
    }, FLASH_MS);
    render();
  }

  // ---- the screen stays on while it listens -----------------------------

  async function keepAwake() {
    try {
      wakeLock = await navigator.wakeLock?.request("screen");
    } catch (e) {
      wakeLock = null;
    }
  }

  function letSleep() {
    try { wakeLock?.release(); } catch (e) {}
    wakeLock = null;
  }

  // ---- listening ----------------------------------------------------------

  async function listen() {
    source = await startSource(
      { partial: heard, stopped: sourceStopped },
      { hints: listenFor(settings, petName()) },
    );
    paused = false;
    keepAwake();
  }

  function heard(text) {
    if (!active || cutting) return;

    const said = String(text || "").trim();
    if (!said) return;

    partial = said;
    if (wordCount(said) >= INTERRUPT_WORDS) interrupt();
    render();
    clearTimeout(pauseTimer);
    pauseTimer = setTimeout(endUtterance, pauseMs());
  }

  function sourceStopped(error) {
    source = null;
    if (!active) return;
    if (document.hidden) {
      paused = true;
      return;
    }
    if (error) {
      flash(error);
      stop();
      return;
    }
    listen().catch((e) => {
      flash(e?.message || "Voice stopped");
      stop();
    });
  }

  // Takes back the message Buddy is still working on, if it can be. Once per
  // message: the answer doesn't change by asking again.
  function interrupt() {
    const last = inflight;
    if (!last || last.replied || last.withdrawal) return last?.withdrawal || null;

    last.withdrawal = last.sent.then((message) => {
      if (!message?.id || last.replied) return false;
      return withdraw(message.id).then((answer) => !!answer?.withdrawn);
    }).catch(() => false);
    return last.withdrawal;
  }

  function endUtterance() {
    const said = partial;
    partial = "";
    if (!said || !active) return;

    cutting = true;
    Promise.resolve(source?.cut()).finally(() => { cutting = false; });

    const decision = interpret(said, phrases, {
      held,
      pending: pending.length > 0 || !!inflight?.withdrawal,
    });
    act(decision);
  }

  function act(decision) {
    switch (decision.action) {
      case "stop":
        stop();
        return;
      case "clear":
        clear(decision.scope);
        return;
      case "hold":
        // A wait also holds whatever Buddy had started on.
        interrupt();
        take(decision);
        held = true;
        render();
        return;
      case "send":
        take(decision);
        flush();
        return;
      default:
        take(decision);
        // "Hey Byte" and a pause: the request is the next thing said, and it
        // carries the name with it.
        if (held || (decision.addressed && !decision.text)) render();
        else flush();
    }
  }

  function take(decision) {
    if (decision.text) pending.push(decision.text);
    addressed = addressed || decision.addressed;
  }

  function clear(scope) {
    // A one-shot has nothing sent to take back: clearing is not sending.
    if (once) {
      stop();
      flash("Cleared");
      return;
    }
    const last = inflight;
    if (scope === "pending") {
      pending = [];
      held = false;
      addressed = false;
      if (last?.withdrawal) last.discard = true;
      flash("Cleared");
      return;
    }
    const withdrawal = interrupt();
    if (!withdrawal) {
      flash(last ? "Already done" : "Nothing to clear");
      return;
    }
    last.discard = true;
    withdrawal.then((withdrawn) => flash(withdrawn ? "Took that back" : "Already done"));
  }

  // ---- sending ------------------------------------------------------------

  // One at a time, so a merge always waits on the withdrawal ahead of it.
  function flush() {
    const parts = pending;
    const toBuddy = addressed;
    pending = [];
    held = false;
    addressed = false;
    render();
    chain = chain.then(() => deliver(parts, toBuddy)).catch(() => {});
  }

  async function deliver(parts, toBuddy) {
    let body = joinSaid(parts);
    let named = toBuddy;
    const prior = inflight;
    if (prior?.withdrawal && !prior.discard) {
      const withdrawn = await prior.withdrawal;
      if (withdrawn && !prior.discard) {
        // Said to Buddy by name is a different message from one said under the
        // mode, so the two only merge when they agree.
        if (prior.addressed === named || !body) {
          body = joinSaid([prior.text, body]);
          named = named || prior.addressed;
        } else {
          post(prior.text, prior.addressed);
        }
      }
    }
    if (body) post(body, named);
  }

  function post(body, toBuddy) {
    const metadata = { voice: sessionId };
    if (toBuddy) metadata.addressed = true;
    const entry = {
      text:       body,
      addressed:  toBuddy,
      replied:    false,
      withdrawal: null,
      discard:    false,
      id:         null,
    };
    entry.sent = send(body, metadata).then((message) => {
      entry.id = message?.id ?? null;
      return message;
    }).catch(() => {
      entry.replied = true;
      if (once) linger("");
      flash("Couldn't send that");
      return null;
    });
    inflight = entry;
    if (once) finish(body);
  }

  // A one-shot has its message: stop listening, and hold the words up until
  // the reply comes.
  function finish(body) {
    const last = inflight;
    stop();
    inflight = last;
    linger(body);
  }

  function linger(text) {
    lingering = text;
    clearTimeout(lingerTimer);
    if (text) lingerTimer = setTimeout(() => linger(""), LINGER_MS);
    render();
  }

  // ---- the session --------------------------------------------------------

  async function start() {
    if (active) return;

    linger("");
    active = true;
    sessionId = uuid();
    phrases = compilePhrases(settings, petName());
    pending = [];
    held = false;
    addressed = false;
    partial = "";
    inflight = null;
    render();
    try {
      await listen();
    } catch (e) {
      flash(e?.message || "Voice isn't available here");
      stop();
    }
  }

  // Whatever was said and not sent goes into the composer, so tapping out of
  // a session never loses it.
  function stop() {
    if (!active) return;

    active = false;
    paused = false;
    clearTimeout(pauseTimer);
    source?.stop();
    source = null;
    letSleep();

    const leftover = joinSaid([...pending, partial]);
    const last = inflight;
    pending = [];
    partial = "";
    held = false;
    inflight = null;
    // The board has no composer to put words back in, and nothing it heard
    // was meant to be kept: "never mind" or a tap on ✕ is the end of it.
    if (once) {
      render();
      return;
    }
    keepInComposer(leftover);
    if (last?.withdrawal && !last.discard) {
      last.withdrawal.then((withdrawn) => { if (withdrawn) keepInComposer(last.text, { before: true }); });
    }
    render();
  }

  function keepInComposer(text, { before = false } = {}) {
    if (!text) return;

    const current = input.value.trim();
    input.value = before ? joinSaid([text, current]) : joinSaid([current, text]);
    input.dispatchEvent(new Event("input", { bubbles: true }));
  }

  document.addEventListener("visibilitychange", () => {
    if (!active) return;
    if (document.hidden) {
      paused = true;
      source?.stop();
      source = null;
      letSleep();
      return;
    }
    if (paused) {
      listen().catch((e) => {
        flash(e?.message || "Voice stopped");
        stop();
      });
    }
  });

  // Stops listening, or puts away what the bubble is still showing.
  stopBtn?.addEventListener("click", () => {
    if (active) return stop();
    clearTimeout(flashTimer);
    flashText = "";
    linger("");
  });

  return {
    toggle() { return active ? stop() : start(); },
    stop,
    get active() { return active; },
    setPrefs(next) { settings = next || {}; if (active) phrases = compilePhrases(settings, petName()); },
    // Buddy's reply to the message in flight means it can't be taken back.
    onMessage(message) {
      const last = inflight;
      if (!last?.id || message?.direction !== "inbound") return;
      if (String(message.metadata?.in_reply_to) !== String(last.id)) return;
      if (message.state === "streaming") return;

      last.replied = true;
      if (!active) linger("");
    },
    // A mode set or ended, or the thread stopped being a Buddy one.
    onConversation() {
      if (!active) return;
      if (conversation()?.mode !== "buddy") stop();
      else renderMode();
    },
  };
}

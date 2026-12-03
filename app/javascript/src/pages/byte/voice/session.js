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
//
// Saying a notes phrase turns the rest of the session into notes
// (Buddy::VoiceNotes): each pause is saved to one growing message instead of
// going to Buddy, and stopping sends the lot off to be summarized. "Hey ‹pet›"
// still reaches Buddy, and a clear phrase takes back the last line. The
// session's id is kept in the browser while notes are open, so notes a reload
// cut off are finished the next time the page opens.
//
// A meeting or interview phrase takes notes the same way, kept as that. In the
// app it also asks the phone to tell speakers apart, and each pause is saved
// with who said which part of it, so the thread shows the back and forth as it
// happens. A clear phrase is just words there: "never mind" in a meeting is
// someone talking, not a correction.
//
// Every line is kept in the browser until the server has it (./unsent), so a
// dropped connection or a reload never loses what was said.

import { compilePhrases, interpret, joinSaid, hintPhrase, listenFor } from "./commands";
import { startSource } from "./sources";
import { keepLine, sendUnsent, takeBackLine } from "./unsent";

// How many words of new speech take the last message back. One word is as
// likely to be a cough or the radio as a continuation; a wait said alone is
// handled on its own, after the pause.
const INTERRUPT_WORDS = 2;

// How long a flash ("Took that back") stays in the hint line.
const FLASH_MS = 2600;

// How long a one-shot's words wait for the reply before the bubble gives up.
const LINGER_MS = 30000;

const OPEN_NOTES_KEY = "byte-voice-notes-open";

// A line of notes this old ends at a short pause instead of the usual one,
// and one this old ends at the next word, pause or not.
const NOTES_LINE_LONG_MS = 20000;
const NOTES_LINE_MAX_MS = 90000;
const NOTES_SHORT_PAUSE_MS = 600;

// What the mode chip says, and what's said when the summary is on its way.
const NOTE_STYLES = {
  notes:     { label: "Notes", summarizing: "Summarizing your notes" },
  meeting:   { label: "Meeting", summarizing: "Summarizing the meeting" },
  interview: { label: "Interview", summarizing: "Summarizing the interview" },
};

function remember(key, value) {
  try {
    if (value) localStorage.setItem(key, value);
    else localStorage.removeItem(key);
  } catch (e) {}
}

function recall(key) {
  try {
    return localStorage.getItem(key);
  } catch (e) {
    return null;
  }
}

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
  notes: notesApi = null,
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
  // The partial split by who said it, when speakers are being told apart.
  let partialRuns = null;
  // When the words in `partial` started.
  let partialSince = 0;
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
  // The style notes are being taken in (NOTE_STYLES), or false.
  let notes = false;
  let notesChain = Promise.resolve();
  // Lines are waiting on this device because the server couldn't be reached.
  let stuck = false;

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
    if (partial) textEl.append(...partialNodes());
    textEl.hidden = !waiting && !partial;

    const hint = flashText || (held ? `Say "${hintPhrase(settings)}" to finish the message.` : "");
    hintEl.textContent = hint;
    hintEl.hidden = !hint;

    renderMode();
  }

  // Each speaker's words after their label, once speakers are told apart.
  function partialNodes() {
    if (!partialRuns?.some((run) => run.speaker)) return [document.createTextNode(partial)];

    return partialRuns.flatMap((run, index) => {
      const nodes = index ? [document.createTextNode(" ")] : [];
      if (run.speaker) {
        const label = document.createElement("b");
        label.className = "byte-voice-speaker";
        label.textContent = `Speaker ${run.speaker}`;
        nodes.push(label, document.createTextNode(" "));
      }
      nodes.push(document.createTextNode(run.text));
      return nodes;
    });
  }

  function renderMode() {
    if (active && notes) {
      modeEl.hidden = false;
      modeEl.textContent = NOTE_STYLES[notes].label;
      return;
    }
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
    // A restart (the app back on screen) starts without speakers.
    if (notes && notes !== "notes") source.speakers().catch(() => {});
  }

  // The same words again are the phone relabeling who said them, not more
  // speech, so only new words put the pause off.
  function heard(text, runs = null) {
    if (!active || cutting) return;

    const said = String(text || "").trim();
    if (!said) return;

    const changed = said !== partial;
    if (!partial) partialSince = Date.now();
    partial = said;
    partialRuns = runs;
    render();
    if (!changed) return;

    if (!notes && wordCount(said) >= INTERRUPT_WORDS) interrupt();
    clearTimeout(pauseTimer);
    if (notes && Date.now() - partialSince >= NOTES_LINE_MAX_MS) return endUtterance();
    pauseTimer = setTimeout(endUtterance, pauseFor());
  }

  // A long stretch of notes with no real pause in it is two people talking
  // back and forth, so any breath ends the line rather than holding all of it
  // in memory until someone stops.
  function pauseFor() {
    if (!notes || Date.now() - partialSince < NOTES_LINE_LONG_MS) return pauseMs();
    return Math.min(pauseMs(), NOTES_SHORT_PAUSE_MS);
  }

  // Notes heard so far are saved before anything replaces them: a restarted
  // listener starts its words over.
  function keepHeard() {
    if (!notes || !partial) return;

    clearTimeout(pauseTimer);
    endUtterance();
  }

  function sourceStopped(error) {
    source = null;
    if (!active) return;
    keepHeard();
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
    const runs = partialRuns;
    partial = "";
    partialRuns = null;
    if (!said || !active) return;

    cutting = true;
    Promise.resolve(source?.cut()).finally(() => { cutting = false; });

    if (notes) return note(said, interpret(said, phrases, { notes: true }), runs);

    const decision = interpret(said, phrases, {
      held,
      pending: pending.length > 0 || !!inflight?.withdrawal,
      notes:   !!notesApi && !once,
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
      case "notes":
        takeNotes(decision.style);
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

  // ---- notes --------------------------------------------------------------

  // Whatever was waiting to go still goes, as the message it was.
  function takeNotes(style = "notes") {
    if (pending.length) flush();
    notes = NOTE_STYLES[style] ? style : "notes";
    remember(OPEN_NOTES_KEY, sessionId);
    if (notes === "notes") return flash("Taking notes");

    const label = NOTE_STYLES[notes].label;
    flash("Getting ready");
    const ready = source ? source.speakers() : Promise.reject(new Error("Not listening"));
    ready
      .then(() => flash(label))
      .catch(() => flash(`${label}, without speakers`));
  }

  // One pause in notes. A wait or send phrase is just words here: only the
  // name, a clear phrase and the stop phrase still mean something.
  function note(said, decision, runs = null) {
    switch (decision.action) {
      case "stop":
        stop();
        return;
      case "clear":
        if (notes !== "notes") {
          saveLine(sessionId, said, runs);
          return;
        }
        addressed = false;
        if (takeBackLine(sessionId)) {
          flash("Took that back");
          return;
        }
        saveNote(() => notesApi.undo(sessionId)).then((answer) => {
          flash(answer?.removed ? "Took that back" : "Nothing to clear");
        });
        return;
      case "notes":
        flash(`Already in ${NOTE_STYLES[notes].label.toLowerCase()}`);
        return;
    }
    if (decision.addressed || addressed) {
      const text = decision.addressed ? decision.text : said;
      addressed = !text;
      if (text) post(text, true);
      render();
      return;
    }
    if (decision.text) saveLine(sessionId, said, runs);
  }

  // A pause's words exactly as heard, with who said which part when that's
  // known. Kept on this device first, then sent.
  function saveLine(id, said, runs) {
    keepLine({
      line:            uuid(),
      session:         id,
      conversation_id: conversation()?.id ?? null,
      text:            said,
      runs:            runs?.some((run) => run.speaker) ? runs : undefined,
      style:           notes || "notes",
      at:              new Date().toISOString(),
    });
    sendKept();
  }

  // Lines that haven't reached the server yet, in order. Said once while
  // they're stuck, not on every line.
  function sendKept() {
    return saveNote(() => sendUnsent(notesApi.add).then((done) => {
      if (!done && !stuck) flash("Saved on this phone for now");
      stuck = !done;
    }));
  }

  // In order, so "scratch that" always takes back the line before it.
  function saveNote(call) {
    const saved = notesChain.then(call);
    notesChain = saved.catch(() => {
      flash("Couldn't reach the server");
    });
    return saved.catch(() => null);
  }

  function finishNotes(lastWords, runs) {
    const id = sessionId;
    const { summarizing } = NOTE_STYLES[notes];
    if (lastWords) saveLine(id, lastWords, runs);
    notes = false;
    saveNote(() => notesApi.finish(id)).then((answer) => {
      remember(OPEN_NOTES_KEY, null);
      if (answer?.summarizing) flash(summarizing);
    });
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
    notes = false;
    pending = [];
    held = false;
    addressed = false;
    partial = "";
    partialRuns = null;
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

    if (notes) {
      finishNotes(addressed ? "" : partial, partialRuns);
      if (addressed) keepInComposer(partial);
      partial = "";
      addressed = false;
    }

    const leftover = joinSaid([...pending, partial]);
    const last = inflight;
    pending = [];
    partial = "";
    partialRuns = null;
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

  // Lines a reload or a closed app left unsent go now, and notes it left open
  // are finished after them, so their summary still comes.
  if (notesApi && !once) {
    sendKept();
    const leftOpen = recall(OPEN_NOTES_KEY);
    if (leftOpen) {
      saveNote(() => notesApi.finish(leftOpen)).then(() => remember(OPEN_NOTES_KEY, null));
    }
    window.addEventListener("online", () => sendKept());
  }

  document.addEventListener("visibilitychange", () => {
    if (!active) return;
    if (document.hidden) {
      paused = true;
      keepHeard();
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

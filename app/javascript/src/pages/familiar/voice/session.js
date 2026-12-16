// A hands-free session in a Familiar thread: the mic stays open, a pause sends
// what was said, and talking again while Familiar is still working on it takes
// that message back and sends it again with the new words on the end.
//
// The server decides whether taking it back is still possible
// (Familiar::Withdrawal): once Familiar has acted or answered, the new words go as a
// message of their own. Every message carries the session's id under `voice`,
// which is how Familiar knows it was spoken and which listening mode it's under
// (Familiar::ListeningMode).
//
// What's being heard, what's held, and the hints show in a bubble over the
// composer rather than in the thread: none of it has been sent.
//
// `once` is the hearth's mic: one message, then it stops listening. The bubble
// keeps the words, dimmed, until Familiar's reply to them arrives, so a wall
// screen never looks as if nothing happened.
//
// Where notes can be kept, a session starts as notes (Familiar::VoiceNotes):
// each pause is saved to one growing message instead of going to Familiar, and
// stopping sends the lot off to be summarized. "Hey ‹pet›" still reaches
// Familiar, and a clear phrase takes back the last line. The session's id is
// kept in the browser while notes are open, so notes a reload cut off are
// finished the next time the page opens.
//
// A chat phrase makes every pause a message to Familiar instead, and so does a
// listening mode (Familiar::ListeningMode) - "put everything I say on my Todo
// list" said to Familiar by name. Either way the notes so far are finished as
// if listening had stopped, and a notes phrase goes back to taking them. In
// notes, a chat, notes, meeting or interview phrase said alone only switches as
// the first thing said; after that it takes "Hey ‹pet›" ahead of it, and is
// otherwise just more notes.
//
// A meeting or interview phrase takes notes the same way, kept as that. In the
// app it also asks the phone to tell speakers apart, and each pause is saved
// with who said which part of it, so the thread shows the back and forth as it
// happens. A clear phrase is just words there: "never mind" in a meeting is
// someone talking, not a correction.
//
// Every line is kept in the browser until the server has it (./unsent), so a
// dropped connection or a reload never loses what was said.
//
// On the Mac, a call starts a session too: Familiar asks when another app takes
// the mic, and the button pressed is the style (CallWatcher.swift). Both sides
// of the call are recorded for a full transcript whichever it is. Chat is the
// session as usual, every pause a message; the others take notes. The session
// ends when the call does.

import { compilePhrases, interpret, joinSaid, hintPhrase, listenFor } from "./commands";
import { nativeVoice, recordNotes, startSource, stopRecordingNotes, takeCall } from "./sources";
import { keepLine, sendUnsent, takeBackLine } from "./unsent";

// How many words of new speech take the last message back. One word is as
// likely to be a cough or the radio as a continuation; a wait said alone is
// handled on its own, after the pause.
const INTERRUPT_WORDS = 2;

// How long a flash ("Took that back") stays in the hint line.
const FLASH_MS = 2600;

// How long a one-shot's words wait for the reply before the bubble gives up.
const LINGER_MS = 30000;

const OPEN_NOTES_KEY = "familiar-voice-notes-open";

// A line of notes this old ends at a short pause instead of the usual one,
// and one this old ends at the next word, pause or not.
const NOTES_LINE_LONG_MS = 20000;
const NOTES_LINE_MAX_MS = 90000;
const NOTES_SHORT_PAUSE_MS = 600;

// How often a line of notes still being said is saved as it stands, so a
// pause that never comes, a crash or a dead battery costs seconds at most.
const NOTES_CHECKPOINT_MS = 5000;

// A partial this much shorter than the one before it is the recognizer
// starting over rather than revising a word, and the longer one is kept as
// its own line before it's replaced.
const NOTES_RESET_CHARS = 40;

// Someone else this many words into a line of notes is a new speaker's line.
// Fewer is as likely a label still settling, or an "mm-hm" over the top.
const SPEAKER_TURN_WORDS = 3;

// Waits between tries at listening again in notes when it stopped on its own.
// The last one repeats for as long as the notes are open: the app records the
// whole time, so a stretch nobody heard live is read off the recording later.
const RECOVER_MS = [1000, 3000, 10000];

// Notes left open by a reload or a crash this recently are picked up again
// in the app instead of being finished.
const RESUME_MS = 10 * 60 * 1000;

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

function wordsIn(runs) {
  return (runs || []).reduce((total, run) => total + wordCount(run.text), 0);
}

// `runs` without their first `count` words, which are already a line.
function dropWords(runs, count) {
  if (!runs) return null;

  let left = count;
  return runs.flatMap((run) => {
    const words = String(run.text || "").trim().split(/\s+/).filter(Boolean);
    if (left >= words.length) {
      left -= words.length;
      return [];
    }
    const rest = words.slice(left).join(" ");
    left = 0;
    return [{ ...run, text: rest }];
  });
}

// The notes a reload left open, or null. Older pages kept the session alone,
// which says nothing about when, so those are never picked up again.
function openNotes(saved) {
  if (!saved) return null;
  try {
    const open = JSON.parse(saved);
    if (open && typeof open === "object" && open.session) return open;
  } catch (e) {}
  return { session: saved, at: 0 };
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
  const textEl = panel.querySelector("[data-familiar-voice-text]");
  const hintEl = panel.querySelector("[data-familiar-voice-hint]");
  const modeEl = panel.querySelector("[data-familiar-voice-mode]");
  const stopBtn = panel.querySelector("[data-familiar-voice-stop]");

  let settings = prefs || {};
  let active = false;
  let paused = false;
  let sessionId = null;
  let source = null;
  let phrases = null;
  let partial = "";
  // The partial split by who said it, when speakers are being told apart.
  let partialRuns = null;
  // When the words in `partial` started, the id they're saved under, and when
  // they were last saved while still being said.
  let partialSince = 0;
  let partialLine = null;
  let checkpointAt = 0;
  // Everything the source has heard since the last cut, and how many of its
  // words are already lines: a new speaker ends a line without a cut, since a
  // cut throws away what the recognizer hasn't finished with.
  let heardText = "";
  let consumed = 0;
  let recovering = false;
  let recoverTries = 0;
  let recoverTimer = null;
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
  // Something has been said since these notes started. A notes, meeting,
  // interview or chat phrase said alone is then part of the notes, and only
  // switches said to Familiar by name.
  let begun = false;
  // The session whose notes were last finished. Notes taken again after that
  // are a session of their own.
  let finishedId = null;
  let notesChain = Promise.resolve();
  // Lines are waiting on this device because the server couldn't be reached.
  let stuck = false;
  // A call on the Mac is being listened to, in any style.
  let calling = false;

  const pauseMs = () => Number(settings.pause_ms) || 1500;
  const petName = () => conversation()?.familiar_name || "Familiar";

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
      span.className = "familiar-voice-pending";
      span.textContent = waiting;
      textEl.append(span, partial ? " " : "");
    }
    if (partial) textEl.append(...partialNodes());
    textEl.hidden = !waiting && !partial;

    const holding = held ? `Say "${hintPhrase(settings)}" to finish the message.` : "";
    const hint = flashText || (recovering ? "Reconnecting" : holding);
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
        label.className = "familiar-voice-speaker";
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
    const mode = listeningMode();
    const applies = active && !!mode?.label;
    modeEl.hidden = !applies;
    modeEl.textContent = applies ? mode.label : "";
  }

  // The listening mode this session is under, or null: one set from a typed
  // message reaches every session, one set from a spoken one only its own.
  function listeningMode() {
    const mode = conversation()?.metadata?.listening_mode;
    if (!mode?.instruction && !mode?.label) return null;
    return !mode.session || mode.session === sessionId ? mode : null;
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
    if (notes) record();
  }

  function record() {
    recordNotes({ session: sessionId, conversationId: conversation()?.id ?? null, style: notes });
  }

  // Listening that stopped on its own in notes is started again, and again,
  // for as long as the notes are open. False when it isn't notes, and the
  // stop is the end of it.
  function recover() {
    if (!active || !notes) return false;

    clearTimeout(recoverTimer);
    const wait = RECOVER_MS[Math.min(recoverTries, RECOVER_MS.length - 1)];
    recoverTries += 1;
    recovering = true;
    render();
    recoverTimer = setTimeout(() => {
      if (!active || source || document.hidden) return;
      listen().then(() => {
        recovering = false;
        recoverTries = 0;
        flash("Listening again");
      }).catch(() => recover());
    }, wait);
    return true;
  }

  // The same words again are the phone relabeling who said them, not more
  // speech, so only new words put the pause off.
  function heard(text, runs = null) {
    if (!active || cutting) return;

    const full = String(text || "").trim();
    if (!full) return;

    if (notes && heardText.length >= NOTES_RESET_CHARS && full.length < heardText.length / 2) {
      if (partial) saveLine(sessionId, partial, partialRuns, partialLine, { since: partialSince });
      partial = "";
      consumed = 0;
    }
    heardText = full;
    const words = full.split(/\s+/);
    if (consumed >= words.length) return;

    const said = consumed ? words.slice(consumed).join(" ") : full;
    const saidRuns = consumed ? dropWords(runs, consumed) : runs;
    const changed = said !== partial;
    if (!partial) beginLine();
    partial = said;
    partialRuns = saidRuns;
    if (notes && turnTaken(words.length)) return;

    render();
    if (!changed) return;

    if (!notes && wordCount(said) >= INTERRUPT_WORDS) interrupt();
    clearTimeout(pauseTimer);
    if (notes && Date.now() - partialSince >= NOTES_LINE_MAX_MS) return endUtterance();
    if (notes && Date.now() - checkpointAt >= NOTES_CHECKPOINT_MS) checkpoint();
    pauseTimer = setTimeout(endUtterance, pauseFor());
  }

  // A new voice at the end of the line, past a word or two: what came before
  // it is a line of its own, and the new speaker's words start the next.
  // True when it split.
  function turnTaken(total) {
    const placed = partialRuns?.filter((run) => run.speaker) || [];
    if (placed.length < 2 || placed.length !== partialRuns.length) return false;
    if (wordsIn(partialRuns) !== total - consumed) return false;

    const last = placed[placed.length - 1];
    if (last.speaker === placed[placed.length - 2].speaker) return false;
    if (wordsIn([last]) < SPEAKER_TURN_WORDS) return false;

    const before = partialRuns.slice(0, -1);
    const text = before.map((run) => run.text).join(" ");
    saveLine(sessionId, text, before, partialLine, { since: partialSince });
    consumed += wordsIn(before);
    partial = "";
    beginLine();
    partial = last.text;
    partialRuns = [last];
    render();
    clearTimeout(pauseTimer);
    pauseTimer = setTimeout(endUtterance, pauseFor());
    return true;
  }

  function beginLine() {
    partialSince = Date.now();
    checkpointAt = partialSince;
    partialLine = uuid();
  }

  // The line so far, saved under its own id: the server replaces it each time,
  // and the line's end saves its last words over it.
  function checkpoint() {
    checkpointAt = Date.now();
    saveLine(sessionId, partial, partialRuns, partialLine, { partial: true, since: partialSince });
  }

  // A long stretch of notes with no real pause in it is two people talking
  // back and forth, so any breath ends the line rather than holding all of it
  // in lore until someone stops.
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
    heardText = "";
    consumed = 0;
    if (recover()) return;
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

  // Takes back the message Familiar is still working on, if it can be. Once per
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
    const line = partialLine;
    const since = partialSince;
    partial = "";
    partialRuns = null;
    heardText = "";
    consumed = 0;
    if (!said || !active) return;

    cutting = true;
    Promise.resolve(source?.cut()).finally(() => { cutting = false; });

    if (notes) {
      const decision = interpret(said, phrases, { notes: true, settled: begun && !addressed });
      return note(said, decision, runs, { line, since });
    }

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
      case "chat":
        flash("Already chatting");
        return;
      case "hold":
        // A wait also holds whatever Familiar had started on.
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
    if (sessionId === finishedId) sessionId = uuid();
    addressed = false;
    begun = false;
    notes = NOTE_STYLES[style] ? style : "notes";
    keepOpen();
    record();
    if (notes === "notes") return flash("Taking notes");

    const label = NOTE_STYLES[notes].label;
    flash("Getting ready");
    const ready = source ? source.speakers() : Promise.reject(new Error("Not listening"));
    ready
      .then(() => flash(label))
      .catch(() => flash(`${label}, without speakers`));
  }

  // Which notes are open, and when they last heard anything, so a reload can
  // pick them up again.
  function keepOpen() {
    const open = {
      session:         sessionId,
      style:           notes,
      conversation_id: conversation()?.id ?? null,
      at:              Date.now(),
    };
    remember(OPEN_NOTES_KEY, JSON.stringify(open));
  }

  // One pause in notes. A wait or send phrase is just words here: only the
  // name, a clear phrase and the stop phrase still mean something.
  // `line` is the id its words were saved under while being said, and `since`
  // when it started.
  function note(said, decision, runs = null, { line = uuid(), since = Date.now() } = {}) {
    switch (decision.action) {
      case "stop":
        stop();
        return;
      case "clear":
        if (notes !== "notes") {
          saveLine(sessionId, said, runs, line, { since });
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
        addressed = false;
        if (decision.style === notes) flash(`Already in ${NOTE_STYLES[notes].label.toLowerCase()}`);
        else switchTo(decision.style);
        return;
      case "chat":
        addressed = false;
        switchTo("chat");
        return;
    }
    if (decision.addressed || addressed) {
      const text = decision.addressed ? decision.text : said;
      addressed = !text;
      if (text) post(text, true);
      begun = begun || !!text;
      render();
      return;
    }
    if (!decision.text) return;

    saveLine(sessionId, said, runs, line, { since });
  }

  // A pause's words exactly as heard, with who said which part when that's
  // known. Kept on this device first, then sent. `line` is its id: the same
  // one again replaces its words, here and on the server. `since` is when it
  // started being said.
  function saveLine(id, said, runs, line = uuid(), { partial = false, since = Date.now() } = {}) {
    keepLine({
      line,
      session:         id,
      conversation_id: conversation()?.id ?? null,
      text:            said,
      runs:            runs?.some((run) => run.speaker) ? runs : undefined,
      style:           notes || "notes",
      at:              new Date(since).toISOString(),
      partial:         partial || undefined,
    });
    if (!partial) begun = true;
    if (notes) keepOpen();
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

  function finishNotes(lastWords, runs, line, since) {
    const id = sessionId;
    const { summarizing } = NOTE_STYLES[notes];
    if (lastWords) saveLine(id, lastWords, runs, line ?? undefined, { since });
    notes = false;
    finishedId = id;
    // Stopped on purpose: a reload before the summary is asked for still asks
    // for it, and never starts listening again.
    remember(OPEN_NOTES_KEY, JSON.stringify({ session: id, finishing: true }));
    saveNote(() => notesApi.finish(id)).then((answer) => {
      // Notes taken since, in a session of their own, are still open.
      if (openNotes(recall(OPEN_NOTES_KEY))?.session === id) remember(OPEN_NOTES_KEY, null);
      if (answer?.summarizing) flash(summarizing);
    });
  }

  // From notes to another way of listening, without stopping: the notes so
  // far are finished as if it had, and a call keeps recording through it.
  function switchTo(style) {
    if (!calling) stopRecordingNotes();
    finishNotes("", null, null, null);
    if (style === "chat") return flash("Chatting");

    takeNotes(style);
  }

  // ---- sending ------------------------------------------------------------

  // One at a time, so a merge always waits on the withdrawal ahead of it.
  function flush() {
    const parts = pending;
    const toFamiliar = addressed;
    pending = [];
    held = false;
    addressed = false;
    render();
    chain = chain.then(() => deliver(parts, toFamiliar)).catch(() => {});
  }

  async function deliver(parts, toFamiliar) {
    let body = joinSaid(parts);
    let named = toFamiliar;
    const prior = inflight;
    if (prior?.withdrawal && !prior.discard) {
      const withdrawn = await prior.withdrawal;
      if (withdrawn && !prior.discard) {
        // Said to Familiar by name is a different message from one said under the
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

  function post(body, toFamiliar) {
    const metadata = { voice: sessionId };
    if (toFamiliar) metadata.addressed = true;
    const entry = {
      text:       body,
      addressed:  toFamiliar,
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

  // `resume` is notes a reload cut off: the same session, in the same style.
  // Otherwise it starts as notes wherever they can be kept, unless `chat` or a
  // listening mode already on says every pause is a message.
  async function start(resume = null, { chat = false } = {}) {
    if (active) return;

    linger("");
    active = true;
    sessionId = resume?.session || uuid();
    phrases = compilePhrases(settings, petName());
    notes = resume ? (NOTE_STYLES[resume.style] ? resume.style : "notes") : false;
    begun = !!resume;
    heardText = "";
    consumed = 0;
    recovering = false;
    recoverTries = 0;
    pending = [];
    held = false;
    addressed = false;
    partial = "";
    partialRuns = null;
    inflight = null;
    render();
    try {
      await listen();
      if (resume) {
        keepOpen();
        flash(`${NOTE_STYLES[notes].label}, picked up again`);
      } else if (notesApi && !once && !chat && !listeningMode()) {
        takeNotes("notes");
      }
    } catch (e) {
      if (resume && recover()) return;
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
    clearTimeout(recoverTimer);
    recovering = false;
    if (notes || calling) stopRecordingNotes();
    calling = false;
    source?.stop();
    source = null;
    letSleep();

    if (notes) {
      finishNotes(addressed ? "" : partial, partialRuns, partialLine, partialSince);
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
    // The hearth has no composer to put words back in, and nothing it heard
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
  // In the app, notes cut off a moment ago are picked up again, listening
  // included, as if nothing happened; the app kept recording through it.
  let resumeWhenShown = null;
  if (notesApi && !once) {
    sendKept();
    const leftOpen = openNotes(recall(OPEN_NOTES_KEY));
    const age = Date.now() - Number(leftOpen?.at || 0);
    const fresh = leftOpen && !leftOpen.finishing && age < RESUME_MS;
    if (leftOpen && fresh && nativeVoice()) {
      if (document.hidden) resumeWhenShown = leftOpen;
      else start(leftOpen);
    } else if (leftOpen) {
      stopRecordingNotes();
      saveNote(() => notesApi.finish(leftOpen.session)).then(() => remember(OPEN_NOTES_KEY, null));
    }
    window.addEventListener("online", () => sendKept());
  }

  document.addEventListener("visibilitychange", () => {
    if (resumeWhenShown && !document.hidden) {
      const open = resumeWhenShown;
      resumeWhenShown = null;
      start(open);
      return;
    }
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
        if (recover()) return;
        flash(e?.message || "Voice stopped");
        stop();
      });
    }
  });

  // ---- calls --------------------------------------------------------------

  // Chat records the call without taking notes; the other styles take notes,
  // which records it as they always do.
  async function startCall(style) {
    if (!active) await start(null, { chat: true });
    if (!active) return;

    calling = true;
    if (style !== "chat") {
      if (notes !== style) takeNotes(style);
      return;
    }
    recordNotes({ session: sessionId, conversationId: conversation()?.id ?? null, style: "chat" });
    flash("Listening to the call");
  }

  function answerCall() {
    takeCall().then((style) => { if (style) startCall(style); });
  }

  if (notesApi && !once && nativeVoice()) {
    answerCall();
    window.addEventListener("familiar:call", (event) => {
      const type = event.detail?.type;
      if (type === "start") answerCall();
      if (type === "end" && calling) stop();
    });
  }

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
    // Familiar's reply to the message in flight means it can't be taken back.
    onMessage(message) {
      const last = inflight;
      if (!last?.id || message?.direction !== "inbound") return;
      if (String(message.metadata?.in_reply_to) !== String(last.id)) return;
      if (message.state === "streaming") return;

      last.replied = true;
      if (!active) linger("");
    },
    // A mode set or ended, or the thread stopped being a Familiar one. A mode
    // set for this session makes every pause a message, which notes don't.
    onConversation() {
      if (!active) return;
      if (conversation()?.mode !== "familiar") return stop();
      if (notes && listeningMode()) switchTo("chat");
      renderMode();
    },
  };
}

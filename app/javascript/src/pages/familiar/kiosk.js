// The wall tablet. Half the screen is the pet, half is the rituals you tap,
// and there is nothing else on it — no header, no thread, no composer.
//
// That last part is what this file is really about. Everywhere else, a tap
// lands in a conversation you can read: the receipt scrolls into the thread,
// and a step that needs an answer renders its form in the bubble that asked.
// With no thread, both of those go nowhere. So:
//
//   * whatever the pet says surfaces as a bubble over its half, for as long as
//     it takes to read and no longer;
//   * a question mid-sequence covers the buttons until it's answered, using
//     the very same renderers the thread uses, so a ritual built around
//     `ask_me` behaves here exactly as it does in chat.
//
// Nothing about running a ritual is kiosk-specific. The button posts to the
// same endpoint the Quick popover does, which replays the steps with no model
// turn behind them.

import { renderForm } from "./message_actions/form";
import { renderMultiSelect } from "./message_actions/multi_select";
import { kioskOrder, NO_PINNED_RITUALS } from "./ritual_order";

const RITUALS_URL = "/familiar/rituals";

// How long a line stays up. Long enough to look away and back for a short
// receipt, and scaled by length so a briefing isn't yanked mid-sentence.
const SAY_BASE_MS = 6000;
const SAY_PER_CHAR_MS = 45;
const SAY_MAX_MS = 30000;
// Matches the opacity transition in familiar.scss, so the text fades rather than
// disappearing between two frames.
const SAY_FADE_MS = 260;

// The three message shapes that are a question rather than a statement: an
// editable form, a checklist waiting on a tick, and a question relayed here
// from someone else's companion.
const ASK_TALENTS = new Set([
  "familiar_form",
  "familiar_proposals",
  "familiar_relay_answer",
]);

function csrfToken() {
  const meta = document.querySelector('meta[name="csrf-token"]');
  return meta ? meta.getAttribute("content") : "";
}

async function apiCall(url, method, body) {
  const options = {
    method,
    credentials: "same-origin",
    headers: { Accept: "application/json", "X-CSRF-Token": csrfToken() },
  };
  if (body != null) {
    options.headers["Content-Type"] = "application/json";
    options.body = JSON.stringify(body);
  }
  const res = await fetch(url, options);
  if (!res.ok) throw new Error(`http_${res.status}`);
  if (res.status === 204) return null;
  return res.json();
}

// Whether this message is still waiting on the person, and which renderer
// answers it. An expired, submitted or already-superseded one is history:
// the server refuses it anyway, and showing it would park a dead form over
// the buttons forever.
function liveAsk(message) {
  const meta = message?.metadata || {};
  if (!ASK_TALENTS.has(meta.talent_name)) return null;

  // The same two facts the server refuses a tap on. Without them a decided or
  // expired action still looked like a question, and since this covers the
  // buttons, one of those parked itself over them permanently — every tap
  // coming back "couldn't do that just now".
  if (meta.action_state === "decided") return null;
  const expiresAt = meta.action_expires_at
    ? Date.parse(meta.action_expires_at)
    : NaN;
  if (Number.isFinite(expiresAt) && Date.now() > expiresAt) return null;

  if (meta.talent_name === "familiar_form") {
    if (!Array.isArray(meta.form?.fields)) return null;
    const status = meta.form.status;
    return status === "submitted" || status === "superseded" ? null : "form";
  }

  if (!meta.multi_select) return null;
  const buttons = Array.isArray(meta.buttons) ? meta.buttons : [];
  const open = buttons.some((b) => (b.status || "pending") === "pending");
  return open ? "buttons" : null;
}

// The words, with the side-effect markers taken out. A message that is only a
// streaming placeholder isn't anything to show yet — the pet is already
// wearing the thinking face, which says the same thing better.
function speakable(message) {
  if (!message || message.direction !== "inbound") return "";
  if (message.metadata?.hidden === true) return "";

  const body = String(message.body || "");
  const stripped = body.replace(/\[\[[^\]]*\]\]/g, "").trim();
  if (!stripped || /^[.…]+$/.test(stripped)) return "";
  return body;
}

export function initFamiliarKiosk({
  root,
  conversationIdFn,
  conversationsFn,
  themes,
  setTheme,
  renderMarkdown,
} = {}) {
  if (!root) return null;

  // The say bubble lives in the hero (by the pet's head), not inside this
  // kiosk/hearth root — so reach up to the app for it.
  const sayEl = (root.closest(".familiar-app") || document).querySelector(
    "[data-kiosk-say]",
  );
  const padEl = root.querySelector("[data-kiosk-pad]");
  const askEl = root.querySelector("[data-kiosk-ask]");
  const askBodyEl = root.querySelector("[data-kiosk-ask-body]");
  const askCloseEl = root.querySelector("[data-kiosk-ask-close]");
  const whoEl = root.querySelector("[data-kiosk-who]");
  const pickerEl = root.querySelector("[data-kiosk-picker]");
  const pickListEl = root.querySelector("[data-kiosk-picker-list]");

  let sayFadeTimer = 0;
  let sayHideTimer = 0;
  // Which message the card is currently answering, so an update to THAT
  // message (the server re-broadcasts it on submit) closes the card, while an
  // update to any other one leaves it alone.
  let askingMessageId = null;
  // Questions put away by hand. They stay away: the × means "not this", and a
  // reconnect or a re-broadcast dragging one back over the buttons would make
  // the button useless.
  const dismissed = new Set();

  // ---- what the pet just said ----

  function say(message) {
    const text = speakable(message);
    if (!sayEl || !text) return;

    window.clearTimeout(sayFadeTimer);
    window.clearTimeout(sayHideTimer);

    if (renderMarkdown) sayEl.innerHTML = renderMarkdown(text);
    else sayEl.textContent = text;
    sayEl.hidden = false;
    sayEl.dataset.fading = "false";
    sayEl.scrollTop = 0;

    const hold = Math.min(
      SAY_BASE_MS + text.length * SAY_PER_CHAR_MS,
      SAY_MAX_MS,
    );
    sayFadeTimer = window.setTimeout(() => {
      sayEl.dataset.fading = "true";
      sayHideTimer = window.setTimeout(() => {
        sayEl.hidden = true;
      }, SAY_FADE_MS);
    }, hold);
  }

  // ---- a question, over the buttons ----

  // Rebuilt only when the question CHANGES. An update to the one already up
  // re-renders into the same mount, because renderForm refuses to rebuild
  // under someone's cursor — and tearing the container out from under it would
  // take the caret, and the half-typed answer, with it.
  function showAsk(message, shape) {
    if (!askEl || !askBodyEl) return;
    if (dismissed.has(message.id)) return;

    if (message.id == null || message.id !== askingMessageId) {
      askBodyEl.innerHTML = "";
      askingMessageId = message.id;

      // Familiar's own words above the controls. A bare form with no lead-in
      // reads as a system prompt rather than something the pet asked.
      const prose = speakable(message);
      if (prose) {
        const text = document.createElement("p");
        text.className = "familiar-kiosk-ask-text";
        if (renderMarkdown) text.innerHTML = renderMarkdown(prose);
        else text.textContent = prose;
        askBodyEl.appendChild(text);
      }

      const mount = document.createElement("div");
      mount.dataset.kioskAskMount = "";
      askBodyEl.appendChild(mount);
      askEl.hidden = false;
      askEl.scrollTop = 0;
    }

    const mount = askBodyEl.querySelector("[data-kiosk-ask-mount]");
    if (!mount) return;
    if (shape === "form") renderForm(mount, message);
    else renderMultiSelect(mount, message);
  }

  function clearAsk() {
    askingMessageId = null;
    if (!askEl) return;
    askEl.hidden = true;
    if (askBodyEl) askBodyEl.innerHTML = "";
  }

  askCloseEl?.addEventListener("click", () => {
    if (askingMessageId != null) dismissed.add(askingMessageId);
    clearAsk();
  });

  // ---- the buttons ----

  function paintPad(rituals) {
    if (!padEl) return;

    padEl.innerHTML = "";
    if (rituals.length === 0) {
      const empty = document.createElement("p");
      empty.className = "familiar-kiosk-empty";
      empty.textContent = NO_PINNED_RITUALS;
      padEl.appendChild(empty);
      return;
    }

    // The name and nothing else. A wall tablet is read from across a room and
    // tapped without stopping, so the button only has to say which one it is —
    // the description was a second line of small print that made every button
    // taller and none of them clearer. It's still in the Rituals panel, where
    // you're actually reading.
    rituals.forEach((ritual) => {
      const btn = document.createElement("button");
      btn.type = "button";
      btn.className = "familiar-kiosk-btn";
      btn.dataset.kioskRitual = String(ritual.id);
      if (ritual.monitor) btn.dataset.kioskMonitor = ritual.monitor;
      btn.title = ritual.description || ritual.name;
      btn.textContent = ritual.name;
      padEl.appendChild(btn);
    });
    bindMonitors();
  }

  // ---- live buttons ----
  //
  // Same contract the Fae, Whisper and list spell buttons run on (see
  // pages/spell_buttons.js): a spell listening on `monitor::<key>` broadcasts
  // `text` and `color`, and the button paints whatever arrives. The saved name
  // is only the placeholder until the first broadcast lands.
  //
  // What this buys on a wall is that the label stays true to state the button
  // doesn't own. A lamp turned off by a scene, by Alexa, or from a phone
  // rebroadcasts on the same key, and the tablet across the room relabels
  // itself without anyone touching it.
  const monitors = new Map();

  function applyMonitorData(btn, data) {
    if (!data) return;
    if (data.text) {
      btn.textContent = data.text;
      // The tooltip is the ritual's description everywhere else; once a button
      // is live, the label IS the state and the stale description reads as a
      // contradiction on hover.
      btn.title = data.text;
    }
    // An empty colour is how a button gets its default back — the alternative
    // is that whichever state paints a colour first is the last colour it ever
    // has, so the lamp goes amber when it comes on and stays amber.
    if ("color" in data) {
      if (data.color) btn.style.setProperty("--kiosk-btn-color", data.color);
      else btn.style.removeProperty("--kiosk-btn-color");
    }
  }

  // Repaint replaces every node, so the old subscriptions point at buttons that
  // are no longer in the document. Dropped rather than reused: a ritual can be
  // unpinned or have its key changed between paints, and a stale subscription
  // writing into a detached node is invisible until the key is reused.
  function bindMonitors() {
    monitors.forEach((monitor) => monitor.unsubscribe?.());
    monitors.clear();

    if (typeof window.Monitor === "undefined") return;

    padEl.querySelectorAll("[data-kiosk-monitor]").forEach((btn) => {
      const key = btn.dataset.kioskMonitor;
      monitors.set(
        key,
        window.Monitor.subscribe(key, {
          // Ask on connect, the way the spell buttons do — a tablet that has
          // been asleep has no idea what changed while it was out. The spell
          // casts read-only: only `execute` makes one act, and neither resync
          // nor refresh sets it.
          connected: function () {
            this.resync();
          },
          received: (json) => applyMonitorData(btn, json?.data),
        }),
      );
    });
  }

  // After a ritual acts, the state it reports on has just changed. `refresh`
  // rather than `resync`: the point is to go and look again, not to replay the
  // answer from before the tap.
  function refreshMonitor(btn) {
    const key = btn.dataset.kioskMonitor;
    if (key) monitors.get(key)?.refresh();
  }

  // The pad is server-rendered for first paint (a cold boot off the cached
  // shell has its buttons immediately), and this is what keeps it honest —
  // pinning something on a phone shows up here without anyone reloading.
  async function refresh() {
    // A hearth renders the chore pad in this slot instead, so there is no
    // ritual pad to paint into. Without this the fetch still fired on every
    // return to the foreground and threw the answer away.
    if (!padEl) return;

    try {
      const data = await apiCall(RITUALS_URL, "GET");
      paintPad(kioskOrder(data?.rituals));
    } catch (e) {
      // Leave whatever's on screen. The buttons that are already there still
      // work, and a wall tablet that blanks its own controls on a blip is
      // worse than one showing a slightly stale set.
    }
  }

  async function run(btn) {
    const conversationId = conversationIdFn ? conversationIdFn() : null;
    if (conversationId == null) return;

    btn.dataset.running = "true";
    try {
      await apiCall(`${RITUALS_URL}/${btn.dataset.kioskRitual}/run`, "POST", {
        conversation_id: conversationId,
      });
    } catch (e) {
      // The steps post their own receipts, so a failure here is a failure to
      // even start — say so, since nothing else will.
      say({ direction: "inbound", body: "Couldn't start that one just now." });
    } finally {
      delete btn.dataset.running;
      refreshMonitor(btn);
    }
  }

  if (padEl) {
    padEl.addEventListener("click", (e) => {
      const btn = e.target.closest("[data-kiosk-ritual]");
      if (btn) run(btn);
    });
  }

  // ---- which companion is out here ----

  // The companion IS the choice, not the thread. A wall surface has one thread
  // and the picker sets which pet wears it, so this lists the COMPANIONS (the
  // whole catalogue the server rendered, one per character) rather than every
  // familiar conversation — the old thread list showed the same pet several times
  // for several threads and left out any companion the account had no thread
  // for. Picking one re-themes the thread this screen is on (see `pick`).
  function currentTheme() {
    const id = conversationIdFn ? conversationIdFn() : null;
    const list = (conversationsFn ? conversationsFn() : []) || [];
    const open = list.find((c) => c.id === id);
    return open?.familiar_theme || root.closest(".familiar-app")?.dataset.familiarTheme || null;
  }

  function paintPicker() {
    if (!pickListEl) return;

    const current = currentTheme();

    pickListEl.innerHTML = "";
    Object.entries(themes || {}).forEach(([theme, chrome]) => {
      const row = document.createElement("button");
      row.type = "button";
      row.className = "familiar-kiosk-pick";
      row.dataset.kioskPickTheme = theme;
      row.setAttribute("aria-current", String(theme === current));

      if (chrome.avatar) {
        const img = document.createElement("img");
        img.src = chrome.avatar;
        img.alt = "";
        row.appendChild(img);
      }

      const text = document.createElement("span");
      text.className = "familiar-kiosk-pick-text";
      const pet = document.createElement("span");
      pet.className = "familiar-kiosk-pick-pet";
      pet.textContent = chrome.name || "Familiar";
      text.appendChild(pet);
      row.appendChild(text);

      pickListEl.appendChild(row);
    });
  }

  function openPicker() {
    if (!pickerEl) return;
    paintPicker();
    pickerEl.hidden = false;
    whoEl?.setAttribute("aria-expanded", "true");
  }

  function closePicker() {
    if (!pickerEl) return;
    pickerEl.hidden = true;
    whoEl?.setAttribute("aria-expanded", "false");
  }

  // Re-theme the thread this screen is on. A wall surface is one thread, so
  // choosing a companion changes the pet wearing it rather than switching to a
  // different conversation — that is what makes the choice stick when the hearth
  // is reopened, and what keeps a hearth from jumping to some chat thread. The
  // repaint and the persistence both live in setTheme (index.js), which PATCHes
  // the conversation and paints the new pet from the broadcast that comes back.
  function pick(theme) {
    closePicker();
    clearAsk();
    if (theme) setTheme?.(theme);
  }

  if (whoEl) {
    whoEl.setAttribute("aria-expanded", "false");
    whoEl.addEventListener("click", () => {
      if (pickerEl?.hidden) openPicker();
      else closePicker();
    });
  }

  if (pickerEl) {
    pickerEl.addEventListener("click", (e) => {
      const row = e.target.closest("[data-kiosk-pick-theme]");
      if (row) pick(row.dataset.kioskPickTheme);
    });

    document.addEventListener("click", (e) => {
      if (pickerEl.hidden) return;
      if (pickerEl.contains(e.target) || whoEl?.contains(e.target)) return;
      closePicker();
    });
  }

  // A tablet left on a wall sits idle for hours. Re-reading the pinned set
  // when it wakes costs one request and catches everything that changed while
  // nobody was looking at it.
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "visible") refresh();
  });

  refresh();

  return {
    // A message that just arrived over the socket.
    onLive(message) {
      if (!message) return;

      const shape = liveAsk(message);
      if (shape) return showAsk(message, shape);

      // The card's own message came back changed — answered, expired, or
      // replaced by a corrected one. Taking it down IS the acknowledgement;
      // reading the question back as a bubble a beat after answering it isn't.
      if (message.id != null && message.id === askingMessageId) {
        return clearAsk();
      }

      say(message);
    },

    // A whole list, from boot or a history refetch. Silent by design: a reload
    // shouldn't replay something said an hour ago.
    //
    // Only a FORM comes back, and the difference matters because this covers
    // the buttons. A form is something a sequence is STUCK on — nothing more
    // happens until it's answered, so it has to return or the run is stranded.
    // A checklist is an offer, and ignoring one is a valid answer; an hour-old
    // one owning the wall is worse than not seeing it at all.
    sync(messages) {
      const list = Array.isArray(messages) ? messages : [];

      // Leave a live card alone. A refetch fires on reconnect and on every
      // return to the foreground, and it must not clear a checklist that just
      // arrived and is waiting on a tap.
      const stillLive = list.some(
        (m) => m.id === askingMessageId && liveAsk(m),
      );
      if (askingMessageId != null && stillLive) return;

      for (let i = list.length - 1; i >= 0; i--) {
        if (liveAsk(list[i]) === "form") return showAsk(list[i], "form");
      }
      clearAsk();
    },

    // A line nobody put in a thread. The chore hearth's affirmations have no
    // message behind them at all - they are composed for the tap and never
    // stored - so they come in here rather than through `onLive`, which reads
    // a message envelope.
    sayText(text) {
      const body = String(text || "").trim();
      if (!body) return;

      say({ direction: "inbound", body });
    },

    refresh,
  };
}
